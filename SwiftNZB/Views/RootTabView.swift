//
//  RootTabView.swift
//  SwiftNZB
//
//  A single adaptive TabView: on iPhone the floating tab bar (on the side of iPhone Duo's outer
//  display), on iPad the top tab strip with a toggleable sidebar. Using one component (rather than
//  swapping TabView ↔ NavigationSplitView on size-class changes) preserves navigation state through
//  iPad multitasking resizes and iPhone Duo opening and closing.
//
//  Queue and Downloads are list/detail screens, so each is a NavigationSplitView: list and job side
//  by side on a regular-width display (iPhone Duo's inner display, iPad), collapsed to one stack on
//  a compact one. The system keeps both columns clear of the fold.
//

import SwiftUI

struct RootTabView: View {
    @State private var router = AppRouter.shared
    @State private var manager = DownloadManager.shared

    var body: some View {
        TabView(selection: $router.section) {
            ForEach(AppSection.allCases) { section in
                Tab(section.title, systemImage: section.systemImage, value: section) {
                    content(section)
                }
                // Status at a glance from the tab bar, which iPhone Duo keeps on screen beside the content.
                .badge(section == .queue ? manager.queueJobs.count : 0)
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        .tabBarMinimizeBehavior(.onScrollDown)
    }

    @ViewBuilder
    private func content(_ section: AppSection) -> some View {
        switch section {
        case .queue, .history:
            NavigationSplitView {
                if section == .queue { QueueView(selection: $router.selection[section]) }
                else { HistoryView(selection: $router.selection[section]) }
            } detail: {
                NavigationStack {
                    if let id = router.selection[section] {
                        JobDetailView(jobID: id).id(id)
                    } else {
                        ContentUnavailableView("No Download Selected", systemImage: "arrow.down.circle")
                    }
                }
            }
            .navigationSplitViewStyle(.balanced)
        case .settings:
            NavigationStack { SettingsView() }
        }
    }
}
