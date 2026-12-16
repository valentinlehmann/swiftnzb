//
//  DownloadManager.swift
//  SwiftNZB
//
//  The app-facing facade over the DownloadEngine. Owns the queue, runs one job at a time,
//  translates engine events into observable model updates, drives the Live Activity, and
//  finalizes completed jobs into the Files-visible completed folder.
//
//  Pause/resume is cancel + re-run: the engine reloads its checkpoint and skips resolved
//  segments, so a resumed job continues where it left off.
//

import Foundation
import Observation
import UIKit
import DownloadEngine
import PAR2Kit

@MainActor
@Observable
final class DownloadManager {
    static let shared = DownloadManager()

    private(set) var jobs: [DownloadJob] = []
    /// Jobs whose archives are being re-extracted, so a second Extract Again cannot start two unrar
    /// runs into the same folder (the job screen is rebuilt whenever the selection changes).
    private(set) var extractingJobIDs: Set<UUID> = []
    /// Every start/finish path routes through this, so the screen-awake flag follows it rather
    /// than being toggled by hand in each of them.
    private(set) var activeJobID: UUID? {
        didSet {
            refreshIdleTimer()
            // A cancelled job deleted while it wound down goes once it has stopped, whichever way.
            if let old = oldValue, old != activeJobID, forgetAfterWindDown.remove(old) != nil {
                forget { $0.id == old }
                save()
            }
        }
    }
    private(set) var aggregateBytesPerSecond: Int = 0
    private(set) var activeConnections: Int = 0
    private(set) var isWaitingForNetwork = false
    /// The engine's own "the link is down", which an unrelated path update mustn't clear.
    private var engineSaysWaiting = false
    /// Pause All's hold on the queue. Saved, so a held queue stays held when iOS ends the app in the
    /// background or the user quits it; it used to come back running.
    private(set) var isQueuePaused = UserDefaults.standard.bool(forKey: "queuePaused") {
        didSet { UserDefaults.standard.set(isQueuePaused, forKey: "queuePaused") }
    }

    /// Nothing in the queue is running or about to: it is held by Pause All, or every job in it was
    /// paused on its own screen. A job still winding down from a pause counts as paused, so the
    /// toolbar flips to Resume All the moment Pause All is tapped.
    var isEverythingPaused: Bool {
        if activeJobID != nil, activeIntent != .pause { return false }
        return isQueuePaused
            || (!queueJobs.isEmpty && queueJobs.allSatisfy { $0.status == .paused || $0.id == activeJobID })
    }

    private let engine = NZBDownloadEngine()
    private var streamTask: Task<Void, Never>?
    private var perFileBytes: [String: Int] = [:]
    private var hasStarted = false

    private enum ActiveIntent { case none, pause, cancel, network }
    private var activeIntent: ActiveIntent = .none
    /// Set when the user hits Resume while a pause is still winding down, so the job restarts
    /// instead of settling into the paused state the wind-down was about to apply.
    private var resumeRequestedForActive = false
    /// Cancelled jobs deleted while they were still winding down, forgotten once they have.
    private var forgetAfterWindDown: Set<UUID> = []
    /// Jobs resumed one by one: they start next, ahead of the queue and despite Pause All's hold,
    /// whenever the queue can start something (after the running job, once back online).
    private var runNext: Set<UUID> = []

    private init() {}

    // MARK: - Derived collections

    var queueJobs: [DownloadJob] { jobs.filter { $0.isInQueue } }

    var historyJobs: [DownloadJob] {
        jobs.filter { $0.status.isTerminal }
            .sorted { ($0.completedAt ?? $0.addedAt) > ($1.completedAt ?? $1.addedAt) }
    }

    var activeJob: DownloadJob? { activeJobID.flatMap { id in jobs.first { $0.id == id } } }

    // MARK: - Lifecycle

