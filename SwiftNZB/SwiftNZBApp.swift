//
//  SwiftNZBApp.swift
//  SwiftNZB
//

import SwiftUI

@main
struct SwiftNZBApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            RootView()
                .task { Entitlements.shared.start() }
                .onOpenURL { url in
                    if url.isFileURL { ImportCoordinator.shared.handle(url: url) }
                }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background:
                BackgroundTaskService.shared.beginWindDown()
                BackgroundTaskService.shared.scheduleProcessing(
                    requireExternalPower: SettingsStore.shared.settings.requireExternalPowerForBackground)
                // Persist resume state now, not only if the wind-down window expires.
                Task { await DownloadManager.shared.flushForSuspension() }
            case .active:
                BackgroundTaskService.shared.endWindDown()
                // The only cover for a subscription lapsing: a renewal produces a transaction, an
                // expiry produces none. A StoreKit sheet only takes the scene to .inactive, which
                // falls through to `default` below, so nothing here disturbs a running download.
                Task { await PurchaseStore.shared.refreshEntitlement() }
            default:
                break
            }
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        // BGTaskScheduler handlers must be registered before launch completes.
        BackgroundTaskService.shared.registerHandlers()
        // Likewise the Transaction.updates listener: unfinished transactions are delivered once,
        // shortly after launch, and are lost if nothing is listening. That is how an offer code
        // redeemed in the App Store reaches the app at all.
        PurchaseStore.shared.start()
        // Before the first frame: from a `.task` the list drew once empty ("No Downloads") and then
        // faded to the restored queue on every cold launch.
        DownloadManager.shared.start()
        // A tap into a field puts the caret at the end of its text, not wherever the tap fell: in a
        // short right-aligned field ("563") the tap usually lands before the value. Long-press still
        // moves it. Next turn, so the tap's own caret placement has happened first.
        // swiftlint:disable:next discarded_notification_center_observer - lives as long as the app
        NotificationCenter.default.addObserver(forName: UITextField.textDidBeginEditingNotification,
                                               object: nil, queue: .main) { note in
            guard let field = note.object as? UITextField else { return }
            Task { @MainActor in field.selectedTextRange = field.textRange(from: field.endOfDocument, to: field.endOfDocument) }
        }
        return true
    }
}
