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

struct RootView: View {
    @State private var showingSettings = false

    var body: some View {
        TabView {
            Tab("Library", systemImage: "books.vertical") {
                LibraryView()
            }
            Tab("Updates", systemImage: "bell") {
                UpdatesView()
            }
            Tab("Browse", systemImage: "globe") {
                BrowseView()
            }
            Tab("Search", systemImage: "magnifyingglass", role: .search) {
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
    RootView()
        .environment(library)
        .environment(library.extensions)
        .modelContainer(library.database)
}
