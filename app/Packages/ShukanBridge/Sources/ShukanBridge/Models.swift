// SPDX-License-Identifier: MPL-2.0

import Foundation

// The shared types of docs/bridge-contract.md section 4, field for field. Unknown fields in an
// answer are ignored; optional fields that have no value are left out when encoding.

/// A source's identity. The host sends it as a decimal string (the numbers do not fit every
/// JSON tool), so it is kept as text and never converted to a number.
public struct SourceID: Hashable, Sendable, Codable, RawRepresentable, ExpressibleByStringLiteral, CustomStringConvertible {
    public let rawValue: String

    public init(rawValue: String) { self.rawValue = rawValue }
    public init(_ rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { self.rawValue = value }

    public init(from decoder: any Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(String.self)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    public var description: String { rawValue }
}

// MARK: - Host and extensions

public struct HostInfo: Hashable, Sendable, Codable {
    public let contractVersion: Int
    public let hostVersion: String
    public let java: String

    public init(contractVersion: Int, hostVersion: String, java: String) {
        self.contractVersion = contractVersion
        self.hostVersion = hostVersion
        self.java = java
    }
}

/// A cookie in the host's jar (`cookies.get`, `cookies.set`). `domain` has no leading dot; `hostOnly`
/// false means it also goes to subdomains; `expiresAt` (milliseconds since 1970) is nil for a session cookie.
public struct HostCookie: Hashable, Sendable, Codable {
    public let name: String
    public let value: String
    public let domain: String
    public let path: String
    public let hostOnly: Bool
    public let secure: Bool
    public let httpOnly: Bool
    public let expiresAt: Int64?

    public init(name: String, value: String, domain: String, path: String = "/", hostOnly: Bool,
                secure: Bool = false, httpOnly: Bool = false, expiresAt: Int64? = nil) {
        self.name = name
        self.value = value
        self.domain = domain
        self.path = path
        self.hostOnly = hostOnly
        self.secure = secure
        self.httpOnly = httpOnly
        self.expiresAt = expiresAt
    }
}

public struct ExtensionInfo: Hashable, Sendable, Codable {
    public let packageName: String
    public let versionName: String
    /// The manifest's `android:versionCode`, if it has one.
    public let versionCode: Int?
    public let extensionLib: String?
    public let nsfw: Bool
    public let entryClass: String
    /// SHA-256 of the certificate the jar is signed with, as 64 lowercase hex digits; nil if the jar
    /// is unsigned. A jar whose contents do not match its signature fails with `extensionInvalid`.
    public let signingKey: String?

    public init(packageName: String, versionName: String, versionCode: Int? = nil, extensionLib: String?, nsfw: Bool,
                entryClass: String, signingKey: String? = nil) {
        self.packageName = packageName
        self.versionName = versionName
        self.versionCode = versionCode
        self.extensionLib = extensionLib
        self.nsfw = nsfw
        self.entryClass = entryClass
        self.signingKey = signingKey
    }
}

public struct SourceInfo: Hashable, Sendable, Codable {
    public let id: SourceID
    public let name: String
    /// What the extension says: `en`, `ja`, `all`, `multi`, ...
    public let lang: String
    public let supportsLatest: Bool
    /// Missing for sources that are not HTTP sources.
    public let baseUrl: String?
    public let isConfigurable: Bool

    public init(id: SourceID, name: String, lang: String, supportsLatest: Bool, baseUrl: String?, isConfigurable: Bool) {
        self.id = id
        self.name = name
        self.lang = lang
        self.supportsLatest = supportsLatest
        self.baseUrl = baseUrl
        self.isConfigurable = isConfigurable
    }
}

public struct LoadedExtension: Hashable, Sendable, Codable {
    public let info: ExtensionInfo
    public let sources: [SourceInfo]
    /// Sources of the extension that cannot be browsed and were left out.
    public let skippedSources: Int

    public init(info: ExtensionInfo, sources: [SourceInfo], skippedSources: Int) {
        self.info = info
        self.sources = sources
        self.skippedSources = skippedSources
    }

    private enum CodingKeys: String, CodingKey {
        case info = "extension"
        case sources, skippedSources
    }
}

// MARK: - Series, chapters, pages

public enum MangaStatus: String, Hashable, Sendable, Codable {
    case unknown, ongoing, completed, licensed, publishingFinished, cancelled, onHiatus

    public init(from decoder: any Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        self = MangaStatus(rawValue: text) ?? .unknown
    }
}

public enum UpdateStrategy: String, Hashable, Sendable, Codable {
    case alwaysUpdate, onlyFetchOnce

    public init(from decoder: any Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        self = UpdateStrategy(rawValue: text) ?? .alwaysUpdate
    }
}

public struct Manga: Hashable, Sendable, Codable {
    /// Site-relative address; with the source ID it is the series' identity everywhere.
    public var url: String
    public var title: String
    public var thumbnailUrl: String?
    public var artist: String?
    public var author: String?
    public var description: String?
    public var genres: [String]
    public var status: MangaStatus
    public var updateStrategy: UpdateStrategy
    public var initialized: Bool
    /// The extension's private notes. Never read; always passed back unchanged.
    public var memo: JSONValue

    public init(
        url: String, title: String, thumbnailUrl: String? = nil, artist: String? = nil, author: String? = nil,
        description: String? = nil, genres: [String] = [], status: MangaStatus = .unknown,
        updateStrategy: UpdateStrategy = .alwaysUpdate, initialized: Bool = false, memo: JSONValue = .emptyObject
    ) {
        self.url = url
        self.title = title
        self.thumbnailUrl = thumbnailUrl
        self.artist = artist
        self.author = author
        self.description = description
        self.genres = genres
        self.status = status
        self.updateStrategy = updateStrategy
        self.initialized = initialized
        self.memo = memo
    }

    private enum CodingKeys: String, CodingKey {
        case url, title, thumbnailUrl, artist, author, description, genres, status, updateStrategy, initialized, memo
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        url = try c.decode(String.self, forKey: .url)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        thumbnailUrl = try c.decodeIfPresent(String.self, forKey: .thumbnailUrl)
        artist = try c.decodeIfPresent(String.self, forKey: .artist)
        author = try c.decodeIfPresent(String.self, forKey: .author)
        description = try c.decodeIfPresent(String.self, forKey: .description)
        genres = try c.decodeIfPresent([String].self, forKey: .genres) ?? []
        status = try c.decodeIfPresent(MangaStatus.self, forKey: .status) ?? .unknown
        updateStrategy = try c.decodeIfPresent(UpdateStrategy.self, forKey: .updateStrategy) ?? .alwaysUpdate
        initialized = try c.decodeIfPresent(Bool.self, forKey: .initialized) ?? false
        memo = try c.decodeIfPresent(JSONValue.self, forKey: .memo) ?? .emptyObject
    }
}

public struct Chapter: Hashable, Sendable, Codable {
    public var url: String
    public var name: String
    /// `-1` when the extension does not know it.
    public var chapterNumber: Double
    public var scanlator: String?
    /// Milliseconds since 1970-01-01 UTC; `0` means unknown.
    public var dateUpload: Int64
    public var memo: JSONValue

    public init(
        url: String, name: String, chapterNumber: Double = -1, scanlator: String? = nil,
        dateUpload: Int64 = 0, memo: JSONValue = .emptyObject
    ) {
        self.url = url
        self.name = name
        self.chapterNumber = chapterNumber
        self.scanlator = scanlator
        self.dateUpload = dateUpload
        self.memo = memo
    }

    private enum CodingKeys: String, CodingKey {
        case url, name, chapterNumber, scanlator, dateUpload, memo
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        url = try c.decode(String.self, forKey: .url)
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        chapterNumber = try c.decodeIfPresent(Double.self, forKey: .chapterNumber) ?? -1
        scanlator = try c.decodeIfPresent(String.self, forKey: .scanlator)
        dateUpload = try c.decodeIfPresent(Int64.self, forKey: .dateUpload) ?? 0
        memo = try c.decodeIfPresent(JSONValue.self, forKey: .memo) ?? .emptyObject
    }
}

public struct Page: Hashable, Sendable, Codable {
    public var index: Int
    public var url: String
    /// Missing when the source needs a second request to find the image; `pageImage` does that.
    public var imageUrl: String?

    public init(index: Int, url: String = "", imageUrl: String? = nil) {
        self.index = index
        self.url = url
        self.imageUrl = imageUrl
    }

    private enum CodingKeys: String, CodingKey {
        case index, url, imageUrl
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        index = try c.decode(Int.self, forKey: .index)
        url = try c.decodeIfPresent(String.self, forKey: .url) ?? ""
        imageUrl = try c.decodeIfPresent(String.self, forKey: .imageUrl)
    }
}

public struct MangaPage: Hashable, Sendable, Codable {
    public let mangas: [Manga]
    public let hasNextPage: Bool

    public init(mangas: [Manga], hasNextPage: Bool) {
        self.mangas = mangas
        self.hasNextPage = hasNextPage
    }
}

public struct MangaUpdate: Hashable, Sendable, Codable {
    public let manga: Manga
    public let chapters: [Chapter]

    public init(manga: Manga, chapters: [Chapter]) {
        self.manga = manga
        self.chapters = chapters
    }
}

/// A file the host wrote: the answer to `source.pageImage` and `source.fetchUrl`.
public struct FetchedFile: Hashable, Sendable, Codable {
    public let path: String
    public let bytes: Int
    public let contentType: String?
    /// For `pageImage`, the address the image was fetched from (resolved if the page had none).
    public let imageUrl: String?

    public var url: URL { URL(fileURLWithPath: path) }

    public init(path: String, bytes: Int, contentType: String?, imageUrl: String?) {
        self.path = path
        self.bytes = bytes
        self.contentType = contentType
        self.imageUrl = imageUrl
    }
}

// MARK: - Filters

public enum TriState: Int, Hashable, Sendable, Codable {
    case ignore = 0, include = 1, exclude = 2
}

public struct SortSelection: Hashable, Sendable, Codable {
    public var index: Int
    public var ascending: Bool

    public init(index: Int, ascending: Bool) {
        self.index = index
        self.ascending = ascending
    }
}

/// A filter an extension offers. To search with filters, send the whole tree back with the
/// states you want; the host copies them onto a fresh set by position.
public indirect enum Filter: Hashable, Sendable, Codable {
    case header(name: String)
    case separator(name: String)
    case select(name: String, values: [String], state: Int)
    case text(name: String, state: String)
    case checkbox(name: String, state: Bool)
    case tristate(name: String, state: TriState)
    case group(name: String, children: [Filter])
    case sort(name: String, values: [String], state: SortSelection?)
    /// An extension-defined filter the host cannot describe; it is ignored when searching.
    case unknown(name: String)

    public var name: String {
        switch self {
        case .header(let name), .separator(let name), .select(let name, _, _), .text(let name, _),
             .checkbox(let name, _), .tristate(let name, _), .group(let name, _), .sort(let name, _, _),
             .unknown(let name):
            name
        }
    }

    /// Folds text for filter search: case- and diacritic-insensitive, using the current locale,
    /// so searching for `cafe` finds a filter named `Café`.
    public static func foldedFilterSearchText(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Whether this filter, or a group below it, should stay on screen while the filter list
    /// is searched for `query`. An empty query matches everything; a group matches when its own
    /// name or any descendant's name matches. Separators are decoration and never match alone.
    /// This only decides what is displayed: the filter tree itself is never changed by searching.
    public func matchesFilterSearch(_ query: String) -> Bool {
        matchesFilterSearch(foldedQuery: Self.foldedFilterSearchText(query))
    }

    func matchesFilterSearch(foldedQuery: String) -> Bool {
        guard !foldedQuery.isEmpty else { return true }
        switch self {
        case .separator:
            return false
        case .group(let name, let children):
            return Self.foldedFilterSearchText(name).contains(foldedQuery)
                || children.contains { $0.matchesFilterSearch(foldedQuery: foldedQuery) }
        default:
            return Self.foldedFilterSearchText(self.name).contains(foldedQuery)
        }
    }

    private enum CodingKeys: String, CodingKey {
        case type, name, values, state, children
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let type = try c.decode(String.self, forKey: .type)
        let name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        switch type {
        case "header": self = .header(name: name)
        case "separator": self = .separator(name: name)
        case "select":
            self = .select(name: name, values: try c.decodeIfPresent([String].self, forKey: .values) ?? [],
                           state: try c.decodeIfPresent(Int.self, forKey: .state) ?? 0)
        case "text":
            self = .text(name: name, state: try c.decodeIfPresent(String.self, forKey: .state) ?? "")
        case "checkbox":
            self = .checkbox(name: name, state: try c.decodeIfPresent(Bool.self, forKey: .state) ?? false)
        case "tristate":
            self = .tristate(name: name, state: try c.decodeIfPresent(TriState.self, forKey: .state) ?? .ignore)
        case "group":
            self = .group(name: name, children: try c.decodeIfPresent([Filter].self, forKey: .children) ?? [])
        case "sort":
            self = .sort(name: name, values: try c.decodeIfPresent([String].self, forKey: .values) ?? [],
                         state: try c.decodeIfPresent(SortSelection.self, forKey: .state))
        default:
            self = .unknown(name: name)
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .header(let name):
            try c.encode("header", forKey: .type)
            try c.encode(name, forKey: .name)
        case .separator(let name):
            try c.encode("separator", forKey: .type)
            try c.encode(name, forKey: .name)
        case .select(let name, let values, let state):
            try c.encode("select", forKey: .type)
            try c.encode(name, forKey: .name)
            try c.encode(values, forKey: .values)
            try c.encode(state, forKey: .state)
        case .text(let name, let state):
            try c.encode("text", forKey: .type)
            try c.encode(name, forKey: .name)
            try c.encode(state, forKey: .state)
        case .checkbox(let name, let state):
            try c.encode("checkbox", forKey: .type)
            try c.encode(name, forKey: .name)
            try c.encode(state, forKey: .state)
        case .tristate(let name, let state):
            try c.encode("tristate", forKey: .type)
            try c.encode(name, forKey: .name)
            try c.encode(state, forKey: .state)
        case .group(let name, let children):
            try c.encode("group", forKey: .type)
            try c.encode(name, forKey: .name)
            try c.encode(children, forKey: .children)
        case .sort(let name, let values, let state):
            try c.encode("sort", forKey: .type)
            try c.encode(name, forKey: .name)
            try c.encode(values, forKey: .values)
            // An unset sort is an explicit null, not a missing key.
            if let state { try c.encode(state, forKey: .state) } else { try c.encodeNil(forKey: .state) }
        case .unknown(let name):
            try c.encode("unknown", forKey: .type)
            try c.encode(name, forKey: .name)
        }
    }
}

// MARK: - Source preferences

/// A value sent to `source.setPreference`: boolean for switches/checkboxes, string for text/list,
/// or a string array for multi-select lists.
public enum PreferenceValue: Hashable, Sendable, Codable {
    case bool(Bool)
    case string(String)
    case stringSet([String])

    public init(from decoder: any Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let value = try? c.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? c.decode(String.self) {
            self = .string(value)
        } else {
            self = .stringSet(try c.decode([String].self))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .bool(let value): try c.encode(value)
        case .string(let value): try c.encode(value)
        case .stringSet(let values): try c.encode(values)
        }
    }
}

/// One setting of a configurable source (docs/bridge-contract.md section 4).
public struct SourcePreference: Hashable, Sendable, Codable {
    public enum Kind: Hashable, Sendable {
        case `switch`(value: Bool)
        case checkbox(value: Bool)
        case text(value: String?, dialogTitle: String?, dialogMessage: String?)
        case list(entries: [String], entryValues: [String], value: String?, dialogTitle: String?, dialogMessage: String?)
        case multiSelect(entries: [String], entryValues: [String], value: [String], dialogTitle: String?, dialogMessage: String?)
        case info
        case unknown(type: String)
    }

    public let key: String?
    public let title: String?
    public let summary: String?
    public let enabled: Bool
    public let visible: Bool
    public let kind: Kind

    public init(
        key: String? = nil, title: String? = nil, summary: String? = nil,
        enabled: Bool = true, visible: Bool = true, kind: Kind
    ) {
        self.key = key
        self.title = title
        self.summary = summary
        self.enabled = enabled
        self.visible = visible
        self.kind = kind
    }

    private enum CodingKeys: String, CodingKey {
        case type, key, title, summary, enabled, visible
        case dialogTitle, dialogMessage, entries, entryValues, value
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let type = try c.decode(String.self, forKey: .type)
        key = try c.decodeIfPresent(String.self, forKey: .key)
        title = try c.decodeIfPresent(String.self, forKey: .title)
        summary = try c.decodeIfPresent(String.self, forKey: .summary)
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        visible = try c.decodeIfPresent(Bool.self, forKey: .visible) ?? true
        switch type {
        case "switch":
            kind = .switch(value: try c.decodeIfPresent(Bool.self, forKey: .value) ?? false)
        case "checkbox":
            kind = .checkbox(value: try c.decodeIfPresent(Bool.self, forKey: .value) ?? false)
        case "text":
            kind = .text(
                value: try c.decodeIfPresent(String.self, forKey: .value),
                dialogTitle: try c.decodeIfPresent(String.self, forKey: .dialogTitle),
                dialogMessage: try c.decodeIfPresent(String.self, forKey: .dialogMessage)
            )
        case "list":
            kind = .list(
                entries: try c.decodeIfPresent([String].self, forKey: .entries) ?? [],
                entryValues: try c.decodeIfPresent([String].self, forKey: .entryValues) ?? [],
                value: try c.decodeIfPresent(String.self, forKey: .value),
                dialogTitle: try c.decodeIfPresent(String.self, forKey: .dialogTitle),
                dialogMessage: try c.decodeIfPresent(String.self, forKey: .dialogMessage)
            )
        case "multiSelect":
            kind = .multiSelect(
                entries: try c.decodeIfPresent([String].self, forKey: .entries) ?? [],
                entryValues: try c.decodeIfPresent([String].self, forKey: .entryValues) ?? [],
                value: try c.decodeIfPresent([String].self, forKey: .value) ?? [],
                dialogTitle: try c.decodeIfPresent(String.self, forKey: .dialogTitle),
                dialogMessage: try c.decodeIfPresent(String.self, forKey: .dialogMessage)
            )
        case "info":
            kind = .info
        default:
            kind = .unknown(type: type)
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encodeIfPresent(key, forKey: .key)
        try c.encodeIfPresent(title, forKey: .title)
        try c.encodeIfPresent(summary, forKey: .summary)
        try c.encode(enabled, forKey: .enabled)
        try c.encode(visible, forKey: .visible)
        switch kind {
        case .switch(let value):
            try c.encode("switch", forKey: .type)
            try c.encode(value, forKey: .value)
        case .checkbox(let value):
            try c.encode("checkbox", forKey: .type)
            try c.encode(value, forKey: .value)
        case .text(let value, let dialogTitle, let dialogMessage):
            try c.encode("text", forKey: .type)
            try c.encodeIfPresent(dialogTitle, forKey: .dialogTitle)
            try c.encodeIfPresent(dialogMessage, forKey: .dialogMessage)
            try c.encodeIfPresent(value, forKey: .value)
        case .list(let entries, let entryValues, let value, let dialogTitle, let dialogMessage):
            try c.encode("list", forKey: .type)
            try c.encodeIfPresent(dialogTitle, forKey: .dialogTitle)
            try c.encodeIfPresent(dialogMessage, forKey: .dialogMessage)
            try c.encode(entries, forKey: .entries)
            try c.encode(entryValues, forKey: .entryValues)
            try c.encodeIfPresent(value, forKey: .value)
        case .multiSelect(let entries, let entryValues, let value, let dialogTitle, let dialogMessage):
            try c.encode("multiSelect", forKey: .type)
            try c.encodeIfPresent(dialogTitle, forKey: .dialogTitle)
            try c.encodeIfPresent(dialogMessage, forKey: .dialogMessage)
            try c.encode(entries, forKey: .entries)
            try c.encode(entryValues, forKey: .entryValues)
            try c.encode(value, forKey: .value)
        case .info:
            try c.encode("info", forKey: .type)
        case .unknown(let type):
            try c.encode(type, forKey: .type)
        }
    }
}

/// The answer to `source.setPreference`: whether the extension's change listener accepted the
/// new value, and the screen's resulting preferences.
public struct PreferenceUpdate: Hashable, Sendable, Codable {
    public let accepted: Bool
    public let preferences: [SourcePreference]

    public init(accepted: Bool, preferences: [SourcePreference]) {
        self.accepted = accepted
        self.preferences = preferences
    }
}
