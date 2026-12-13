//
//  ImportCoordinator.swift
//  SwiftNZB
//
//  Single entry point for .nzb imports (file picker, share sheet / Open-in, Copy-to-SwiftNZB).
//  Parses the NZB, then drives the confirmation sheet before enqueueing.
//

import Foundation
import Observation

@MainActor
@Observable
final class ImportCoordinator {
    static let shared = ImportCoordinator()

    var pendingJob: DownloadJob?
    var isPresentingConfirm = false
    var isPresentingPaywall = false
    var errorMessage: String?
    var isPresentingError = false

    private init() {}

    func handle(url: URL) {
        // Whatever comes next (confirm, paywall, error) shows over Downloads; an open Settings
        // sheet would leave it nowhere to present.
        AppRouter.shared.isShowingSettings = false
        // Asked once, here. This is where all four ingress paths meet, and it is before
        // NZBImporter copies the .nzb into the app's nzb folder — refusing any later would leave
        // an orphan file in Documents that nothing ever cleans up.
        guard Entitlements.shared.canAddDownload else {
            isPresentingPaywall = true
            return
        }
        do {
            pendingJob = try NZBImporter.shared.importNZB(at: url)
            isPresentingConfirm = true
        } catch {
            errorMessage = error.localizedDescription
            isPresentingError = true
        }
    }

    func confirm(name: String, serverID: UUID?, selectedFileIDs: Set<UUID>) {
        guard let job = pendingJob else { return }
        let chosenName = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? job.name : name
        let selectedFiles = job.files.filter { selectedFileIDs.contains($0.id) }
        guard !selectedFiles.isEmpty else { return }

        // Rebuild the job from only the chosen files so totals reflect the selection.
        let newJob = DownloadJob(id: job.id, name: chosenName, files: selectedFiles,
                                 addedAt: job.addedAt, assignedServerID: serverID,
                                 password: job.password)
        // Remember the pick as the new default so it's preselected next time.
        if let serverID { SettingsStore.shared.settings.defaultServerID = serverID }
        DownloadManager.shared.enqueue(newJob)
        clear()
    }

    func clear() {
        pendingJob = nil
        isPresentingConfirm = false
    }

    /// Deliberately no re-check in `confirm`: the gate already ran before the sheet opened. If
    /// other jobs finish while the sheet sits open the queue can end up one past the limit, which
    /// is bounded at one (there is a single `pendingJob`) and favours the customer.
}
