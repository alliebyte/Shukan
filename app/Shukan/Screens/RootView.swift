//
//  RootView.swift
//  Shukan
//
//  The app shell: the stock tab bar with Library, Updates, and Browse.
//  Settings opens as a sheet from the gear button of every main screen.
//

import SwiftUI
import SwiftData

enum AppTab: Hashable {
    case library, updates, browse
}

struct RootView: View {
    @Environment(LibraryUpdateManager.self) private var updater
    @AppStorage(ExtensionSettings.showAdultKey) private var showAdult = false
    @Environment(\.scenePhase) private var scenePhase
    @State private var selectedTab: AppTab = .library
    @State private var imports = ImportInbox()
    @State private var showingSettings = false

    var body: some View {
        TabView(selection: $selectedTab) {
            Tab("Library", systemImage: "books.vertical", value: AppTab.library) {
                LibraryView()
            }
            Tab("Updates", systemImage: "bell", value: AppTab.updates) {
                UpdatesView()
            }
            .badge(updater.visibleUnseenCount(showAdult: showAdult))
            Tab("Browse", systemImage: "globe", value: AppTab.browse) {
                BrowseView()
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        .tabBarMinimizeBehavior(.onScrollDown)
        .environment(imports)
        .onOpenURL { url in
            guard url.isFileURL else { return }
            InboxCopies.shared.received(url)
            imports.incomingFiles.append(url)
            selectedTab = .browse
        }
        .onChange(of: updater.opensUpdates, initial: true) { openUpdates() }
        .onChange(of: scenePhase) { openUpdates() }
        .environment(\.showSettings, ShowSettingsAction { showingSettings = true })
        .sheet(isPresented: $showingSettings) {
            SettingsView()
        }
        .debugLaunch()
    }

    /// Of several windows, only one in use follows a tapped notification.
    private func openUpdates() {
        guard updater.opensUpdates, scenePhase == .active else { return }
        updater.opensUpdates = false
        selectedTab = .updates
    }
}

#Preview {
    let library = try! LibraryStore(folder: URL.temporaryDirectory.appending(path: UUID().uuidString))
    let updater = LibraryUpdateManager(library: library)
    RootView()
        .environment(library)
        .environment(library.extensions)
        .environment(updater)
        .modelContainer(library.database)
}
