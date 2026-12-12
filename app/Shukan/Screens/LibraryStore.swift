// SPDX-License-Identifier: MPL-2.0

import ShukanBridge
import ShukanExtensions
import SwiftData
import SwiftUI

@Model final class LibraryEntry {
    var uuid = UUID()
    var added = Date()
    var sourceID = ""
    var seriesURL = ""
    var package = ""
    var adult = false
    var sourceName = ""
    var title = ""
    var cover: String?
    var status = ""
    // Keep the exact input (including opaque memo) apart from the display snapshot.
    var routeData = Data()
    var metadata = Data()

    init(route: SeriesRoute, details: SeriesDetails) throws {
        sourceID = route.source.id.rawValue
        seriesURL = route.manga.url
        sourceName = route.source.name
        package = route.package
        adult = route.adult
        routeData = try JSONEncoder().encode(route)
        try update(details)
    }

    func update(_ details: SeriesDetails) throws {
        let snapshot = Manga(url: seriesURL, title: details.title, thumbnailUrl: details.thumbnailUrl,
                             artist: details.artist, author: details.author, description: details.description,
                             genres: details.genres, status: details.status ?? .unknown)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = try encoder.encode(snapshot)
        guard data != metadata else { return }
        metadata = data
        title = snapshot.title
        cover = snapshot.thumbnailUrl
        status = snapshot.status.rawValue
    }

    var route: SeriesRoute? { try? JSONDecoder().decode(SeriesRoute.self, from: routeData) }
    var snapshot: Manga? { try? JSONDecoder().decode(Manga.self, from: metadata) }
}

@Model final class LibraryCategory {
    var uuid = UUID()
    var name = ""
    var created = Date()
    var position = 0

    // Existing categories all start at zero. Preserve their creation order until the first move.
    static let displayOrder = [SortDescriptor(\LibraryCategory.position), SortDescriptor(\LibraryCategory.created)]

    init(name: String) { self.name = name }
}

@Model final class CategoryMembership {
    var entryID = UUID()
    var categoryID = UUID()

    init(entry: LibraryEntry, category: LibraryCategory) {
        entryID = entry.uuid
        categoryID = category.uuid
    }
}

@Observable final class LibraryStore {
    let database: ModelContainer
    let extensions: ExtensionsModel
    var grouping: Grouping {
        didSet { UserDefaults.standard.set(grouping.rawValue, forKey: "library.lastGrouping") }
    }
    var saveFailed = false

    init(folder: URL = .applicationSupportDirectory) throws {
        database = try AppStores.open(in: folder,
                                      library: [LibraryEntry.self, LibraryCategory.self, CategoryMembership.self])
        extensions = .live(database: database)
        let defaults = UserDefaults.standard
        grouping = Grouping(rawValue: defaults.string(forKey: Grouping.launchKey) ?? "")
            ?? Grouping(rawValue: defaults.string(forKey: "library.lastGrouping") ?? "") ?? .none
    }

    func write(_ action: (ModelContext) throws -> Void) {
        let context = database.mainContext
        do {
            try action(context)
            try context.save()
        } catch {
            context.rollback()
            saveFailed = true
        }
    }

    func remove(_ entry: LibraryEntry) {
        write { context in
            let id = entry.uuid
            let matches = FetchDescriptor<CategoryMembership>(predicate: #Predicate { $0.entryID == id })
            for link in try context.fetch(matches) { context.delete(link) }
            context.delete(entry)
        }
    }
}

enum Grouping: String, CaseIterable {
    static let launchKey = "library.launchGrouping"
    case none, source, status, category

    var title: LocalizedStringKey {
        switch self {
        case .none: "No grouping"
        case .source: "Source"
        case .status: "Status"
        case .category: "Category"
        }
    }
}
