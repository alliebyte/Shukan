//
//  RootView.swift
//  Shukan
//
//  The app shell: the stock tab bar with Library, Updates, Browse and Search (the tab with the
//  search role; on iOS 27 it sits in the bar and opens its own page, on iPad it is a sidebar row).
//  Settings opens as a sheet from the gear button of every main screen.
//

import SwiftUI
import SwiftData

enum AppTab: Hashable {
    case library, updates, browse, search
}

struct RootView: View {
    @Environment(LibraryUpdateManager.self) private var updater
    @AppStorage(ExtensionSettings.showAdultKey) private var showAdult = false
    @Binding var selectedTab: AppTab
    @State private var showingSettings = false

    init(selectedTab: Binding<AppTab> = .constant(.library)) {
        _selectedTab = selectedTab
    }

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
            Tab("Search", systemImage: "magnifyingglass", value: AppTab.search, role: .search) {
                SearchView()
            }
        }
        .tabViewStyle(.sidebarAdaptable)
        .tabBarMinimizeBehavior(.onScrollDown)
        .environment(\.showSettings, ShowSettingsAction { showingSettings = true })
        .sheet(isPresented: $showingSettings) {
            SettingsView()
        }
        .debugLaunch()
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