    /// Called once at launch: restore the queue, reset interrupted jobs, observe the network.
    /// Idempotent — a second scene (e.g. an extra iPad window) must not reload over live state.
    func start() {
        guard !hasStarted else { return }
        hasStarted = true

        FileLocationService.shared.ensureBaseFolders()
        LiveActivityService.shared.endStaleActivities()   // clear any zombie activity from a prior run
        jobs = JobStore.shared.load()
        #if DEBUG && targetEnvironment(simulator)
        // Keep the staged download still, without launching the engine or prompting for notifications.
        if AppRouter.usesDemoJobs {
            activeJobID = jobs.first { $0.status == .downloading }?.id
            if activeJobID != nil {
                aggregateBytesPerSecond = 24_600_000
                activeConnections = 20
            }
            let section = UserDefaults.standard.string(forKey: "startSection") ?? ""
            if section == "detail" || section.hasPrefix("wide-") {
                AppRouter.shared.selection = activeJobID
            }
            return
        }
        #endif
        for i in jobs.indices where jobs[i].status.isActive {
            if jobs[i].status == .downloading {
                jobs[i].status = .queued   // nothing is actually running on a cold launch
            } else {
                // Died during post-processing. Never restart that automatically: if what killed
                // the app was the post-processing itself, doing it again on every launch is a
                // crash loop the user cannot escape, because it starts before the UI they would
                // cancel it from. Park it in History, where Resume is a deliberate choice. The
                // .part files stay, so resuming costs no re-download.
                jobs[i].status = .failed
                jobs[i].errorMessage = "SwiftNZB quit before this download finished. Tap Resume to try again."
            }
            jobs[i].currentStep = nil
        }
        pruneHistory()
        NetworkPathObserver.shared.onChange = { [weak self] online, expensive, constrained, interfaceChanged in
            self?.networkChanged(online: online, expensive: expensive,
                                 constrained: constrained, interfaceChanged: interfaceChanged)
        }
        NetworkPathObserver.shared.start()
        NotificationService.shared.requestAuthorizationIfNeeded()
        save()
        startNextIfNeeded()
    }

    /// Hold the screen awake while a job is running. iOS suspends raw sockets the moment the app
    /// leaves the foreground, and the auto-lock does exactly that, so a download left alone would
    /// otherwise stall about half a minute in. Called from `activeJobID`'s `didSet` and by the
    /// settings toggle, so flipping the preference takes effect on the download already running.
    func refreshIdleTimer() {
        let wanted = SettingsStore.shared.settings.keepScreenAwakeWhileDownloading && activeJobID != nil
        if UIApplication.shared.isIdleTimerDisabled != wanted {
            UIApplication.shared.isIdleTimerDisabled = wanted
        }
    }

    /// Persist resume state before the app suspends (called from the background wind-down).
    func flushForSuspension() async {
        await engine.flushCheckpoint()
        save()
    }

    /// Opportunistic background window: progress the queue if possible, but never override a
    /// user-initiated Pause All.
    func backgroundNudge() async {
        if !isQueuePaused { startNextIfNeeded() }
        await engine.flushCheckpoint()
    }

    // MARK: - Queue actions

    func enqueue(_ job: DownloadJob) {
        // A hold with nothing queued or paused holds nothing the user can see (the running job
        // started despite it); the next download lifts it rather than waiting on a Resume All.
        if !jobs.contains(where: { $0.status == .queued || $0.status == .paused }) { isQueuePaused = false }
        jobs.append(job)
        save()
        startNextIfNeeded()
    }

    func pause(_ id: UUID) {
        if id == activeJobID {
            resumeRequestedForActive = false
            activeIntent = .pause
            cancelEngine()
        } else {
            updateJob(id) { if $0.status == .queued { $0.status = .paused } }
            save()
            refreshLiveActivity()
        }
    }

    /// Resume one job. It runs next, even while Pause All holds the rest: the user asked for this
    /// one, not for the whole queue (it used to lift the hold and start whichever job came first).
    func resume(_ id: UUID) {
        if id == activeJobID {
            // A pause is still winding down; ask it to restart rather than settle into paused.
            resumeRequestedForActive = true
            return
        }
        updateJob(id) {
            if $0.status == .paused || $0.status == .failed {
                $0.status = .queued
                $0.errorMessage = nil
            }
        }
        runNext.insert(id)
        save()
        startNextIfNeeded()
        refreshLiveActivity()
    }

    func cancel(_ id: UUID) {
        if id == activeJobID {
            activeIntent = .cancel
            updateJob(id) { $0.status = .cancelled }
            // Write it now rather than leaving it to the engine callback. Post-processing can run
            // for minutes after the engine is done, and if the app dies in that window an unsaved
            // cancel is simply lost: the job comes back on the next launch and the user gets to
            // cancel it again, forever.
            save()
            cancelEngine()
        } else {
            updateJob(id) { $0.status = .cancelled }
            stripSegmentsForHistory(id)
            FileLocationService.shared.removeWorkingDirectory(forJobID: id)
            save()
            refreshLiveActivity()
        }
    }

    func pauseAll() {
        isQueuePaused = true
        if activeJobID != nil {
            resumeRequestedForActive = false
            activeIntent = .pause
            cancelEngine()
        }
    }

    func resumeAll() {
        isQueuePaused = false
        // Every job, including those paused one by one: starting only the queued ones left a job
        // paused from its own screen stuck, with Pause All and Resume All both doing nothing.
        for job in jobs where job.status == .paused { updateJob(job.id) { $0.status = .queued } }
        // A pause still winding down restarts instead of settling into paused.
        if activeJobID != nil, activeIntent == .pause { resumeRequestedForActive = true }
        save()
        startNextIfNeeded()
        refreshLiveActivity()
    }

    func removeFromHistory(_ id: UUID) {
        forget { $0.id == id }
        save()
    }

