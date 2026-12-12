// SPDX-License-Identifier: MPL-2.0

import Foundation

/// A repository's index: its name, the key its extensions are signed with, and the extensions it offers.
///
/// The format is the one current Mihon repositories publish: an object with `name`, `badgeLabel`, `signingKey`,
/// `contact` and `extensionList.extensions[]`, each extension with its jar, icon and sources.
/// Unknown fields are ignored. It arrives as gzip-packed protobuf (`index.pb`) or as JSON (`index.json`).
public struct RepoIndex: Hashable, Sendable, Codable {
    public var name: String
    public var badgeLabel: String?
    /// SHA-256 of the certificate the repository's extensions are signed with, as 64 lowercase hex digits.
    public var signingKey: String
    public var website: URL?
    public var extensions: [CatalogExtension]
    /// Entries that offer neither a jar nor an APK.
    public var skippedWithoutArtifact: Int

    public init(name: String, badgeLabel: String?, signingKey: String, website: URL?,
                extensions: [CatalogExtension], skippedWithoutArtifact: Int) {
        self.name = name
        self.badgeLabel = badgeLabel
        self.signingKey = signingKey
        self.website = website
        self.extensions = extensions
        self.skippedWithoutArtifact = skippedWithoutArtifact
    }
}

/// What the repository says about an extension's content.
public enum ContentWarning: String, Hashable, Sendable, Codable {
    case safe, mixed, nsfw
    /// A value this app does not know; treated like `nsfw` when filtering.
    case unknown

    init(index value: String) {
        switch value.uppercased() {
        case "CONTENT_WARNING_SAFE", "SAFE": self = .safe
        case "CONTENT_WARNING_MIXED", "MIXED": self = .mixed
        case "CONTENT_WARNING_NSFW", "NSFW": self = .nsfw
        default: self = .unknown
        }
    }

    /// Shown only when the user has turned on extensions with adult content.
    public var isAdult: Bool { self != .safe }
}

/// One extension as a repository's index lists it.
public struct CatalogExtension: Hashable, Sendable, Identifiable, Codable {
    public var id: String { packageName }
    public var name: String
    public var packageName: String
    public var versionCode: Int
    public var versionName: String
    public var extensionLib: String?
    public var contentWarning: ContentWarning
    public var jarURL: URL?
    public var apkURL: URL?
    public var iconURL: URL?
    public var sources: [CatalogSource]
    /// The language code from the package name (`…extension.<lang>.<name>`); `all` for
    /// extensions with sources in several languages.
    public var language: String

    public init(name: String, packageName: String, versionCode: Int, versionName: String,
                extensionLib: String?, contentWarning: ContentWarning, jarURL: URL?, apkURL: URL? = nil, iconURL: URL?,
                sources: [CatalogSource], language: String) {
        self.name = name
        self.packageName = packageName
        self.versionCode = versionCode
        self.versionName = versionName
        self.extensionLib = extensionLib
        self.contentWarning = contentWarning
        self.jarURL = jarURL
        self.apkURL = apkURL
        self.iconURL = iconURL
        self.sources = sources
        self.language = language
    }

    /// The language part of a package name such as `eu.kanade.tachiyomi.extension.en.example`.
    static func language(packageName: String, sources: [CatalogSource]) -> String {
        let parts = packageName.split(separator: ".")
        if parts.count >= 3, parts[parts.count - 3] == "extension" {
            return String(parts[parts.count - 2])
        }
        let languages = Set(sources.map(\.language))
        return languages.count == 1 ? languages.first! : Languages.multiple
    }
}

/// One source inside an extension, as the index lists it.
public struct CatalogSource: Hashable, Sendable, Codable {
    public var id: String
    public var name: String
    public var language: String
    public var homeURL: URL?

    public init(id: String, name: String, language: String, homeURL: URL?) {
        self.id = id
        self.name = name
        self.language = language
        self.homeURL = homeURL
    }
}

