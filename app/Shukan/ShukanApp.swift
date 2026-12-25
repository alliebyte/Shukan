// SPDX-License-Identifier: MPL-2.0

import SwiftData
import SwiftUI
import UserNotifications

@main
struct ShukanApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(ExtensionSettings.showAdultKey) private var showAdult = false
    @State private var library: LibraryStore?
    @State private var updater: LibraryUpdateManager?
    @State private var selectedTab: AppTab = .library
    private let notificationDelegate = UpdateNotificationDelegate()

    init() {
        WebBridge.install()
        let store = try? LibraryStore()
        let updater = store.map { LibraryUpdateManager(library: $0) }
        _library = State(initialValue: store)
        _updater = State(initialValue: updater)
        notificationDelegate.updater = updater
        UNUserNotificationCenter.current().delegate = notificationDelegate
    }

    var body: some Scene {
        let currentUpdater = updater
        WindowGroup {
            if let library, let updater {
                @Bindable var library = library
                RootView(selectedTab: $selectedTab)
                    .environment(library)
                    .environment(library.extensions)
                    .environment(updater)
                    .modelContainer(library.database)
                    .task {
                        await library.extensions.loadSaved()
                        library.downloads.start()
                        await updater.refreshNotificationStatus()
                        await updater.refreshOnOpenIfDue()
                    }
                    .task { await library.downloads.watchNetwork() }
                    // A file opens in the window already there, not in a new one beside an open import.
                    .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
                    .onOpenURL { url in
                        guard url.isFileURL else { return }
                        library.incomingFiles.append(url)
                        selectedTab = .browse
                    }
                    .onChange(of: updater.opensUpdates, initial: true) { _, opens in
                        guard opens else { return }
                        updater.opensUpdates = false
                        selectedTab = .updates
                    }
                    .onChange(of: scenePhase, initial: true) { _, newPhase in
                        library.downloads.conditions.isAppOpen = newPhase != .background
                    }
                    .onChange(of: scenePhase) { _, newPhase in
                        switch newPhase {
                        case .active:
                            Task { await updater.refreshOnOpenIfDue() }
                        case .background:
                            updater.scheduleBackgroundRefresh()
                        default:
                            break
                        }
                    }
                    .onChange(of: showAdult) { _, isShown in
                        if !isShown {
                            updater.clearDeliveredUpdateNotifications()
                        }
                    }
                    .alert("Downloads", isPresented: Binding(
                        get: { library.downloads.errorMessage != nil },
                        set: { if !$0 { library.downloads.errorMessage = nil } }
                    )) {
                        Button("OK") {}
                    } message: {
                        Text(library.downloads.errorMessage ?? "")
                    }
                    .alert("Couldn’t save library changes", isPresented: $library.saveFailed) {
                        Button("OK") {}
                    } message: {
                        Text("Check the available storage on this device and try again.")
                    }
            } else {
                ContentUnavailableView {
                    Label("Couldn’t open storage", systemImage: "externaldrive.badge.exclamationmark")
                } actions: {
                    Button("Try Again") {
                        let store = try? LibraryStore()
                        library = store
                        updater = store.map { LibraryUpdateManager(library: $0) }
                        notificationDelegate.updater = updater
                    }
                }
            }
        }
        .backgroundTask(.appRefresh(LibraryUpdateManager.backgroundTaskIdentifier)) {
            await currentUpdater?.runBackgroundRefresh()
        }
    }
}