    func removeFromHistory(_ ids: Set<UUID>) {
        forget { ids.contains($0.id) }
        save()
    }

    /// Apply the retention preference now rather than at the next launch, so shortening it does
    /// something visible.
    func applyHistoryRetention() {
        pruneHistory()
        save()
    }

    /// Drop matching terminal jobs *and* the working directory they still own. A failed job keeps
    /// its partial `.part` files on purpose so it can resume, so forgetting the job without them
    /// strands those bytes: no screen can reach that folder again. Every removal path (swipe,
    /// multi-select, Clear All, the retention prune) goes through here for that reason.
    private func forget(where predicate: (DownloadJob) -> Bool) {
        // Never the active job: a job cancelled during post-processing is already .cancelled, and
        // forgetting it then would let the pipeline finish as if it had completed (spending a
        // free download) and leave its output behind.
        let matching = jobs.filter { $0.status.isTerminal && predicate($0) }
        if let active = activeJobID, matching.contains(where: { $0.id == active }) { forgetAfterWindDown.insert(active) }
        let doomed = Set(matching.map(\.id)).subtracting([activeJobID].compactMap { $0 })
        guard !doomed.isEmpty else { return }
        for id in doomed { FileLocationService.shared.removeWorkingDirectory(forJobID: id) }
        jobs.removeAll { doomed.contains($0.id) }
        // A split view showing a forgotten job goes back to its placeholder (and a compact one pops).
        if let id = AppRouter.shared.selection, doomed.contains(id) { AppRouter.shared.selection = nil }
    }

    /// Reorder the waiting (queued/paused, non-active) jobs. The active job and history keep their
    /// positions; `offsets` are indices into `waitingQueueJobs`.
    func moveQueued(fromOffsets offsets: IndexSet, toOffset: Int) {
        var waiting = waitingQueueJobs
        waiting.move(fromOffsets: offsets, toOffset: toOffset)
        // Terminal status is authoritative: a job cancelled while still winding down (status
        // .cancelled but activeJobID still pointing at it) must land only in `terminal`, never also
        // in `active` — otherwise it would appear twice in the rebuilt array. The three buckets are
        // therefore disjoint and cover every job.
        let terminal = jobs.filter { $0.status.isTerminal }
        let active = jobs.filter { !$0.status.isTerminal && ($0.status.isActive || $0.id == activeJobID) }
        jobs = active + waiting + terminal
        save()
    }

    /// Queue jobs that aren't the active/downloading one — the reorderable set.
    var waitingQueueJobs: [DownloadJob] {
        jobs.filter { $0.isInQueue && !$0.status.isActive && $0.id != activeJobID }
    }

    // MARK: - Scheduling

    /// Start the next queued job, or `preferred` when the user resumed that one by hand; it runs
    /// even while Pause All holds the rest of the queue.
    private func startNextIfNeeded() {
        guard activeJobID == nil, streamTask == nil else { return }
        guard NetworkPathObserver.shared.isOnline else { return }
        if SettingsStore.shared.settings.pauseOnCellular,
           NetworkPathObserver.shared.isExpensive || NetworkPathObserver.shared.isConstrained { return }
        let wanted = jobs.first { runNext.contains($0.id) && $0.status == .queued }
        guard let next = wanted ?? (isQueuePaused ? nil : jobs.first { $0.status == .queued }) else { return }
        runNext.remove(next.id)
        guard let server = server(for: next) else {
            updateJob(next.id) {
                $0.status = .failed
                $0.errorMessage = "Add a server in Settings to start downloading."
            }
            save()
            return
        }
        startJob(next, server: server)
    }

    private func startJob(_ job: DownloadJob, server: ServerAccount) {
        activeJobID = job.id
        activeIntent = .none
        resumeRequestedForActive = false
        isWaitingForNetwork = false
        perFileBytes = Dictionary(uniqueKeysWithValues: job.files.map { ($0.id.uuidString, $0.downloadedBytes) })

        updateJob(job.id) { $0.status = .downloading; $0.errorMessage = nil }
        if let started = jobs.first(where: { $0.id == job.id }) {
            LiveActivityService.shared.start(jobID: job.id.uuidString, state: contentState(for: started))
        }

        let spec = makeJobSpec(job)
        let config = makeServerConfig(server)

        streamTask = Task { [weak self] in
            guard let self else { return }
            // Fail fast on a server that answers but can't work (a rejected login, not NNTP), instead
            // of showing a download that never makes progress. One that can't be reached at all is
            // the link being down: the engine waits that out, where failing here made every retry
            // during an outage fail again at once.
            let failure = await ServerProbe.test(config)

            // A pause/cancel/network intent may have arrived during the probe — honor it rather
            // than pressing on (which used to let a "cancelled" job keep downloading).
            if self.activeIntent != .none {
                self.handleFinished(job.id, result: .cancelled)
                return
            }
            if let failure, !failure.isConnectivity {
                self.handleFinished(job.id, result: .failed(reason: failure.reason))
                return
            }
            let stream = await self.engine.run(job: spec, server: config)
            for await event in stream {
                self.handle(event, jobID: job.id)
            }
        }
    }

