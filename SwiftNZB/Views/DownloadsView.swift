//
//  DownloadsView.swift
//  SwiftNZB
//
//  One list for every job, like Files: the running download, the queue, and below them what
//  failed and what finished. A finished job just moves down a section.
//

import SwiftUI
import UniformTypeIdentifiers

struct DownloadsView: View {
    @Binding var selection: UUID?
    /// Owned here and handed to the List: a toolbar button writing the inherited `\.editMode`
    /// never reached the List, so no reorder handles appeared.
    @State private var editMode: EditMode = .inactive
    @State private var manager = DownloadManager.shared
    @State private var isImporting = false
    @State private var cancelCandidate: DownloadJob?
    @State private var entitlements = Entitlements.shared
    @State private var showingPaywall = false
    @State private var showingAddServer = false
    @State private var servers = ServerStore.shared
    @State private var router = AppRouter.shared
    @State private var query = ""

    private var nzbTypes: [UTType] {
        [UTType("de.valentinlehmann.swiftnzb.nzb"), UTType(filenameExtension: "nzb"), .xml]
            .compactMap { $0 }
    }

    private var activeJobs: [DownloadJob] {
        matching(manager.queueJobs.filter { $0.status.isActive || $0.id == manager.activeJobID })
    }
    private var waitingJobs: [DownloadJob] { matching(manager.waitingQueueJobs) }
    /// Finished, failed and cancelled jobs, searched, newest first.
    private var historyJobs: [DownloadJob] { matching(manager.historyJobs) }
    private var showsList: Bool {
        servers.hasServers && !(manager.queueJobs.isEmpty && manager.historyJobs.isEmpty)
    }

