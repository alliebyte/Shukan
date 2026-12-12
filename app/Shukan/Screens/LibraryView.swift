// SPDX-License-Identifier: MPL-2.0

import ShukanBridge
import ShukanExtensions
import SwiftData
import SwiftUI

struct LibrarySourceUnavailable: Error {}

extension ExtensionsModel {
    /// A cold launch can open a series before Browse has loaded any sources.
    func libraryService(package: String, source: SourceID) async throws -> any SourceServing {
        await loadSaved()
        guard let item = installed.first(where: { $0.packageName == package }),
              !item.contentWarning.isAdult || UserDefaults.standard.bool(forKey: ExtensionSettings.showAdultKey),
              !missingJars.contains(package), !working.contains(package) else { throw LibrarySourceUnavailable() }
        let service = try await HostRuntime.shared.start().task.value.service
        try Task.checkCancellation()
        guard installed.contains(item), !working.contains(package) else { throw LibrarySourceUnavailable() }
        let loaded = try await service.load(jar: jar(of: item), sha256: item.convertedFromAPK == true ? item.sha256 : nil)
        guard loaded.sources.contains(where: { $0.id == source }) else { throw LibrarySourceUnavailable() }
        return service
    }
}

struct LibraryView: View {
    @Environment(LibraryStore.self) private var library
    @AppStorage(ExtensionSettings.showAdultKey) private var showAdult = false
    @Query(sort: \LibraryEntry.added, order: .reverse) private var entries: [LibraryEntry]
    @Query(sort: LibraryCategory.displayOrder) private var categories: [LibraryCategory]
    @Query private var memberships: [CategoryMembership]
    @State private var managing = false
    @State private var collapsed: Set<String> = []

    private struct Group: Identifiable {
        let id: String
        let title: String
        let items: [LibraryEntry]
    }

    private var groups: [Group] {
        let hidden = Set(library.extensions.installed.filter { $0.contentWarning.isAdult }.map(\.packageName))
        let visible = entries.filter { showAdult || (!$0.adult && !hidden.contains($0.package)) }
        guard !visible.isEmpty else { return [] }
        switch library.grouping {
        case .none:
            return [Group(id: "", title: "", items: visible)]
        case .source, .status:
            let source = library.grouping == .source
            return Dictionary(grouping: visible, by: { source ? $0.sourceID : $0.status }).map { key, items in
                let title = source ? items[0].sourceName : SeriesView.statusText(MangaStatus(rawValue: key) ?? .unknown)
                return Group(id: key, title: title, items: items)
            }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .category:
            let links = Dictionary(grouping: memberships, by: \.categoryID)
            var assigned = Set<UUID>()
            var result: [Group] = []
            for category in categories {
                let ids = Set(links[category.uuid, default: []].map(\.entryID))
                assigned.formUnion(ids)
                let items = visible.filter { ids.contains($0.uuid) }
                if !items.isEmpty {
                    result.append(Group(id: category.uuid.uuidString, title: category.name, items: items))
                }
            }
            let rest = visible.filter { !assigned.contains($0.uuid) }
            if !rest.isEmpty {
                result.append(Group(id: "", title: String(localized: "Uncategorized"), items: rest))
            }
            return result
        }
    }

    var body: some View {
        @Bindable var library = library
        NavigationStack {
            let sections = groups
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 24) {
                    ForEach(sections) { group in
                        VStack(alignment: .leading, spacing: 12) {
                            if library.grouping != .none {
                                Button {
                                    withAnimation {
                                        if !collapsed.insert(group.id).inserted { collapsed.remove(group.id) }
                                    }
                                } label: {
                                    HStack {
                                        Image(systemName: collapsed.contains(group.id) ? "chevron.right" : "chevron.down")
                                            .font(.caption.bold())
                                        Text(group.title).font(.headline)
                                        Text(group.items.count, format: .number).foregroundStyle(.secondary)
                                        Spacer()
                                    }
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                            if !collapsed.contains(group.id) || library.grouping == .none {
                                grid(group.items)
                            }
                        }
                    }
                }
                .padding()
            }
            .overlay {
                if sections.isEmpty {
                    ContentUnavailableView("Your library is empty", systemImage: "books.vertical",
                                           description: Text("Series you add from Browse appear here."))
                }
            }
            .mainScreen("Library")
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Menu {
                        Picker("Group by", selection: $library.grouping) {
                            ForEach(Grouping.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                        Divider()
                        Button("Manage Categories", systemImage: "folder") { managing = true }
                    } label: {
                        Label("Group by", systemImage: "line.3.horizontal.decrease")
                    }
                    Button("History", systemImage: "clock.arrow.circlepath") {}.disabled(true)
                }
                ToolbarSpacer(.fixed, placement: .topBarTrailing)
            }
            .onChange(of: library.grouping) { collapsed.removeAll() }
            .sheet(isPresented: $managing) { CategoryEditor(entry: nil) }
            .navigationDestination(for: SeriesRoute.self) { route in
                let snapshot = entries.first {
                    $0.sourceID == route.source.id.rawValue && $0.seriesURL == route.manga.url
                }?.snapshot
                SeriesView(route: route, snapshot: snapshot, fromLibrary: true, provider: provider(for: route))
            }
        }
    }

    private func provider(for route: SeriesRoute) -> @Sendable () async throws -> any SourceServing {
        let extensions = library.extensions
        return { try await extensions.libraryService(package: route.package, source: route.source.id) }
    }

    private func grid(_ items: [LibraryEntry]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 110, maximum: 160), spacing: 12, alignment: .top)], spacing: 16) {
            ForEach(items) { entry in
                if let route = entry.route {
                    NavigationLink(value: route) {
                        MangaCell(manga: Manga(url: entry.seriesURL, title: entry.title, thumbnailUrl: entry.cover),
                                  source: route.source.id, provider: provider(for: route))
                    }
                    .buttonStyle(.plain)
                } else {
                    ContentUnavailableView(entry.title, systemImage: "exclamationmark.triangle")
                }
            }
        }
    }
}