/// Why a downloaded file is not a usable repository index.
public enum RepoIndexError: Error, Hashable, Sendable {
    /// Not JSON or a protobuf index (often a web page).
    case notJSON
    /// Readable, but not shaped like an extension index.
    case notAnIndex
    /// A legacy index needs a SHA-256 signing fingerprint from the publisher.
    case legacyNeedsSigningKey
    /// No signing key, so downloads could not be checked.
    case unsigned
    /// An index with no usable extension downloads.
    case noExtensions
    /// The repository's `repo.json` names a different signing key from its index.
    case keyMismatch
}

/// What a file fetched from a repository address turned out to be.
public enum RepoDocument: Hashable, Sendable {
    /// An extension index (`index.pb`, or the same data as JSON in `index.json`).
    case index(RepoIndex)
    /// A `repo.json`: where the index is, and the key the repository says it signs with.
    case pointer(index: URL, signingKey: String?)
    /// Repository metadata beside a legacy index, with no modern index pointer.
    case legacyMetadata(signingKey: String?, name: String?, website: URL?)
    /// The older Mihon `index.min.json` (Android APKs only).
    case legacy

    /// Sorts out what `data` is. `address` is where it came from, for relative links.
    public static func read(_ data: Data, from address: URL) throws(RepoIndexError) -> RepoDocument {
        if Gzip.isGzip(data) {
            let bytes: [UInt8]
            do {
                bytes = try Gzip.decompress(data, limit: RepoIndex.maximumUnpackedSize)
            } catch {
                throw .notAnIndex
            }
            return .index(try RepoIndex.decodeProtobuf(bytes[...], from: address))
        }
        let top: Any
        do {
            top = try JSONSerialization.jsonObject(with: data)
        } catch {
            // An index may also be served unpacked.
            if let index = try? RepoIndex.decodeProtobuf([UInt8](data)[...], from: address) { return .index(index) }
            throw .notJSON
        }
        if let array = top as? [Any] {
            // Mihon's index.min.json: [{ "name", "pkg", "apk", "lang", "code", ... }]
            guard array.contains(where: { ($0 as? [String: Any])?["apk"] != nil }) else { throw .notAnIndex }
            return .legacy
        }
        guard let object = top as? [String: Any] else { throw .notAnIndex }
        if let link = object["index_v2"] as? String {
            guard let target = URL(string: link, relativeTo: address)?.absoluteURL else { throw .notAnIndex }
            let meta = object["meta"] as? [String: Any]
            let key = (meta?["signingKeyFingerprint"] as? String).flatMap(RepoIndex.normalisedKey)
            return .pointer(index: target, signingKey: key)
        }
        if object["extensionList"] == nil, let meta = object["meta"] as? [String: Any] {
            return .legacyMetadata(
                signingKey: (meta["signingKeyFingerprint"] as? String).flatMap(RepoIndex.normalisedKey),
                name: meta["name"] as? String,
                website: (meta["website"] as? String).flatMap(URL.init(string:)))
        }
        guard object["extensionList"] != nil else { throw .notAnIndex }
        let raw: RawIndex
        do {
            raw = try JSONDecoder().decode(RawIndex.self, from: data)
        } catch {
            throw .notAnIndex
        }
        return .index(try RepoIndex(raw, from: address))
    }
}

extension RepoIndex {
    /// A real index of about 1,400 extensions unpacks to about 0.7 MB.
    static let maximumUnpackedSize = 64 * 1024 * 1024

    /// Decodes an index file (protobuf or JSON). A `repo.json` is not an index: use `RepoClient.resolve`.
    public static func decode(_ data: Data) throws(RepoIndexError) -> RepoIndex {
        switch try RepoDocument.read(data, from: URL(filePath: "/")) {
        case .index(let index): return index
        case .legacy: throw .legacyNeedsSigningKey
        case .pointer, .legacyMetadata: throw .notAnIndex
        }
    }