    var body: some View {
        // NOTE: a real container (ZStack) — not a Group — so the presentation
        // modifiers below are hosted on one stable view. With a Group, modifiers
        // attach to each child individually, so the .fileImporter would be torn
        // down when the empty↔list content swaps mid-presentation, leaving
        // `isImporting` stuck `true` and the dialog permanently unopenable.
        ZStack {
            // No server is first run again even with old jobs listed: nothing here works without one.
            if showsList { list } else { emptyState }
        }
        .overlay(alignment: .bottom) { freeTierBanner }
        .animation(.default, value: entitlements.freeDownloadsRemaining)
        .sheet(isPresented: $showingPaywall) {
            NavigationStack { PaywallView(isModal: true) }
                .presentationSizing(.form)
        }
        .sheet(isPresented: $showingAddServer) {
            NavigationStack { AddServerView(isModal: true) }
                .presentationSizing(.form)
        }
        .navigationTitle("Downloads")
        .toolbar { toolbar }
        // The Show All rows: every finished or every cancelled job, as its own page.
        .navigationDestination(for: JobStatus.self) { HistoryListView(status: $0, selection: $selection) }
        .fileImporter(isPresented: $isImporting, allowedContentTypes: nzbTypes, allowsMultipleSelection: false) { result in
            if case let .success(urls) = result, let url = urls.first {
                ImportCoordinator.shared.handle(url: url)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard servers.hasServers,
                  let url = urls.first(where: { $0.pathExtension.lowercased() == "nzb" }) ?? urls.first else { return false }
            ImportCoordinator.shared.handle(url: url)
            return true
        }
        .confirmationDialog("Cancel this download?", isPresented: cancelBinding, titleVisibility: .visible) {
            Button("Cancel Download", role: .destructive) {
                if let id = cancelCandidate?.id { manager.cancel(id) }
                cancelCandidate = nil
            }
            Button("Keep Downloading", role: .cancel) { cancelCandidate = nil }
        } message: {
            Text("SwiftNZB deletes the partly downloaded files.")
        }
    }

    private var cancelBinding: Binding<Bool> {
        Binding(get: { cancelCandidate != nil }, set: { if !$0 { cancelCandidate = nil } })
    }

    /// Single entry point for both the empty-state and toolbar "Add NZB" buttons.
    /// Guards against re-triggering while the picker is already presenting so
    /// rapid taps can't desync the presentation state.
    private func presentImporter() {
        guard !isImporting else { return }
        isImporting = true
    }

    @ViewBuilder
    private var emptyState: some View {
        if !servers.hasServers {
            // First run happens inside the app rather than on a screen of its own:
            // Settings is already there to look at, and nothing but the server
            // stands between the user and their first download.
            ContentUnavailableView {
                Label("Welcome to SwiftNZB", systemImage: "arrow.down.circle")
            } description: {
                Text("Add your Usenet server, then import an NZB to start downloading.")
            } actions: {
                Button("Add Server") { showingAddServer = true }
                    .buttonStyle(.glassProminent)
            }
        } else {
            importEmptyState
        }
    }

    private var importEmptyState: some View {
        ContentUnavailableView {
            Label("No Downloads", systemImage: "tray.and.arrow.down")
        } description: {
            if isOutOfFreeDownloads {
                Text("You have used your 10 free downloads. SwiftNZB Pro removes the limit. Everything you already downloaded stays where it is.")
            } else {
                Text("Import an NZB file to start downloading.")
            }
        } actions: {
            if isOutOfFreeDownloads {
                // Straight to the offer. Sending them through the file picker first, only to be
                // refused by the import gate, wastes a trip.
                Button("SwiftNZB Pro") { showingPaywall = true }
                    .buttonStyle(.glassProminent)
            } else {
                Button("Add NZB") { presentImporter() }
                    .buttonStyle(.glassProminent)
            }
        }
    }

    private var isOutOfFreeDownloads: Bool {
        !entitlements.isPro && entitlements.freeDownloadsRemaining == 0
    }

    /// Only appears at the very end of the free tier, and only while there is a queue to look at.
    /// Before that the count lives in Settings and nothing interrupts.
    @ViewBuilder
    private var freeTierBanner: some View {
        if !entitlements.isPro, entitlements.freeDownloadsRemaining <= 2, !manager.queueJobs.isEmpty {
            Button {
                showingPaywall = true
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "sparkles")
                        .foregroundStyle(Color.accentColor)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("^[\(entitlements.freeDownloadsRemaining) free download](inflect: true) left")
                            .font(.subheadline.weight(.medium))
                        Text("SwiftNZB Pro removes the limit")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .glassEffect(.regular, in: .rect(cornerRadius: 18))
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    private var list: some View {
        let history = historyJobs
        let failed = history.filter { $0.status == .failed }
        let finished = history.filter { $0.status == .completed }
        let cancelled = history.filter { $0.status == .cancelled }
        let active = activeJobs
        let waiting = waitingJobs
        return List(selection: $selection) {
            if let active = manager.activeJob, !matching([active]).isEmpty {
                Section {
                    summaryHeader(active)
                        .listRowBackground(Color.clear)
                }
                .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                Section { summaryRows(active) }
            }
            if !active.isEmpty {
                Section("Downloading") { ForEach(active) { jobRow($0) } }
            }
            if !waiting.isEmpty {
                Section("Queued") {
                    // Offsets into a filtered list are not offsets into the queue.
                    ForEach(waiting) { jobRow($0) }
                        .onMove(perform: query.isEmpty ? { manager.moveQueued(fromOffsets: $0, toOffset: $1) } : nil)
                }
            }
            if !failed.isEmpty {
                Section("Failed") { ForEach(failed) { historyRow($0) } }
            }
            if !finished.isEmpty {
                Section("Finished") { previewRows(finished, .completed) }
            }
            // Last: the user stopped these on purpose, so they are the least likely to need a look.
            if !cancelled.isEmpty {
                Section("Cancelled") { previewRows(cancelled, .cancelled) }
            }
        }
        .overlay {
            if active.isEmpty && waiting.isEmpty && history.isEmpty {
                ContentUnavailableView.search(text: query)
            }
        }
        .searchable(text: $query, prompt: "Search downloads")
        .overlay(alignment: .bottom) {
            if manager.isWaitingForNetwork {
                Label("Waiting for network…", systemImage: "wifi.exclamationmark")
                    .font(.caption)
                    .padding(.horizontal, 12).padding(.vertical, 8)
                    .glassEffect(.regular, in: .capsule)
                    .padding(.bottom, 8)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.default, value: manager.isWaitingForNetwork)
        .environment(\.editMode, $editMode)
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        // In every state, empty and reordering included: it is the way to Settings, and through it
        // to SwiftNZB Pro, which App Review has to be able to find at all times.
        ToolbarItem(placement: .topBarLeading) {
            Button { router.isShowingSettings = true } label: { Label("Settings", systemImage: "gearshape") }
                // Under another sheet ⌘, does not reach this button (iPadOS hands it to the system
                // Settings app), so it cannot ask for a sheet with nowhere to present.
                .keyboardShortcut(",", modifiers: .command)
        }
        if editMode.isEditing {
            // Stays when cancelling leaves one queued job, or reorder mode could not be left.
            ToolbarItem(placement: .topBarTrailing) {
                Button { withAnimation { editMode = .inactive } } label: { Label("Done", systemImage: "checkmark") }
            }
        } else {
            // One item each, always there, with the condition inside: an item that comes and goes,
            // or a group of them, is rebuilt on every progress tick of a running download, and a tap
            // landing mid-rebuild is lost.
            ToolbarItem(placement: .topBarTrailing) {
                if showsList && !manager.queueJobs.isEmpty {
                    Button {
                        if manager.isQueuePaused { manager.resumeAll() } else { manager.pauseAll() }
                    } label: {
                        Label(
                            manager.isQueuePaused ? "Resume All" : "Pause All",
                            systemImage: manager.isQueuePaused ? "play.fill" : "pause.fill"
                        )
                    }
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                if showsList && canReorder {
                    Button { withAnimation { editMode = .active } } label: {
                        Label("Reorder", systemImage: "arrow.up.arrow.down")
                    }
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                if servers.hasServers {
                    Button { presentImporter() } label: { Label("Add NZB", systemImage: "plus") }
                        .keyboardShortcut("n", modifiers: .command)
                } else {
                    // Text, not icon-only: the review notes send App Review to "the SwiftNZB Pro button
                    // at the top right of the welcome screen", by this label.
                    Button("SwiftNZB Pro") { showingPaywall = true }
                }
            }
        }
    }

    private var canReorder: Bool { waitingJobs.count > 1 && query.isEmpty }

    @ViewBuilder
    private func summaryHeader(_ job: DownloadJob) -> some View {
        HStack(spacing: 14) {
            progressRing(job)
            VStack(alignment: .leading, spacing: 4) {
                Text(job.name).font(.headline).lineLimit(1)
                Text(manager.isWaitingForNetwork ? "Waiting for network…" : job.status.title)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .contentTransition(.opacity)
            }
            Spacer()
        }
        .padding(.vertical, 4)
    }

    /// The active download's numbers, as rows rather than a tile grid (the same move the detail
    /// page made). A stat only gets a row where it means something: a paused or post-processing
    /// job has no speed, no ETA and no open connections, and four dashes said nothing.
    @ViewBuilder
    private func summaryRows(_ job: DownloadJob) -> some View {
        let remaining = max(0, job.totalBytes - job.downloadedBytes)
        let downloading = job.status == .downloading
        if downloading {
            StatRow("Speed", Format.speed(manager.aggregateBytesPerSecond))
        }
        StatRow("Remaining", Format.bytes(remaining))
        if downloading {
            if let eta = Format.eta(remainingBytes: remaining,
                                    bytesPerSecond: manager.aggregateBytesPerSecond) {
                StatRow("ETA", eta)
            }
            StatRow("Connections", "\(manager.activeConnections)")
        }
    }

    private func progressRing(_ job: DownloadJob) -> some View {
        ZStack {
            Circle().stroke(Color.secondary.opacity(0.2), lineWidth: 6)
            Circle()
                .trim(from: 0, to: job.progress)
                .stroke(job.status.tint, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.easeInOut(duration: 0.3), value: job.progress)
            Text(verbatim: Format.percent(job.progress))
                .font(.caption.monospacedDigit().weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .contentTransition(.numericText())
                .animation(.default, value: job.progress)
        }
        .frame(width: 58, height: 58)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Progress")
        .accessibilityValue(Format.percent(job.progress))
    }

    @ViewBuilder
    private func jobRow(_ job: DownloadJob) -> some View {
        NavigationLink(value: job.id) {
            JobRowView(
                job: job,
                bytesPerSecond: job.id == manager.activeJobID ? manager.aggregateBytesPerSecond : 0
            )
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) { cancelCandidate = job } label: {
                Label("Cancel", systemImage: "xmark")
            }
            if job.status == .paused || job.status == .failed {
                Button { manager.resume(job.id) } label: { Label("Resume", systemImage: "play.fill") }
                    .tint(.green)
            } else if job.status == .downloading || job.status == .queued {
                Button { manager.pause(job.id) } label: { Label("Pause", systemImage: "pause.fill") }
                    .tint(.orange)
            }
        }
    }

    // MARK: - Finished and failed

    /// Finished and Cancelled show their five newest jobs and, past that, a "Show All" row that
    /// pushes the whole section as its own sortable page, as the App Store and Music push "See All".
    /// Downloads stays short with a long history, and a download that just finished is always on
    /// screen. Search shows every match: a match must never sit behind the cap. Failed is never
    /// capped, because every failed job still wants something from the user.
    @ViewBuilder
    private func previewRows(_ jobs: [DownloadJob], _ status: JobStatus) -> some View {
        let cap = 5
        ForEach(query.isEmpty ? Array(jobs.prefix(cap)) : jobs) { historyRow($0) }   // newest first
        if jobs.count > cap && query.isEmpty && !editMode.isEditing {
            // A navigation link, not a button with a drawn chevron: the system draws the arrow where
            // rows have one (iPhone, Duo) and leaves it off in the iPad sidebar, with the native
            // highlight either way.
            NavigationLink(value: status) {
                Text("Show All (\(Text(verbatim: "\(jobs.count)")))")
                    .padding(.leading, 36)   // under the job titles, past the row icons
            }
            // Two such rows can be on screen; VoiceOver says which section each one opens.
            .accessibilityLabel(status == .cancelled ? "Show All Cancelled" : "Show All Finished")
            .accessibilityValue(Text(verbatim: "\(jobs.count)"))
        }
    }

    private func historyRow(_ job: DownloadJob) -> some View {
        NavigationLink(value: job.id) { HistoryRow(job: job) }
            .swipeActions(edge: .leading) {
                // A failed job keeps its partial files, so it can pick up where it stopped.
                if job.status == .failed {
                    Button { manager.resume(job.id) } label: { Label("Retry", systemImage: "arrow.clockwise") }
                        .tint(.green)
                }
            }
            .swipeActions(allowsFullSwipe: false) {
                Button(role: .destructive) { manager.removeFromHistory(job.id) } label: {
                    Label("Delete", systemImage: "trash")
                }
            }
    }

    /// Name search. The name is what the user typed at import and what the output folder is
    /// called, so it's the only field worth matching.
    private func matching(_ list: [DownloadJob]) -> [DownloadJob] {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return list }
        return list.filter { $0.name.localizedStandardContains(trimmed) }
    }
}