    private func cancelEngine() {
        Task { await engine.cancel() }
    }

    // MARK: - Engine events

    private func handle(_ event: EngineEvent, jobID: UUID) {
        switch event {
        case let .progress(downloadedBytes, bytesPerSecond, connections):
            aggregateBytesPerSecond = bytesPerSecond
            activeConnections = connections
            // Flush accumulated per-file byte counts here (once/sec) rather than on every segment,
            // so a high-throughput job doesn't invalidate the whole list hundreds of times a second.
            updateJob(jobID) { job in
                job.downloadedBytes = downloadedBytes
                for i in job.files.indices {
                    if let bytes = perFileBytes[job.files[i].id.uuidString] {
                        job.files[i].downloadedBytes = bytes
                    }
                }
            }
            updateLiveActivity(jobID)

        case let .segmentCompleted(fileID, _, bytes):
            // Cheap: just accumulate. The UI/model update is coalesced into the 1 Hz progress tick.
            perFileBytes[fileID, default: 0] += bytes

        case .segmentMissing:
            break  // surfaced via the per-job missing count on completion

        case let .fileCompleted(fileID, url, missingSegments):
            updateJob(jobID) { job in
                if let i = job.files.firstIndex(where: { $0.id.uuidString == fileID }) {
                    // `totalBytes` is the sum of the NZB's declared *article* sizes, which include
                    // the yEnc encoding overhead — so decoded bytes top out near 97% of it and a
                    // finished file would look stuck. Snap it, and pin `perFileBytes` too or the
                    // next 1 Hz tick overwrites the snap with the decoded count again. A file with
                    // missing articles keeps its honest, lower figure instead of a fake 100%.
                    if missingSegments == 0 {
                        job.files[i].downloadedBytes = job.files[i].totalBytes
                        perFileBytes[fileID] = job.files[i].totalBytes
                    }
                    // Adopt the name the file actually landed under (from the yEnc header, which
                    // outranks the subject guess) so the UI, `isPar2` and a resumed run all agree
                    // with the disk. The engine falls back to the working directory when finalize
                    // produced no URL — don't take that as a filename.
                    if !url.hasDirectoryPath, FileManager.default.fileExists(atPath: url.path) {
                        job.files[i].filename = url.lastPathComponent
                    }
                }
            }

        case let .waitingForNetwork(waiting):
            engineSaysWaiting = waiting
            isWaitingForNetwork = waiting || !NetworkPathObserver.shared.isOnline
            updateLiveActivity(jobID)

        case let .finished(result):
            handleFinished(jobID, result: result)
        }
    }

    private func handleFinished(_ jobID: UUID, result: EngineResult) {
        streamTask = nil
        aggregateBytesPerSecond = 0
        activeConnections = 0
        // The engine's "link is down" ends with its run; only the interface's own state stays.
        engineSaysWaiting = false
        isWaitingForNetwork = !NetworkPathObserver.shared.isOnline
        let intent = activeIntent
        activeIntent = .none

        // On a successful download, keep the job active and run post-processing.
        if case let .completed(_, missing) = result {
            Task { await self.runPostProcessing(jobID, missingSegments: missing) }
            return
        }

        activeJobID = nil
        switch result {
        case .failed(let reason):
            updateJob(jobID) { $0.status = .failed; $0.errorMessage = reason }
            haptic(.error)
            notify(jobID) { NotificationService.shared.notifyFailed(name: $0.name, reason: reason) }
            LiveActivityService.shared.end()
        case .cancelled:
            switch intent {
            case .pause:
                if resumeRequestedForActive {
                    resumeRequestedForActive = false
                    updateJob(jobID) { if $0.status != .cancelled { $0.status = .queued } }
                } else {
                    updateJob(jobID) { if $0.status != .cancelled { $0.status = .paused } }
                    // Keep the Live Activity alive (paused) so its Resume button stays reachable;
                    // it's replaced if another queued job starts below.
                    updateLiveActivity(jobID)
                }
            case .network:
                updateJob(jobID) { if $0.status != .cancelled { $0.status = .queued } }
                // "Waiting for network", or held by the cellular setting, rather than the old speed.
                updateLiveActivity(jobID)
            case .cancel, .none:
                updateJob(jobID) { $0.status = .cancelled }
                stripSegmentsForHistory(jobID)
                FileLocationService.shared.removeWorkingDirectory(forJobID: jobID)
                LiveActivityService.shared.end()
            }
        case .completed:
            break  // handled above
        }

        save()
        startNextIfNeeded()
    }