    init(_ raw: RawIndex, from address: URL) throws(RepoIndexError) {
        guard let key = raw.signingKey.flatMap(Self.normalisedKey) else { throw .unsigned }

        var extensions: [CatalogExtension] = []
        var withoutArtifact = 0
        for entry in raw.extensionList.extensions {
            let jar = entry.resources?.jarUrl.flatMap { Self.resourceURL($0, from: address) }
            let apk = entry.resources?.apkUrl.flatMap { Self.resourceURL($0, from: address) }
            guard jar != nil || apk != nil else {
                withoutArtifact += 1
                continue
            }
            let sources = (entry.sources ?? []).map {
                CatalogSource(id: $0.id, name: $0.name, language: $0.language ?? "",
                              homeURL: $0.homeUrl.flatMap(URL.init(string:)))
            }
            extensions.append(CatalogExtension(
                name: entry.name,
                packageName: entry.packageName,
                versionCode: entry.versionCode.value,
                versionName: entry.versionName ?? "",
                extensionLib: entry.extensionLib,
                contentWarning: ContentWarning(index: entry.contentWarning ?? ""),
                jarURL: jar, apkURL: apk,
                iconURL: entry.resources?.iconUrl.flatMap { Self.resourceURL($0, from: address) },
                sources: sources,
                language: CatalogExtension.language(packageName: entry.packageName, sources: sources)))
        }
        guard !extensions.isEmpty else { throw .noExtensions }
        self.init(name: raw.name ?? "", badgeLabel: raw.badgeLabel, signingKey: key,
                  website: raw.contact?.website.flatMap(URL.init(string:)),
                  extensions: extensions, skippedWithoutArtifact: withoutArtifact)
    }

    /// The protobuf form (`index.pb`). Field numbers, as found in real indexes:
    /// index 1 name, 2 badgeLabel, 3 signingKey, 4 contact {1 website}, 101 extension list {1 extension};
    /// extension 1 name, 2 packageName, 3 resources {1 apk, 2 icon, 501 jar}, 4 extensionLib,
    /// 5 versionCode, 6 versionName, 7 contentWarning (1 safe, 2 mixed, 3 NSFW), 8 source;
    /// source 1 id, 2 name, 3 language, 4 home URL.
    static func decodeProtobuf(_ bytes: ArraySlice<UInt8>, from address: URL) throws(RepoIndexError) -> RepoIndex {
        var raw = RawIndex(extensionList: .init(extensions: []))
        var sawList = false
        do {
            var reader = ProtoReader(bytes)
            while let (field, value) = try reader.next() {
                switch field {
                case 1: raw.name = value.string
                case 2: raw.badgeLabel = value.string
                case 3: raw.signingKey = value.string
                case 4:
                    guard var contact = value.message else { break }
                    while let (field, value) = try contact.next() {
                        if field == 1 { raw.contact = .init(website: value.string) }
                    }
                case 101:
                    sawList = true
                    guard var list = value.message else { break }
                    while let (field, value) = try list.next() {
                        if field == 1, let message = value.message {
                            raw.extensionList.extensions.append(try entry(message))
                        }
                    }
                default: break
                }
            }
        } catch {
            throw .notAnIndex
        }
        guard sawList else { throw .notAnIndex }
        return try RepoIndex(raw, from: address)
    }

    private static func entry(_ message: ProtoReader) throws(ProtoReader.Malformed) -> RawIndex.Entry {
        var reader = message
        var entry = RawIndex.Entry(name: "", packageName: "", versionCode: .init(value: 0))
        while let (field, value) = try reader.next() {
            switch field {
            case 1: entry.name = value.string ?? ""
            case 2: entry.packageName = value.string ?? ""
            case 3:
                guard var resources = value.message else { break }
                var result = RawIndex.Resources()
                while let (field, value) = try resources.next() {
                    if field == 1 { result.apkUrl = value.string }
                    if field == 2 { result.iconUrl = value.string }
                    if field == 501 { result.jarUrl = value.string }
                }
                entry.resources = result
            case 4: entry.extensionLib = value.string
            case 5: entry.versionCode = .init(value: Int(truncatingIfNeeded: value.number ?? 0))
            case 6: entry.versionName = value.string
            case 7:
                entry.contentWarning = switch value.number {
                case 1: "CONTENT_WARNING_SAFE"
                case 2: "CONTENT_WARNING_MIXED"
                case 3: "CONTENT_WARNING_NSFW"
                default: "CONTENT_WARNING_UNKNOWN"
                }
            case 8:
                guard var source = value.message else { break }
                var result = RawIndex.Source(id: "", name: "")
                while let (field, value) = try source.next() {
                    switch field {
                    case 1: result.id = value.number.map(String.init) ?? value.string ?? ""
                    case 2: result.name = value.string ?? ""
                    case 3: result.language = value.string
                    case 4: result.homeUrl = value.string
                    default: break
                    }
                }
                entry.sources = (entry.sources ?? []) + [result]
            default: break
            }
        }
        return entry
    }

