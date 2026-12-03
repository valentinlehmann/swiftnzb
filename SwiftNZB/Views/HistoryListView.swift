//
//  HistoryListView.swift
//  SwiftNZB
//
//  Every finished, or every cancelled, download: pushed from the "Show All" row under that section
//  on Downloads. The full, sortable, searchable list the History tab used to be, for one status, so
//  Downloads itself stays short.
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

struct HistoryListView: View {
    let status: JobStatus
    @Binding var selection: UUID?
    @State private var manager = DownloadManager.shared
    @State private var sort: HistorySort = .date
    @State private var ascending = false
    @State private var selecting = false
    @State private var checked = Set<UUID>()
    @State private var confirmingClear = false
    @State private var query = ""

    private var jobs: [DownloadJob] {
        let trimmed = query.trimmingCharacters(in: .whitespaces)
        let all = manager.historyJobs.filter { $0.status == status }
        return sorted(trimmed.isEmpty ? all : all.filter { $0.name.localizedStandardContains(trimmed) })
    }

    var body: some View {
        let jobs = jobs
        // No selection while selecting: a tap only ticks the box, it does not also open the job.
        List(selection: selecting ? .constant(nil) : $selection) {
            ForEach(jobs) { row($0) }
        }
        .overlay {
            if jobs.isEmpty {
                if query.isEmpty {
                    ContentUnavailableView(status == .cancelled ? "No Cancelled Downloads" : "No Finished Downloads",
                                           systemImage: "tray")
                } else {
                    ContentUnavailableView.search(text: query)
                }
            }
        }
        .searchable(text: $query, prompt: status == .cancelled ? "Search Cancelled" : "Search Finished")
        .navigationTitle(status == .cancelled ? "Cancelled" : "Finished")
        .toolbar { toolbar(isEmpty: jobs.isEmpty) }
        .onChange(of: selecting) { _, isSelecting in if !isSelecting { checked.removeAll() } }
        .confirmationDialog(status == .cancelled ? "Clear all cancelled downloads?" : "Clear all finished downloads?",
                            isPresented: $confirmingClear, titleVisibility: .visible) {
            Button("Clear All", role: .destructive) {
                manager.removeFromHistory(Set(manager.historyJobs.filter { $0.status == status }.map(\.id)))
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This clears the list. The downloaded files stay where they are in the Files app.")
        }
    }

    // Items always there, with their conditions inside: an item that comes and goes is rebuilt as
    // the list changes, and a tap landing mid-rebuild is lost.
    @ToolbarContentBuilder
    private func toolbar(isEmpty: Bool) -> some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            if selecting {
                Button(role: .destructive) {
                    // Only rows still on screen: a search can hide a ticked row.
                    manager.removeFromHistory(checked.intersection(Set(self.jobs.map(\.id))))
                    checked.removeAll()
                } label: {
                    Label("Delete", systemImage: "trash")
                }
                .disabled(checked.isEmpty)
            } else if !isEmpty {
                Menu {
                    Section("Sort By") {
                        ForEach(HistorySort.allCases) { sortButton($0) }
                    }
                    // Not while searching: "all" would reach past the matches on screen.
                    if query.isEmpty {
                        Button(role: .destructive) { confirmingClear = true } label: {
                            Label("Clear All", systemImage: "trash")
                        }
                    }
                } label: {
                    Label("Sort", systemImage: "arrow.up.arrow.down")
                }
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            // Done stays after the last job is deleted, or select mode could not be left.
            if selecting || !isEmpty {
                Button { withAnimation { selecting.toggle() } } label: {
                    Label(selecting ? "Done" : "Select", systemImage: selecting ? "checkmark" : "checkmark.circle")
                }
            }
        }
    }

    @ViewBuilder
    private func row(_ job: DownloadJob) -> some View {
        if selecting {
            Button { toggle(job.id) } label: {
                HStack(spacing: 12) {
                    CheckboxView(isChecked: checked.contains(job.id))
                    HistoryRow(job: job)
                }
            }
            .buttonStyle(.plain)
            .accessibilityAddTraits(checked.contains(job.id) ? [.isButton, .isSelected] : .isButton)
        } else {
            NavigationLink(value: job.id) { HistoryRow(job: job) }
                .swipeActions(allowsFullSwipe: false) {
                    Button(role: .destructive) { manager.removeFromHistory(job.id) } label: {
                        Label("Delete", systemImage: "trash")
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

    private func toggle(_ id: UUID) {
        if checked.contains(id) { checked.remove(id) } else { checked.insert(id) }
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

/// A finished, failed or cancelled job as a list row, on Downloads and on its Show All page.
struct HistoryRow: View {
    let job: DownloadJob

    var body: some View {
        let icon = rowIcon
        HStack {
            Image(systemName: icon.name)
                .foregroundStyle(icon.tint)
                .frame(width: 28)   // keep the title column aligned across glyph widths
            VStack(alignment: .leading, spacing: 2) {
                Text(job.name).lineLimit(1)
                HStack(spacing: 4) {
                    Text("^[\(job.payloadFiles.count) file](inflect: true)")
                    Text(verbatim: "· \(Format.bytes(job.totalBytes)) · \((job.completedAt ?? job.addedAt).formatted(date: .abbreviated, time: .omitted))")
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .contentShape(Rectangle())
    }

    /// A finished row shows *what it holds* — film, book, archive — rather than a green checkmark:
    /// in select mode that checkmark sat right next to the selection checkbox, which read as two
    /// competing controls, and under "Finished" "it finished" is the default anyway.
    /// A cancelled or failed row keeps its status glyph, which is exactly when status matters.
    private var rowIcon: (name: String, tint: Color) {
        guard job.status == .completed else { return (job.status.systemImage, job.status.tint) }
        let payload = job.payloadFiles
        let representative = payload.first { $0.kind == .content } ?? payload.first
        return (FileKind.symbol(forFilename: representative?.filename ?? ""), Color.secondary)
    }
}
