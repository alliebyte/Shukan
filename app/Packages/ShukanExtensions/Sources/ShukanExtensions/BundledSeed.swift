// SPDX-License-Identifier: MPL-2.0

import Foundation
import ShukanBridge

/// What the app ships with: one repository whose index and jars are inside the app, so a fresh
/// install has working extensions without contacting the repository, plus default settings for
/// the sources of the extensions it preinstalls.
///
/// Described by `BundledSeed.json` (the seed) next to a folder holding the repository's index
/// and jars (`BundledExtensions/`, copied in at build time from pinned, checksummed files).
public struct BundledCatalog: Sendable {
    /// The repository's address, saved as the repository so updates come from it later.
    public let repoURL: URL
    public let index: RepoIndex
    public let extensions: [Extension]

    public struct Extension: Sendable, Hashable {
        public let item: CatalogExtension
        public let jar: URL
        /// SHA-256 the jar must have.
        public let sha256: String
        public let settings: [SourceSettings]
    }

    /// Default values for one source's settings, applied once, only if all of `onlyIfEmpty` are
    /// still empty, so settings the user already has are never replaced.
    public struct SourceSettings: Sendable, Hashable, Codable {
        public let sourceId: String
        public let onlyIfEmpty: [String]
        public let values: [Value]

        public struct Value: Sendable, Hashable, Codable {
            public let key: String
            public let value: String
        }
    }

    struct SeedFile: Decodable {
        var format: Int
        var repository: URL
        var index: String
        var extensions: [Entry]

        struct Entry: Decodable {
            var packageName: String
            var jar: String
            var sha256: String
            var settings: [SourceSettings]?
        }
    }

    public enum LoadError: Error, Hashable, Sendable {
        case unsupportedFormat
        case notInIndex(String)
        case outsideFolder(String)
    }

    static let seedFormat = 1

    /// Reads the seed and the index it names. Returns nil if the seed or the bundled files are
    /// not there (a Debug build made without them preinstalls nothing).
    public static func load(seed: URL, folder: URL) throws -> BundledCatalog? {
        guard let seedData = try? Data(contentsOf: seed) else { return nil }
        let file = try JSONDecoder().decode(SeedFile.self, from: seedData)
        guard file.format == seedFormat else { throw LoadError.unsupportedFormat }
        guard let indexData = try? Data(contentsOf: folder.appending(path: file.index)) else { return nil }
        let index = try RepoIndex.decode(indexData)
        var extensions: [Extension] = []
        for entry in file.extensions {
            guard let item = index.extensions.first(where: { $0.packageName == entry.packageName }) else {
                throw LoadError.notInIndex(entry.packageName)
            }
            let jar = folder.appending(path: entry.jar).standardizedFileURL
            guard jar.path.hasPrefix(folder.standardizedFileURL.path + "/") else { throw LoadError.outsideFolder(entry.jar) }
            guard FileManager.default.fileExists(atPath: jar.path) else { return nil }
            extensions.append(Extension(item: item, jar: jar, sha256: entry.sha256, settings: entry.settings ?? []))
        }
        return BundledCatalog(repoURL: file.repository, index: index, extensions: extensions)
    }

    public init(repoURL: URL, index: RepoIndex, extensions: [Extension]) {
        self.repoURL = repoURL
        self.index = index
        self.extensions = extensions
    }
}

extension BundledCatalog {
    /// Whether `repo` is the bundled repository: the one the seeder saved, or one the user added
    /// under the same address, or under an address that resolved to the same index.
    public func isBundledRepository(_ repo: Repo) -> Bool {
        repo.url == repoURL || repo.indexURL == repoURL
    }

    /// Whether an extension with this package is one of the preinstalled bundled extensions,
    /// whichever repository it was installed from.
    public func isBundledExtension(packageName: String) -> Bool {
        extensions.contains { $0.item.packageName == packageName }
    }
}

/// Whether the user has added anything themselves, as opposed to only what ships with the app.
/// The add-a-repository and add-a-source guides stay visible while this is false for their kind,
/// even though the bundled repository and extensions are already there. With no bundled catalog
/// (a build made without the bundled files) everything saved counts as the user's.
public enum UserAdded {
    public static func hasRepository(_ repos: [Repo], bundled: BundledCatalog?) -> Bool {
        guard let bundled else { return !repos.isEmpty }
        return repos.contains { !bundled.isBundledRepository($0) }
    }

    public static func hasInstalledExtension(_ installed: [InstalledExtension], bundled: BundledCatalog?) -> Bool {
        guard let bundled else { return !installed.isEmpty }
        return installed.contains { !bundled.isBundledExtension(packageName: $0.packageName) }
    }
}

/// The host calls applying default source settings needs. `ExtensionService` is one.
public protocol SourceSettingsHost: Sendable {
    func load(jar: URL, sha256: String?) async throws -> LoadedExtension
    func preferences(_ source: SourceID) async throws -> [SourcePreference]
    func setPreference(_ source: SourceID, key: String, value: PreferenceValue) async throws -> PreferenceUpdate
}

extension ExtensionService: SourceSettingsHost {}

/// Why default settings were not applied.
public enum BundledSettingsError: Error, Hashable, Sendable {
    /// The extension refused a value (its change listener returned false).
    case refused(key: String)
}