    private static func resourceURL(_ value: String, from address: URL) -> URL? {
        guard !value.isEmpty else { return nil }
        return URL(string: value, relativeTo: address.isFileURL ? nil : address)?.absoluteURL
    }

    static func decodeLegacy(_ data: Data, from address: URL, signingKey: String?,
                             name: String?, website: URL?) throws(RepoIndexError) -> RepoIndex {
        guard let signingKey else { throw .legacyNeedsSigningKey }
        guard let entries = try? JSONDecoder().decode([LegacyEntry].self, from: data) else { throw .notAnIndex }
        let folder = address.deletingLastPathComponent()
        let extensions = entries.compactMap { entry -> CatalogExtension? in
            guard entry.apk.hasSuffix(".apk"), !entry.apk.contains("/"), !entry.apk.contains("\\") else { return nil }
            let sources = (entry.sources ?? []).map {
                CatalogSource(id: $0.id, name: $0.name, language: $0.lang ?? "",
                              homeURL: $0.baseUrl.flatMap(URL.init(string:)))
            }
            return CatalogExtension(name: entry.name, packageName: entry.pkg, versionCode: entry.code.value,
                                    versionName: entry.version, extensionLib: nil,
                                    contentWarning: entry.nsfw == 0 ? .safe : .unknown,
                                    jarURL: nil, apkURL: folder.appending(path: "apk").appending(component: entry.apk),
                                    iconURL: folder.appending(path: "icon").appending(component: String(entry.apk.dropLast(4)) + ".png"),
                                    sources: sources, language: entry.lang)
        }
        guard !extensions.isEmpty else { throw .noExtensions }
        return RepoIndex(name: name ?? "", badgeLabel: nil, signingKey: signingKey, website: website,
                         extensions: extensions, skippedWithoutArtifact: entries.count - extensions.count)
    }

    /// Accepts the key as hex, with or without colons, in either case; nil unless it is 32 bytes.
    static func normalisedKey(_ text: String) -> String? {
        let hex = text.lowercased().filter { $0 != ":" && !$0.isWhitespace }
        guard hex.utf8.count == 64, hex.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
        return hex
    }
}

// The index as written (JSON field names); the protobuf reader fills the same structure.
struct RawIndex: Decodable {
    var name: String?
    var badgeLabel: String?
    var signingKey: String?
    var contact: Contact?
    var extensionList: ExtensionList

    struct Contact: Decodable { var website: String? }
    struct ExtensionList: Decodable { var extensions: [Entry] }
    struct Entry: Decodable {
        var name: String
        var packageName: String
        var versionCode: FlexibleInt
        var versionName: String?
        var extensionLib: String?
        var contentWarning: String?
        var resources: Resources?
        var sources: [Source]?
    }
    struct Resources: Decodable { var jarUrl: String?; var apkUrl: String?; var iconUrl: String? }
    struct Source: Decodable { var id: String; var name: String; var language: String?; var homeUrl: String? }
}

/// Real JSON indexes write `versionCode` as a string ("106004"); accept a number too.
struct FlexibleInt: Decodable {
    var value: Int

    init(value: Int) {
        self.value = value
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let number = try? container.decode(Int.self) {
            value = number
        } else if let text = try? container.decode(String.self), let number = Int(text) {
            value = number
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "versionCode is not a whole number")
        }
    }
}

private struct LegacyEntry: Decodable {
    var name: String
    var pkg: String
    var apk: String
    var lang: String
    var code: FlexibleInt
    var version: String
    var nsfw: Int?
    var sources: [Source]?

    struct Source: Decodable {
        var id: String
        var name: String
        var lang: String?
        var baseUrl: String?
    }
}
