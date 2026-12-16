//
//  AppRouter.swift
//  SwiftNZB
//

import Foundation
import Observation

/// App-wide navigation state, so imports and deep links can route the one screen there is.
@MainActor
@Observable
final class AppRouter {
    static let shared = AppRouter()
    /// True when the screenshot lane launched the app with `-startSection`. Debug-only affordances
    /// hide themselves so they cannot end up in a store screenshot.
    static let isScreenshotRun: Bool = {
        #if DEBUG
        return UserDefaults.standard.string(forKey: "startSection") != nil
        #else
        return false
        #endif
    }()

    #if DEBUG && targetEnvironment(simulator)
    static let usesDemoJobs = isScreenshotRun && UserDefaults.standard.bool(forKey: "demoJobs")

    func presentStoreSheet() async {
        guard Self.usesDemoJobs,
              let section = UserDefaults.standard.string(forKey: "startSection"),
              section == "wide-settings" || section == "wide-import" else { return }
        // Let the split view finish selecting the active job before presenting a sheet.
        do {
            try await Task.sleep(for: .seconds(1))
        } catch { return }
        if section == "wide-settings" {
            isShowingSettings = true
            return
        }
        SettingsStore.shared.settings.fileSelectionOnImport = true
        let files = ["Coast", "Mountains", "Forest"].enumerated().map { index, name in
            var file = NZBFileSummary(subject: name, filename: name + ".zip", groups: [], segments: [])
            file.totalBytes = 340_000_000 - index * 75_000_000
            return file
        }
        ImportCoordinator.shared.pendingJob = DownloadJob(name: "Travel photos", files: files)
        ImportCoordinator.shared.isPresentingConfirm = true
    }
    #endif

    /// The Settings sheet. An import closes it, or its confirm sheet would have nowhere to show.
    var isShowingSettings: Bool = {
        #if DEBUG
        // Lets the screenshot lane open straight onto Settings: `simctl launch … -startSection
        // settings`. Foundation maps `-key value` launch arguments into UserDefaults, so this needs
        // no argument parsing. Compiled out of Release, so it cannot ship.
        return UserDefaults.standard.string(forKey: "startSection") == "settings"
        #else
        return false
        #endif
    }()
    /// The job the Downloads split view shows: beside the list on a wide display, pushed on a narrow one.
    var selection: UUID?

    private init() {}
}