    // MARK: - Post-processing (verify → repair → extract → cleanup)

    private func setStep(_ jobID: UUID, _ step: PostProcessingStep?) {
        updateJob(jobID) { job in
            job.currentStep = step
            if let step { job.status = step.jobStatus }
        }
        updateLiveActivity(jobID)
    }

    /// True if the user cancelled this job (cancel sets `.cancelled` synchronously). Used to bail
    /// out of the post-processing pipeline between phases.
    private func wasCancelled(_ jobID: UUID) -> Bool {
        jobs.first(where: { $0.id == jobID })?.status == .cancelled
    }

    private func finishCancelledPostProcessing(_ jobID: UUID) {
        activeJobID = nil
        stripSegmentsForHistory(jobID)
        FileLocationService.shared.removeWorkingDirectory(forJobID: jobID)
        save()
        LiveActivityService.shared.end()
        startNextIfNeeded()
    }

    /// Runs the post-download pipeline on a completed job. Heavy work (PAR2, unrar) runs off the
    /// main actor; status/step updates happen on the main actor between phases. Honors a cancel
    /// issued mid-pipeline instead of force-marking the job completed at the end.
    private func runPostProcessing(_ jobID: UUID, missingSegments: Int) async {
        guard let job = jobs.first(where: { $0.id == jobID }) else { activeJobID = nil; startNextIfNeeded(); return }
        if wasCancelled(jobID) { finishCancelledPostProcessing(jobID); return }

        let workDir = FileLocationService.shared.workingDirectory(forJobID: jobID)
        let configured = FileLocationService.shared.completedDirectory(
            for: job, mode: SettingsStore.shared.settings.folderMode)
        // Its own folder even when an earlier download had the same name: sharing it renamed this
        // one's RAR volumes apart ("x.part01 (2).rar") and let Extract Again reach the other's.
        let destDir = configured == FileLocationService.shared.completeFolder ? configured : Self.unused(configured)
        FileLocationService.shared.ensureDirectory(destDir)
        let settings = SettingsStore.shared.settings

        var notes: [String] = []
        if missingSegments > 0 {
            notes.append(missingSegments == 1 ? "1 article was missing."
                                             : "\(missingSegments) articles were missing.")
        }

        // 1. PAR2 verify (+ repair).
        let par2URLs = await Task.detached { Self.par2Files(in: workDir) }.value
        if !par2URLs.isEmpty {
            if wasCancelled(jobID) { finishCancelledPostProcessing(jobID); return }
            setStep(jobID, .verify)
            // Restore the real filenames first — PAR2 is the only authority on them, and a file
            // sitting there under an obfuscated name verifies as entirely missing. Runs even with
            // verification off: the output names matter either way. One PAR2Job for both, since
            // building it re-reads and re-parses every .par2 file.
            let verifyEnabled = settings.par2VerifyEnabled
            let (renames, verified) = await Task.detached { () -> ([(from: String, to: String)], PAR2VerifyResult?) in
                let par2 = PAR2Job(par2URLs: par2URLs, directory: workDir)
                let renames = par2.restoreNames()
                return (renames, verifyEnabled ? par2.verify() : nil)
            }.value
            applyRenames(renames, to: jobID)
            if let verify = verified, !verify.isComplete {
                if settings.par2RepairEnabled, verify.isRepairable {
                    // Verify can take minutes; a cancel during it must not be overwritten by the next step.
                    if wasCancelled(jobID) { finishCancelledPostProcessing(jobID); return }
                    setStep(jobID, .repair)
                    let repair = await Task.detached { PAR2Job(par2URLs: par2URLs, directory: workDir).repair() }.value
                    switch repair {
                    case .repaired(let n):
                        notes.append(n == 1 ? "PAR2 rebuilt 1 block." : "PAR2 rebuilt \(n) blocks.")
                    case .insufficientRecoveryData(let miss, let avail):
                        notes.append("Repair needs \(miss) recovery blocks and the post came with \(avail).")
                    case .failed(let reason): notes.append("PAR2 repair failed: \(reason)")
                    case .notNeeded: break
                    }
                } else if !verify.isRepairable {
                    notes.append("Some files are damaged and can't be repaired.")
                }
            }
        }

        // 2. Extract RAR archives.
        var didExtract = false
        var extracted: Set<String> = []
        if settings.unrarEnabled, !ArchiveExtractor.firstVolumeArchives(in: workDir).isEmpty {
            if wasCancelled(jobID) { finishCancelledPostProcessing(jobID); return }
            setStep(jobID, .extract)
            let password = job.password
            let outcome = await Task.detached {
                ArchiveExtractor.extract(in: workDir, to: destDir, password: password)
            }.value
            switch outcome {
            case .extracted(let names): didExtract = !names.isEmpty; extracted = names
            case .passwordRequired:
                notes.append("This archive needs a password.")
            case .failed(let reason): notes.append("Extraction failed: \(reason)")
            case .noArchives: break
            }
        }

        // 3. Cleanup + move remaining payload to the completed folder.
        if wasCancelled(jobID) { finishCancelledPostProcessing(jobID); return }
        setStep(jobID, .cleanup)
        let deleteArchives = didExtract && settings.deleteArchivesAfterExtract
        let moved = await Task.detached {
            Self.finalizeFiles(workDir: workDir, destDir: destDir, didExtract: didExtract, deleteArchives: deleteArchives)
        }.value
        guard let moved else {
            // The working directory still holds what didn't move; deleting it, as before, lost the
            // download while it showed as finished. Resume runs post-processing again.
            updateJob(jobID) {
                $0.status = .failed
                $0.currentStep = nil
                $0.errorMessage = "Couldn't move the files to the Downloads folder."
            }
            activeJobID = nil
            save()
            LiveActivityService.shared.end()
            startNextIfNeeded()
            return
        }
        FileLocationService.shared.removeWorkingDirectory(forJobID: jobID)

        if wasCancelled(jobID) { finishCancelledPostProcessing(jobID); return }

        // 4. Mark complete.
        updateJob(jobID) { j in
            j.status = .completed
            j.currentStep = nil
            j.completedAt = Date()
            j.downloadedBytes = j.totalBytes
            // Empty for the flat layout's shared folder; its name would point at complete/complete.
            j.completedFolderRelativePath = destDir == FileLocationService.shared.completeFolder ? "" : destDir.lastPathComponent
            j.errorMessage = notes.isEmpty ? nil : notes.joined(separator: " ")
            j.outputNames = (moved + extracted).sorted()
            j.files = j.files.map { var f = $0; f.segments = []; return f }   // free per-segment metadata
        }
        if let serverID = server(for: job)?.id {
            ServerUsageStore.shared.record(serverID: serverID, bytes: job.totalBytes)
        }
        // A free download is spent here and nowhere else. Not in startJob/startNextIfNeeded (pause
        // is cancel-then-rerun, so those fire many times per download) and not in resume (a failed
        // job retried from History is the same download, not a new one). Idempotent per job id.
        Entitlements.shared.recordCompletedDownload(jobID)
        activeJobID = nil
        haptic(.success)
        notify(jobID) { NotificationService.shared.notifyFinished(name: $0.name, note: $0.errorMessage) }
        pruneHistory()
        save()
        LiveActivityService.shared.end()
        startNextIfNeeded()
    }

