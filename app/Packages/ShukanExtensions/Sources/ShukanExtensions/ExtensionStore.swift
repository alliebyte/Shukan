// SPDX-License-Identifier: MPL-2.0

import CryptoKit
import Foundation

/// A repository the user added.
public struct Repo: Hashable, Sendable, Codable, Identifiable {
    public var id: URL { url }
    /// The address as the user gave it (the index, `repo.json` or the folder). Identifies the repo
    /// and is resolved again on every refresh, so a repository can move its index.
    public var url: URL
    /// Where the index was found when the repo was added.
    public var indexURL: URL?
    public var name: String
    public var badgeLabel: String?
    /// The signing key the user trusted when adding the repo. Downloads signed with another key
    /// and indexes that later name another key are refused.
    public var signingKey: String
    public var website: URL?
    public var addedAt: Date

    public init(url: URL, indexURL: URL?, name: String, badgeLabel: String?, signingKey: String, website: URL?,
                addedAt: Date) {
        self.url = url
        self.indexURL = indexURL
        self.name = name
        self.badgeLabel = badgeLabel
        self.signingKey = signingKey
        self.website = website
        self.addedAt = addedAt
    }

    public init(url: URL, indexURL: URL?, index: RepoIndex, addedAt: Date = .now) {
        self.init(url: url, indexURL: indexURL, name: index.name, badgeLabel: index.badgeLabel, signingKey: index.signingKey,
                  website: index.website, addedAt: addedAt)
    }
}

/// Saves the user's repositories on the device, and keeps the last good copy of each index so the
/// catalogue can be shown before (or without) a network fetch.
///
/// Until the real stores arrive (M11) this is JSON: `repos.json` and `installed.json` in `folder`
/// (Application Support), the installed jars in `folder/jars`, index copies in `cacheFolder`
/// (Caches, which the system may clear). M11 copies the two JSON files into SwiftData once and
/// deletes them; only this type knows the file formats.
public actor ExtensionStore {
    public let folder: URL
    public let cacheFolder: URL

    public init(folder: URL, cacheFolder: URL) {
        self.folder = folder
        self.cacheFolder = cacheFolder
    }

    /// The format version of `repos.json`.
    static let reposFormat = 1

    private struct ReposFile: Codable {
        var format: Int
        var repos: [Repo]
    }

    private var reposFile: URL { folder.appending(path: "repos.json") }

    /// The saved repositories, oldest first. Empty if none were saved yet.
    public func repos() throws -> [Repo] {
        guard FileManager.default.fileExists(atPath: reposFile.path) else { return [] }
        let file = try Self.decoder.decode(ReposFile.self, from: Data(contentsOf: reposFile))
        return file.repos
    }

    public func saveRepos(_ repos: [Repo]) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let data = try Self.encoder.encode(ReposFile(format: Self.reposFormat, repos: repos))
        try data.write(to: reposFile, options: .atomic)
    }

    // MARK: Index copies

    private func cachedIndexFile(for repo: URL) -> URL {
        let digest = SHA256.hash(data: Data(repo.absoluteString.utf8))
        let name = digest.prefix(12).map { String(format: "%02x", $0) }.joined()
        return cacheFolder.appending(path: "index-\(name).json")
    }

    /// The last good index of `repo`, or nil if there is none or it no longer decodes.
    public func cachedIndex(for repo: URL) -> RepoIndex? {
        guard let data = try? Data(contentsOf: cachedIndexFile(for: repo)) else { return nil }
        return (try? Self.decoder.decode(RepoIndex.self, from: data)) ?? (try? RepoIndex.decode(data))
    }

    public func cacheIndex(_ index: RepoIndex, for repo: URL) throws {
        try FileManager.default.createDirectory(at: cacheFolder, withIntermediateDirectories: true)
        try Self.encoder.encode(index).write(to: cachedIndexFile(for: repo), options: .atomic)
    }

    public func removeCachedIndex(for repo: URL) {
        try? FileManager.default.removeItem(at: cachedIndexFile(for: repo))
    }

    static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()
}
