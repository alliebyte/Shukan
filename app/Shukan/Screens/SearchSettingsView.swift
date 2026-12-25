//
//  SearchSettingsView.swift
//  Shukan
//
//  Settings › Search: where the search bar sits on the Search tab.
//

import SwiftUI

struct SearchSettingsView: View {
    @AppStorage(SearchBarPosition.storageKey) private var position = SearchBarPosition.bottom

    var body: some View {
        List {
            Picker("Search bar", selection: $position) {
                Text("Bottom").tag(SearchBarPosition.bottom)
                Text("Top").tag(SearchBarPosition.top)
            }
            .pickerStyle(.inline)
        }
        .navigationTitle("Search")
        .pushedScreen()
    }
}

#Preview {
    NavigationStack { SearchSettingsView() }
}