    /// Re-run extraction on a finished job's completed folder. Archives are only deleted when
    /// extraction succeeded, so a job whose extraction failed for a since-fixed reason (a password,
    /// a repaired volume) can be finished without downloading everything again. Deliberately
    /// touches no status/step: if the app dies mid-run nothing is left stuck mid-pipeline.
    /// Returns true when the archive needs a password the job doesn't have, so the UI can ask.
    @discardableResult
    func extractAgain(_ jobID: UUID, password: String? = nil) async -> Bool {
        let settings = SettingsStore.shared.settings
        guard let job = jobs.first(where: { $0.id == jobID }) else { return false }
        let dir = FileLocationService.shared.outputFolder(for: job, mode: settings.folderMode)
        // The flat layout's shared folder holds every job's archives: touch only this job's own.
        let own = Set(job.outputNames ?? job.files.map(\.filename))
        let only = dir == FileLocationService.shared.completeFolder ? own : nil
        guard extractingJobIDs.insert(jobID).inserted else { return false }
        defer { extractingJobIDs.remove(jobID) }
        let password = password ?? job.password
        let (outcome, deleted) = await Task.detached {
            let outcome = ArchiveExtractor.extract(in: dir, to: dir, password: password, only: only)
            var deleted: [String] = []
            if case .extracted(let names) = outcome, !names.isEmpty, settings.deleteArchivesAfterExtract {
                deleted = Self.deleteArchives(in: dir, only: only)
            }
            return (outcome, deleted)
        }.value
        updateJob(jobID) { job in
            job.errorMessage = Self.extractionNote(for: outcome)
            // Deleted names go too: a later download landing under one must not count as this job's.
            if case .extracted(let names) = outcome { job.outputNames = own.union(names).subtracting(deleted).sorted() }
            if let password { job.password = password }   // remember a manually entered one
        }
        save()
        return outcome == .passwordRequired
    }

    private static func extractionNote(for outcome: ArchiveExtractor.Outcome) -> String? {
        switch outcome {
        case .extracted(let names): return names.isEmpty ? "The archive contained no files." : nil
        case .noArchives: return "No archives to extract."
        case .passwordRequired: return "This archive needs a password."
        case .failed(let reason): return "Extraction failed: \(reason)"
        }
    }