/// Adds the bundled repository, installs its extensions from the app's own copies and applies
/// their default settings, each step once per device.
///
/// Every step is recorded when it completes, in `bundled-seed.json` beside the store, and never
/// runs again: a repository or extension the user removes stays removed, and a relaunch or an
/// upgrade adds nothing twice. A step that fails is tried again at the next launch.
///
/// Existing setups are kept: an already added repository is not added again, an extension that is
/// already installed (from any repository) is left as it is and its settings are not touched, and
/// default settings are written only to an extension this seeding installed, only while the user
/// has not filled in any of the listed settings.
public actor BundledSeeder {
    private let store: ExtensionStore
    private let installer: ExtensionInstaller
    private let now: @Sendable () -> Date

    public init(store: ExtensionStore, installer: ExtensionInstaller, now: @escaping @Sendable () -> Date = { .now }) {
        self.store = store
        self.installer = installer
        self.now = now
    }

    private var markerFile: URL { store.folder.appending(path: "bundled-seed.json") }

    private struct Markers: Codable {
        var format = 1
        var done: [String] = []
    }

    /// The steps already completed on this device.
    public func completedSteps() -> Set<String> {
        guard let data = try? Data(contentsOf: markerFile),
              let markers = try? JSONDecoder().decode(Markers.self, from: data) else { return [] }
        return Set(markers.done)
    }

    private func markDone(_ step: String) throws {
        var done = completedSteps()
        guard done.insert(step).inserted else { return }
        try FileManager.default.createDirectory(at: store.folder, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(Markers(done: done.sorted())).write(to: markerFile, options: .atomic)
    }

    static func repoStep(_ url: URL) -> String { "repository \(url.absoluteString)" }
    static func extensionStep(_ package: String) -> String { "extension \(package)" }
    static func settingsStep(_ package: String) -> String { "settings \(package)" }

    /// Runs the steps not yet done. `host` applies the default settings; it is only asked for
    /// when there are settings to apply.
    public func run(_ catalog: BundledCatalog,
                    host: @Sendable () async throws -> any SourceSettingsHost) async -> [String: Error] {
        var failures: [String: Error] = [:]
        let done = completedSteps()

        let repoStep = Self.repoStep(catalog.repoURL)
        if !done.contains(repoStep) {
            do {
                try await addRepository(catalog)
                try markDone(repoStep)
            } catch {
                failures[repoStep] = error
                return failures   // install nothing until the repository is saved
            }
        }

        for bundled in catalog.extensions {
            let package = bundled.item.packageName
            let extensionStep = Self.extensionStep(package)
            let settingsStep = Self.settingsStep(package)
            if !completedSteps().contains(extensionStep) {
                do {
                    let installedNow = try await installIfAbsent(bundled, catalog: catalog)
                    if !installedNow {
                        // Already there before: leave it and its settings alone for good.
                        try markDone(settingsStep)
                    }
                    try markDone(extensionStep)
                } catch {
                    failures[extensionStep] = error
                    continue
                }
            }
            guard !completedSteps().contains(settingsStep) else { continue }
            do {
                // Only an extension this seeding installed, still from the bundled repository.
                let repo = try await bundledRepo(catalog)
                guard let record = try await store.installed().first(where: { $0.packageName == package }),
                      let repo, record.repo == repo.url, !bundled.settings.isEmpty else {
                    try markDone(settingsStep)
                    continue
                }
                try await apply(bundled.settings, jar: store.jar(of: record), host: host())
                try markDone(settingsStep)
            } catch {
                failures[settingsStep] = error
            }
        }
        return failures
    }

    /// The saved repository for the bundled one: added by the seeder, or by the user under the
    /// same address or one that resolved to the same index.
    private func bundledRepo(_ catalog: BundledCatalog) async throws -> Repo? {
        try await store.repos().first { catalog.isBundledRepository($0) }
    }

    private func addRepository(_ catalog: BundledCatalog) async throws {
        let repos = try await store.repos()
        let url = catalog.repoURL
        if try await bundledRepo(catalog) == nil {
            let repo = Repo(url: url, indexURL: url, index: catalog.index, addedAt: now())
            try await store.saveRepos(repos + [repo])
        }
        let saved = try await bundledRepo(catalog)?.url ?? url
        if await store.cachedIndex(for: saved) == nil {
            try? await store.cacheIndex(catalog.index, for: saved)
        }
    }

    /// Returns whether it installed the extension now (false if it was already installed).
    private func installIfAbsent(_ bundled: BundledCatalog.Extension, catalog: BundledCatalog) async throws -> Bool {
        let package = bundled.item.packageName
        if try await store.installed().contains(where: { $0.packageName == package }) { return false }
        guard let repo = try await bundledRepo(catalog) else {
            // The user removed the bundled repository before its extension could be installed.
            return false
        }
        do throws(InstallError) {
            _ = try await installer.installBundled(bundled.item, from: repo, jar: bundled.jar, sha256: bundled.sha256)
        } catch .alreadyInstalled {
            return false
        }
        return true
    }

    private func apply(_ settings: [BundledCatalog.SourceSettings], jar: URL, host: any SourceSettingsHost) async throws {
        _ = try await host.load(jar: jar, sha256: nil)
        for source in settings {
            let id = SourceID(rawValue: source.sourceId)
            let current = try await host.preferences(id)
            // Empty, or already the default (an earlier attempt stopped part-way): not the user's.
            let untouched = source.onlyIfEmpty.allSatisfy { key in
                guard let preference = current.first(where: { $0.key == key }) else { return true }
                let defaultValue = source.values.first { $0.key == key }?.value
                switch preference.kind {
                case .text(let value, _, _), .list(_, _, let value, _, _):
                    return value?.isEmpty ?? true || value == defaultValue
                case .multiSelect(_, _, let value, _, _): return value.isEmpty
                default: return true
                }
            }
            guard untouched else { continue }
            for value in source.values {
                let update = try await host.setPreference(id, key: value.key, value: .string(value.value))
                guard update.accepted else { throw BundledSettingsError.refused(key: value.key) }
            }
        }
    }
}
