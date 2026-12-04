//
//  NetworkSettingsView.swift
//  SwiftNZB
//
//  How SwiftNZB uses the network: how many connections, how fast, and whether on cellular. One
//  pane rather than Connections and Bandwidth apart: the first held a single stepper, and "how do
//  I stop it using mobile data" is a network question either way.
//

import SwiftUI

struct NetworkSettingsView: View {
    @Bindable private var settingsStore = SettingsStore.shared

    private var speedLimitEnabled: Binding<Bool> {
        Binding(
            get: { settingsStore.settings.bandwidthCapKBps > 0 },
            set: { settingsStore.settings.bandwidthCapKBps = $0 ? max(settingsStore.settings.bandwidthCapKBps, 5 * 1024) : 0 }
        )
    }

    private var speedLimitMBps: Binding<Int> {
        Binding(
            get: { max(1, settingsStore.settings.bandwidthCapKBps / 1024) },
            set: { settingsStore.settings.bandwidthCapKBps = max(1, $0) * 1024 }
        )
    }

    var body: some View {
        Form {
            Section {
                Stepper(value: $settingsStore.settings.maxGlobalConnections, in: 1...100) {
                    LabeledContent("Total Connections") {
                        Text(verbatim: "\(settingsStore.settings.maxGlobalConnections)")
                    }
                }
            } footer: {
                Text("How many articles download at once. More is faster, up to what your Usenet plan allows. Each server's own limit still applies.")
            }

            Section {
                Toggle("Limit Download Speed", isOn: speedLimitEnabled)
                if settingsStore.settings.bandwidthCapKBps > 0 {
                    LabeledContent("Speed Limit") {
                        HStack(spacing: 6) {
                            TextField("0", value: speedLimitMBps, format: .number)
                                .keyboardType(.numberPad)
                                .multilineTextAlignment(.trailing)
                                .fixedSize()   // sized by its digits, so large text does not clip
                            Text("MB/s").foregroundStyle(.secondary)
                        }
                    }
                }
            } footer: {
                Text("Caps the combined speed of all connections.")
            }

            Section {
                Toggle("Pause on Cellular", isOn: $settingsStore.settings.pauseOnCellular)
            } footer: {
                Text("Downloads pause on cellular and in Low Data Mode, and resume on Wi-Fi.")
            }
        }
        .navigationTitle("Network")
        .navigationBarTitleDisplayMode(.inline)
    }
}