    /// Returns the names deleted.
    nonisolated private static func deleteArchives(in dir: URL, only: Set<String>?) -> [String] {
        guard let items = try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: nil) else { return [] }
        var deleted: [String] = []
        for item in items where isArchiveFile(item.lastPathComponent) && only?.contains(item.lastPathComponent) ?? true {
            if (try? FileManager.default.removeItem(at: item)) != nil { deleted.append(item.lastPathComponent) }
        }
        return deleted
    }

    /// PAR2 files identified by their packet magic rather than their name. An obfuscated post
    /// delivers them under hash-like names with no extension, and an extension filter then finds
    /// nothing at all — so verification, repair and name restoration would every one of them
    /// silently skip, and the download would finish as a pile of unnamed files.
    nonisolated private static func par2Files(in directory: URL) -> [URL] {
        let magic = Data("PAR2\0PKT".utf8)
        let items = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: nil)) ?? []
        return items.filter { url in
            guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
            defer { try? handle.close() }
            return (try? handle.read(upToCount: magic.count)) == magic
        }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// Keep the job's file list in step with names PAR2 restored on disk.
    private func applyRenames(_ renames: [(from: String, to: String)], to jobID: UUID) {
        guard !renames.isEmpty else { return }
        let map = Dictionary(renames.map { ($0.from, $0.to) }, uniquingKeysWith: { first, _ in first })
        updateJob(jobID) { job in
            for i in job.files.indices {
                if let restored = map[job.files[i].filename] { job.files[i].filename = restored }
            }
        }
    }

    /// Move payload to `destDir`; delete or relocate archive/par2 files per settings. All or
    /// nothing: if one file can't move, the ones already moved go back and this returns nil, so
    /// the caller keeps the working directory. Resume picks up from it, and a file missing there
    /// would come back as a zero-filled one marked complete. Returns the names the files landed under.
    nonisolated private static func finalizeFiles(workDir: URL, destDir: URL, didExtract: Bool, deleteArchives: Bool) -> [String]? {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: workDir, includingPropertiesForKeys: nil) else { return nil }
        let payload = items.filter { $0.lastPathComponent != "checkpoint.json" && $0.pathExtension.lowercased() != "part" }
        let toDelete = payload.filter { didExtract && deleteArchives && isArchiveFile($0.lastPathComponent) }
        var moved: [(from: URL, to: URL)] = []
        for item in payload where !toDelete.contains(item) {
            // Never replaces what is already there: in the shared folder that was another job's
            // file (or one the user put there).
            let dest = unused(destDir.appendingPathComponent(item.lastPathComponent))
            guard (try? fm.moveItem(at: item, to: dest)) != nil else {
                for m in moved { try? fm.moveItem(at: m.to, to: m.from) }
                return nil
            }
            moved.append((item, dest))
        }
        for item in toDelete { try? fm.removeItem(at: item) }
        return moved.map(\.to.lastPathComponent)
    }

    /// `url`, or "name (2).ext", "name (3).ext"… if that is taken, as the Finder does.
    nonisolated private static func unused(_ url: URL) -> URL {
        let dir = url.deletingLastPathComponent()
        // A folder's dots are part of its name ("Some.Release.Name"), not an extension.
        let ext = url.hasDirectoryPath ? "" : url.pathExtension
        let base = ext.isEmpty ? url.lastPathComponent : url.deletingPathExtension().lastPathComponent
        var candidate = url, n = 2
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = dir.appendingPathComponent(ext.isEmpty ? "\(base) (\(n))" : "\(base) (\(n)).\(ext)")
            n += 1
        }
        return candidate
    }

    nonisolated private static func isArchiveFile(_ name: String) -> Bool {
        FileKind.of(filename: name) != .content
    }

    private func networkChanged(online: Bool, expensive: Bool, constrained: Bool, interfaceChanged: Bool) {
        let blockedByPolicy = (expensive || constrained) && SettingsStore.shared.settings.pauseOnCellular
        if !online || blockedByPolicy {
            isWaitingForNetwork = !online
            if activeJobID != nil {
                activeIntent = .network
                cancelEngine()
            }
        } else {
            isWaitingForNetwork = engineSaysWaiting
            if interfaceChanged, activeJobID != nil {
                // Interface handoff (e.g. Wi-Fi → cellular): the in-flight sockets are bound to the
                // now-dead path and would stall until each request times out. Restart the job so it
                // rebuilds connections on the new path; the checkpoint means no re-download.
                activeIntent = .network
                cancelEngine()
            } else {
                startNextIfNeeded()
            }
        }
        refreshLiveActivity()
    }

    // MARK: - Live Activity

    private func contentState(for job: DownloadJob) -> DownloadActivityAttributes.ContentState {
        let remaining = max(0, job.totalBytes - job.downloadedBytes)
        // Post-processing needs no network, and a paused job offers Resume: neither is "waiting".
        let waiting = isWaitingForNetwork && job.status != .paused && job.currentStep == nil
        return DownloadActivityAttributes.ContentState(
            jobName: job.name,
            fractionComplete: job.progress,
            bytesPerSecond: aggregateBytesPerSecond,
            etaDeadline: Format.etaDeadline(remainingBytes: remaining, bytesPerSecond: aggregateBytesPerSecond),
            stepRaw: job.currentStep?.rawValue,
            // A job that isn't running and isn't waiting for the network is held (Pause All, the
            // cellular setting): shown as paused, its Resume starts it, where Pause did nothing.
            isPaused: job.status == .paused || (job.id != activeJobID && !waiting),
            isWaitingForNetwork: waiting,
            additionalJobCount: max(0, jobs.filter { $0.status == .queued }.count)
        )
    }

    private func updateLiveActivity(_ jobID: UUID) {
        guard let job = jobs.first(where: { $0.id == jobID }) else { return }
        LiveActivityService.shared.update(contentState(for: job))
    }

    /// A paused or network-parked job keeps the activity without running, so a change made outside
    /// the engine (pause, resume, cancel, the network) has to be pushed to it here, or it keeps
    /// buttons that do nothing. A job that can no longer run (cancelled, failed) takes it down.
    private func refreshLiveActivity() {
        guard let id = LiveActivityService.shared.jobID.flatMap(UUID.init(uuidString:)) else { return }
        guard let job = jobs.first(where: { $0.id == id }),
              id == activeJobID || job.status == .queued || job.status == .paused else {
            LiveActivityService.shared.end()
            return
        }
        LiveActivityService.shared.update(contentState(for: job))
    }

    // MARK: - History maintenance

    /// Completed and cancelled jobs never resume, so drop their per-segment metadata to keep
    /// `jobs.v1.json` from growing without bound on heavy use. (Failed/paused jobs keep segments so
    /// they remain resumable.)
    private func stripSegmentsForHistory(_ jobID: UUID) {
        updateJob(jobID) { job in
            guard job.status == .completed || job.status == .cancelled else { return }
            job.files = job.files.map { var f = $0; f.segments = []; return f }
        }
    }

    private func pruneHistory() {
        let days = SettingsStore.shared.settings.keepCompletedHistoryDays
        guard days > 0 else { return }
        let cutoff = Date().addingTimeInterval(-Double(days) * 86_400)
        forget { ($0.completedAt ?? $0.addedAt) < cutoff }
    }

    private func haptic(_ type: UINotificationFeedbackGenerator.FeedbackType) {
        UINotificationFeedbackGenerator().notificationOccurred(type)
    }

    /// The notification text needs the job's final name and notes, which only exist after the
    /// status update — look it up rather than passing a stale copy around.
    private func notify(_ jobID: UUID, _ body: (DownloadJob) -> Void) {
        guard let job = jobs.first(where: { $0.id == jobID }) else { return }
        body(job)
    }

    // MARK: - Mapping app models → engine models

    private func server(for job: DownloadJob) -> ServerAccount? {
        if let id = job.assignedServerID, let account = ServerStore.shared.account(id) { return account }
        if let id = SettingsStore.shared.settings.defaultServerID, let account = ServerStore.shared.account(id) { return account }
        return ServerStore.shared.primaryServer
    }

    private func makeServerConfig(_ account: ServerAccount) -> ServerConfig {
        let settings = SettingsStore.shared.settings
        return ServerConfig(
            host: account.host,
            port: account.port,
            useSSL: account.useSSL,
            username: account.username.isEmpty ? nil : account.username,
            password: ServerStore.shared.password(for: account.id),
            maxConnections: max(1, min(account.maxConnections, settings.maxGlobalConnections)),
            bytesPerSecondLimit: max(0, settings.bandwidthCapKBps) * 1024
        )
    }

    private func makeJobSpec(_ job: DownloadJob) -> JobSpec {
        let files = job.files.map { file in
            FileSpec(
                id: file.id.uuidString,
                filename: file.filename,
                groups: file.groups,
                segments: file.segments.map {
                    SegmentSpec(id: $0.id.uuidString, messageID: $0.messageID, byteCount: $0.byteCount, number: $0.number)
                }
            )
        }
        let workDir = FileLocationService.shared.ensureDirectory(
            FileLocationService.shared.workingDirectory(forJobID: job.id))
        return JobSpec(id: job.id.uuidString, files: files, workingDirectory: workDir)
    }

    // MARK: - Helpers

    private func updateJob(_ id: UUID, _ mutate: (inout DownloadJob) -> Void) {
        guard let i = jobs.firstIndex(where: { $0.id == id }) else { return }
        mutate(&jobs[i])
    }

    private func save() { JobStore.shared.save(jobs) }
}
