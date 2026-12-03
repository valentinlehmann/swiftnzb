//
//  HistoryView.swift
//  SwiftNZB
//

import SwiftUI

enum HistorySort: String, CaseIterable, Identifiable {
    case date, size, name, files
    var id: String { rawValue }
    var label: LocalizedStringKey {
        switch self {
        case .date: return "Date"
        case .size: return "Size"
        case .name: return "Name"
        case .files: return "Files"
        }
    }
    /// Direction used when this option is first picked (matches what users expect by default).
    var defaultAscending: Bool {
        switch self {
        case .date: return false   // newest first
        case .size: return false   // largest first
        case .name: return true    // A–Z
        case .files: return false  // most files first
        }
    }
    /// Short description of the current direction, shown under the selected option.
    func directionLabel(ascending: Bool) -> LocalizedStringKey {
        switch self {
        case .date: return ascending ? "Oldest first" : "Newest first"
        case .size: return ascending ? "Smallest first" : "Largest first"
        case .name: return ascending ? "A–Z" : "Z–A"
        case .files: return ascending ? "Fewest files first" : "Most files first"
        }
    }
}

struct HistoryView: View {
    @Binding var selection: UUID?
    @State private var manager = DownloadManager.shared
    @State private var sort: HistorySort = .date
    @State private var ascending = false
    @State private var editing = false
    @State private var checked = Set<UUID>()
    @State private var confirmingClearAll = false
    @State private var query = ""

    private var jobs: [DownloadJob] { sorted(matching(manager.historyJobs)) }

    var body: some View {
        Group {
            if manager.historyJobs.isEmpty {
                EmptyStateView(title: "No Downloads", systemImage: "checkmark.circle",
                               message: "Completed and cancelled downloads appear here.")
            } else {
                listContent
                    .overlay {
                        if jobs.isEmpty {
                            ContentUnavailableView.search(text: query)
                        }
                    }
            }
        }
        .searchable(text: $query, prompt: "Search downloads")
        .navigationTitle("Downloads")
        .toolbar { toolbar }
        .onChange(of: editing) { _, isEditing in if !isEditing { checked.removeAll() } }
        .confirmationDialog("Clear all entries?", isPresented: $confirmingClearAll, titleVisibility: .visible) {
            Button("Clear All", role: .destructive) { manager.clearHistory() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This clears the list. The downloaded files stay where they are in the Files app.")
        }
    }

    // MARK: - List

    private var listContent: some View {
        List(selection: $selection) {
            ForEach(jobs) { job in
                if editing {
                    Button { toggle(job.id) } label: {
                        HStack(spacing: 12) {
                            selectionMark(job.id)
                            row(job)
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(checked.contains(job.id) ? [.isButton, .isSelected] : .isButton)
                } else {
                    NavigationLink(value: job.id) { row(job) }
                        .swipeActions(allowsFullSwipe: false) {
                            Button(role: .destructive) { manager.removeFromHistory(job.id) } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                }
            }
        }
    }

    private func row(_ job: DownloadJob) -> some View {
        let icon = rowIcon(job)
        return HStack {
            Image(systemName: icon.name)
                .foregroundStyle(icon.tint)
                .frame(width: 28)   // keep the title column aligned across glyph widths
            VStack(alignment: .leading, spacing: 2) {
                Text(job.name).lineLimit(1)
                HStack(spacing: 4) {
                    Text("^[\(job.payloadFiles.count) file](inflect: true)")
                    Text(verbatim: "· \(Format.bytes(job.totalBytes)) · \(dateText(job))")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .contentShape(Rectangle())
    }

    /// A finished row shows *what it holds* — film, book, archive — rather than a green checkmark:
    /// in edit mode that checkmark sat right next to the selection checkbox, which read as two
    /// competing controls, and on a screen called "Downloads" "it finished" is the default anyway.
    /// A cancelled or failed row keeps its status glyph, which is exactly when status matters.
    private func rowIcon(_ job: DownloadJob) -> (name: String, tint: Color) {
        guard job.status == .completed else { return (job.status.systemImage, job.status.tint) }
        let payload = job.payloadFiles
        let representative = payload.first { $0.kind == .content } ?? payload.first
        return (FileKind.symbol(forFilename: representative?.filename ?? ""), Color.secondary)
    }

    private func selectionMark(_ id: UUID) -> some View {
        CheckboxView(isChecked: checked.contains(id))
    }

    // MARK: - Toolbar

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            if !manager.historyJobs.isEmpty {
                // Symbols rather than "Edit"/"Done" text, so iPhone Duo can put these in its side bar.
                Button {
                    withAnimation { editing.toggle() }
                } label: {
                    Label(editing ? "Done" : "Select", systemImage: editing ? "checkmark" : "checkmark.circle")
                }
            }
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
            if editing {
                Button(role: .destructive) {
                    manager.removeFromHistory(checked)
                    checked.removeAll()
                } label: {
                    Label("Delete", systemImage: "trash")
                }
                .disabled(checked.isEmpty)
            } else if !manager.historyJobs.isEmpty {
                Menu {
                    Section("Sort By") {
                        ForEach(HistorySort.allCases) { option in
                            sortButton(option)
                        }
                    }
                    Divider()
                    Button(role: .destructive) { confirmingClearAll = true } label: {
                        Label("Clear All", systemImage: "trash")
                    }
                } label: {
                    // Not an ellipsis: that symbol belongs to the system overflow menu.
                    Label("Options", systemImage: "arrow.up.arrow.down")
                }
            }
        }
    }

    /// A sort row: tapping the already-selected option flips the direction (like Files).
    @ViewBuilder
    private func sortButton(_ option: HistorySort) -> some View {
        Button {
            if sort == option {
                ascending.toggle()
            } else {
                sort = option
                ascending = option.defaultAscending
            }
        } label: {
            if sort == option {
                // The arrow doubles as the selection indicator and shows the direction.
                Label {
                    Text(option.label)
                    Text(option.directionLabel(ascending: ascending))
                } icon: {
                    Image(systemName: ascending ? "chevron.up" : "chevron.down")
                }
            } else {
                Text(option.label)
            }
        }
    }

    // MARK: - Helpers

    private func toggle(_ id: UUID) {
        if checked.contains(id) { checked.remove(id) } else { checked.insert(id) }
    }

    private func dateText(_ job: DownloadJob) -> String {
        (job.completedAt ?? job.addedAt).formatted(date: .abbreviated, time: .omitted)
    }

    /// Name search. The name is what the user typed at import and what the output folder is
    /// called, so it's the only field worth matching.
    private func matching(_ list: [DownloadJob]) -> [DownloadJob] {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return list }
        return list.filter { $0.name.localizedStandardContains(trimmed) }
    }

    private func sorted(_ list: [DownloadJob]) -> [DownloadJob] {
        let ascendingOrder: [DownloadJob]
        switch sort {
        case .date:
            ascendingOrder = list.sorted { ($0.completedAt ?? $0.addedAt) < ($1.completedAt ?? $1.addedAt) }
        case .size:
            ascendingOrder = list.sorted { $0.totalBytes < $1.totalBytes }
        case .name:
            ascendingOrder = list.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        case .files:
            ascendingOrder = list.sorted { $0.payloadFiles.count < $1.payloadFiles.count }
        }
        return ascending ? ascendingOrder : ascendingOrder.reversed()
    }
}
