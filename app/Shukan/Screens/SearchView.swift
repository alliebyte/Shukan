//
//  SearchView.swift
//  Shukan
//
//  The Search tab. A Library | Sources switch picks what is searched; it starts on Library every
//  time. Library will search as you type; Sources only when the Search key is pressed, since every
//  installed source is asked over the network. Nothing exists to search yet, so only the empty
//  states show.
//
//  The search bar sits at the bottom (the default) or the top, set in Settings › Search. The
//  bottom bar is built by hand because on iOS 27 the stock bottom search field draws under the tab
//  bar; the top one is the stock search field with its own scope switch.
//

import SwiftUI

enum SearchScope: Hashable {
    case library, sources
}

enum SearchBarPosition: String {
    case bottom, top

    static let storageKey = "searchBarPosition"
}

struct SearchView: View {
    @AppStorage(SearchBarPosition.storageKey) private var position = SearchBarPosition.bottom
    @State private var query = ""
    @State private var scope = SearchScope.library
    /// The text last submitted with the Search key, for the Sources scope.
    @State private var submitted = ""
    @FocusState private var fieldFocused: Bool

    /// No sources can be installed before M6.
    private let hasSources = false

    var body: some View {
        NavigationStack {
            searchBar(
                List {
                }
                .overlay {
                    emptyState
                }
                .mainScreen("Search")
                .scrollDismissesKeyboard(.immediately)
            )
            .onChange(of: query) {
                if query.isEmpty { submitted = "" }
            }
        }
    }

    @ViewBuilder
    private func searchBar(_ content: some View) -> some View {
        switch position {
        case .bottom:
            content
                .safeAreaBar(edge: .bottom) {
                    bottomSearchBar
                }
        case .top:
            content
                .searchable(text: $query)
                .searchScopes($scope, activation: .onSearchPresentation) {
                    Text("Library").tag(SearchScope.library)
                    Text("Sources").tag(SearchScope.sources)
                }
                .onSubmit(of: .search) {
                    submitted = query
                }
        }
    }

    /// The search field above the tab bar (and above the keyboard while typing), with the scope
    /// switch over it and a close button while the field is in use. Centered and at most 600
    /// points wide, so it does not stretch across an iPad.
    private var bottomSearchBar: some View {
        VStack(spacing: 10) {
            Picker("Search in", selection: $scope) {
                Text("Library").tag(SearchScope.library)
                Text("Sources").tag(SearchScope.sources)
            }
            .pickerStyle(.segmented)

            HStack(spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("Search", text: $query)
                        .focused($fieldFocused)
                        .submitLabel(.search)
                        .autocorrectionDisabled()
                        .onSubmit { submitted = query }
                    if !query.isEmpty {
                        Button("Clear", systemImage: "xmark.circle.fill") { query = "" }
                            .labelStyle(.iconOnly)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 16)
                .frame(height: 48)
                .glassEffect(.regular.interactive(), in: .capsule)

                if fieldFocused {
                    Button("Close", systemImage: "xmark") {
                        query = ""
                        fieldFocused = false
                    }
                    .labelStyle(.iconOnly)
                    .font(.title3)
                    .frame(width: 48, height: 48)
                    .glassEffect(.regular.interactive(), in: .circle)
                }
            }
        }
        .frame(maxWidth: 600)
        .padding(.horizontal)
        .padding(.bottom, 8)
        .animation(.default, value: fieldFocused)
    }

    @ViewBuilder
    private var emptyState: some View {
        switch scope {
        case .library:
            if query.isEmpty {
                ContentUnavailableView("Search your library", systemImage: "books.vertical",
                                       description: Text("Find series you've added by title."))
            } else {
                ContentUnavailableView.search(text: query)
            }
        case .sources:
            if !hasSources {
                ContentUnavailableView("No sources installed", systemImage: "puzzlepiece.extension",
                                       description: Text("Install extensions from Browse first."))
            } else if submitted.isEmpty {
                ContentUnavailableView("Search sources", systemImage: "globe",
                                       description: Text("Type a title and press Search to look in every installed source."))
            } else {
                ContentUnavailableView.search(text: submitted)
            }
        }
    }
}

#Preview {
    SearchView()
}
