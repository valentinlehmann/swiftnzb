//
//  BackgroundSettingsView.swift
//  SwiftNZB
//

import SwiftUI

struct BackgroundSettingsView: View {
    @Bindable private var settingsStore = SettingsStore.shared

    var body: some View {
        Form {
            Section {
                Toggle("Notify When a Download Ends", isOn: $settingsStore.settings.notifyOnFinish)
            } footer: {
                Text("Get notified when a download finishes or fails while SwiftNZB isn't open.")
            }

            Section {
                Toggle("Keep Screen Awake", isOn: $settingsStore.settings.keepScreenAwakeWhileDownloading)
                    .onChange(of: settingsStore.settings.keepScreenAwakeWhileDownloading) {
                        DownloadManager.shared.refreshIdleTimer()
                    }
            } footer: {
                Text("The screen stays on while a download runs. iOS drops the Usenet connections as soon as the app leaves the foreground, and locking the screen does exactly that, so a download stops shortly after the screen goes dark.")
            }

            Section {
                Toggle("Only When Charging", isOn: $settingsStore.settings.requireExternalPowerForBackground)
            } footer: {
                Text("Resume downloads in the background only while charging.")
            }

            Section {
                Text("iOS won't keep a Usenet connection alive in the background, so large downloads need the app open. When you leave, SwiftNZB finishes the article it is on and saves its place. It resumes when iOS next gives it time to run, or as soon as you reopen the app.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } header: {
                Text("Background Downloads")
            }
        }
        .navigationTitle("Background & Notifications")
        .navigationBarTitleDisplayMode(.inline)
    }
}
