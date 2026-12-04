//
//  RootView.swift
//  SwiftNZB
//
//  One screen, Downloads, with Settings as a sheet behind its gear button: settings are visited
//  rarely and are not a peer of the list, so a tab bar for them only cost the list its bottom rows.
//
//  Downloads is a list/detail screen, so it is a NavigationSplitView: list and job side by side on a
//  regular-width display (iPhone Duo's inner display, iPad), collapsed to one stack on a compact
//  one. The system keeps both columns clear of the fold.
//

import SwiftUI

struct RootView: View {
    @State private var importer = ImportCoordinator.shared
    @State private var router = AppRouter.shared
    /// Both columns from the start: on an iPad held upright the system would otherwise begin with
    /// the detail alone, hiding the gear (and through it SwiftNZB Pro) and the welcome actions.
    @State private var columns = NavigationSplitViewVisibility.all

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            // A stack of its own, so the Show All page replaces the list in this column (as a Mail
            // mailbox does) and the job it opens appears beside it, rather than the page taking the
            // detail column and losing its place to the first job it opens.
            NavigationStack {
                DownloadsView(selection: $router.selection)
            }
                // Wide enough on iPad for the title beside Settings, More, Add and the sidebar
                // button, which the default column cut to "Downlo…".
                .navigationSplitViewColumnWidth(min: 320, ideal: 400, max: 480)
        } detail: {
            // A stack per selection, not one stack around the `if`: with the latter, folding
            // iPhone Duo with a job open collapses to that job with no back button.
            if let id = router.selection {
                NavigationStack { JobDetailView(jobID: id) }.id(id)
            } else {
                // Also beside an empty list, as Mail shows "No Message Selected" beside "No Mail":
                // left out, the detail column is a blank white page.
                ContentUnavailableView("No Download Selected", systemImage: "arrow.down.circle")
            }
        }
        .navigationSplitViewStyle(.balanced)
        .sheet(isPresented: $router.isShowingSettings) {
            // Form-sized on iPad, as the Add Server and purchase sheets are: a settings list
            // stretched to page width is mostly empty row.
            SettingsView()
                .presentationSizing(.form)
        }
        .sheet(isPresented: $importer.isPresentingConfirm) {
            if let job = importer.pendingJob {
                ImportConfirmView(job: job)
                    // A second NZB opened while the sheet is up replaces the job: fresh state for it,
                    // or the sheet kept the first one's name and file picks and Add did nothing.
                    .id(job.id)
                    .presentationSizing(.form)
            }
        }
        .sheet(isPresented: $importer.isPresentingPaywall) {
            // Mutually exclusive with the confirm sheet: handle(url:) sets exactly one of them.
            NavigationStack { PaywallView(reason: .limitReached, isModal: true) }
                .presentationSizing(.form)
        }
        .alert("Import Failed", isPresented: $importer.isPresentingError) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(importer.errorMessage ?? "")
        }
    }
}
