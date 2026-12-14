//
//  AddServerView.swift
//  SwiftNZB
//

import SwiftUI

struct AddServerView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var viewModel: AddServerViewModel
    @State private var confirmingDiscard = false
    @State private var saveTask: Task<Void, Never>?
    /// True when presented as a sheet (no navigation back button), so a Cancel button is shown.
    /// When pushed (e.g. from Settings), the back button cancels until something is changed.
    private let isModal: Bool

    init(existing: ServerAccount? = nil, isModal: Bool = false) {
        _viewModel = State(initialValue: AddServerViewModel(existing: existing))
        self.isModal = isModal
    }

    var body: some View {
        Form {
            if let serverID = viewModel.editingServerID {
                Section("Usage") {
                    ServerUsageRows(serverID: serverID)
                }
            }

            Section("Server") {
                field("Name", prompt: Text("My Server")) { TextField("Name", text: $viewModel.name, prompt: $0) }
                field("Host", prompt: Text(verbatim: "news.example.com")) { TextField("Host", text: $viewModel.host, prompt: $0) }
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .keyboardType(.URL)
                    .textContentType(.URL)
                Toggle("Use SSL", isOn: $viewModel.useSSL)
                field("Port", prompt: Text(verbatim: String(ServerAccount.defaultPort(useSSL: viewModel.useSSL)))) { TextField("Port", text: $viewModel.portText, prompt: $0) }
                    .keyboardType(.numberPad)
                if !viewModel.portText.isEmpty, !viewModel.hasValidPort {
                    Text("Enter a port between 1 and 65535.")
                        .font(.caption).foregroundStyle(.red)
                }
            }

            Section("Authentication") {
                field("Username", prompt: Text("Optional")) { TextField("Username", text: $viewModel.username, prompt: $0) }
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .textContentType(.username)
                field("Password", prompt: Text("Optional")) { SecureField("Password", text: $viewModel.password, prompt: $0) }
                    .textContentType(.password)
            }

            Section("Performance") {
                field("Max Connections", prompt: Text(verbatim: "20")) { TextField("Max Connections", text: $viewModel.maxConnectionsText, prompt: $0) }
                    .keyboardType(.numberPad)
            }

            Section {
                Button {
                    Task { await viewModel.test() }
                } label: {
                    HStack {
                        Text("Test Connection")
                        Spacer()
                        switch viewModel.testState {
                        case .idle: EmptyView()
                        case .testing: ProgressView()
                        case .success: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).accessibilityLabel("Connected")
                        case .failure: Image(systemName: "xmark.circle.fill").foregroundStyle(.red).accessibilityLabel("Failed")
                        }
                    }
                }
                .disabled(!viewModel.canSave || viewModel.testState == .testing)

                if case let .failure(message) = viewModel.testState {
                    Text(message).font(.caption).foregroundStyle(.red)
                } else if case .success = viewModel.testState {
                    Text("The server accepted the login.").font(.caption).foregroundStyle(.green)
                } else if !viewModel.isEditing {
                    Text("Saving checks the connection first.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        // A number pad has no Return key, and on iPhone Duo's outer display it covers the fields
        // below Port: a swipe down is the only way past it.
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle(viewModel.isEditing ? "Edit Server" : "Add Server")
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { viewModel.loadPassword() }
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if viewModel.testState == .testing {
                    ProgressView()
                } else {
                    Button("Save", systemImage: "checkmark", role: .confirm) {
                        saveTask = Task { if await viewModel.commit() { dismiss() } }
                    }
                    .disabled(!viewModel.canSave)
                }
            }
            // With unsaved changes Cancel stands in for the back button, so leaving asks first.
            if isModal || viewModel.hasChanges {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", systemImage: "xmark", role: .cancel) {
                        if viewModel.hasChanges { confirmingDiscard = true } else { dismiss() }
                    }
                }
            }
        }
        .navigationBarBackButtonHidden(viewModel.hasChanges)   // also stops the edge swipe back
        .interactiveDismissDisabled(viewModel.hasChanges)
        // On the Form, not the toolbar button: a dialog hung off a button the system has moved into
        // the overflow menu never presents.
        .confirmationDialog("Discard your changes?", isPresented: $confirmingDiscard, titleVisibility: .visible) {
            // A new server's Save may still be testing the connection; it must not save afterwards.
            Button("Discard Changes", role: .destructive) { saveTask?.cancel(); dismiss() }
            Button("Keep Editing", role: .cancel) {}
        }
    }

    /// A labelled row, as in Settings › Mail › Accounts: the label stays visible once the field is
    /// filled in, so "563" or "8" still says what it is. The field keeps the label as its
    /// accessibility name.
    private func field(
        _ label: LocalizedStringKey, prompt: Text, @ViewBuilder _ content: (Text) -> some View
    ) -> some View {
        LabeledContent(label) {
            content(prompt).multilineTextAlignment(.trailing)
        }
    }
}
