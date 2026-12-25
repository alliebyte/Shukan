//
//  ExtensionsModel.swift
//  Shukan
//
//  The user's repositories, their indexes and the installed extensions, shared by every screen that
//  shows extensions. The saved repos, the last good copy of each index and the installed list load
//  at once; each index is then fetched again once per launch, and on pull to refresh. Installing,
//  updating and removing go through ExtensionInstaller, which checks each jar's signature through
//  the host (HostRuntime); without a Java VM (the Simulator) it fails with a message saying so.
//

import Foundation
import OSLog
import SwiftData
import Observation
import ShukanExtensions

/// Why adding a repository failed.
enum AddRepoError: Error, Equatable {
    case address(RepoAddressError)
    case fetch(RepoFetchError)
    case alreadyAdded
}

/// Why a saved repository's list could not be brought up to date.
enum RepoProblem: Equatable {
    case fetch(RepoFetchError)
    /// The index now names a different signing key from the one the user trusted.
    case keyChanged
}

/// Why installing, updating or removing an extension failed.
enum ExtensionActionError: Error, Equatable {
    case install(InstallError)
    /// The repository's index now names another key than the one the user trusted.
    case repoKeyChanged
    /// The repository it would come from is no longer added.
    case repoMissing
    /// Its repository no longer lists a version to install.
    case notListed
}

/// A failed install, update or removal, for the alert.
struct ExtensionActionFailure: Identifiable, Equatable {
    enum Action { case install, update, remove }
    let id = UUID()
    let action: Action
    let name: String
    let error: ExtensionActionError
}

/// A fetched repository the user has not confirmed yet.
struct RepoCandidate: Equatable {
    /// The address as typed.
    let url: URL
    let resolved: ResolvedRepo
    var index: RepoIndex { resolved.index }
}

@MainActor @Observable
final class ExtensionsModel {
    private(set) var repos: [Repo] = []
    private(set) var indexes: [URL: RepoIndex] = [:]
    private(set) var problems: [URL: RepoProblem] = [:]
    private(set) var isRefreshing = false
    /// Set if the saved repository list could not be read.
    private(set) var loadFailure: String?
    /// Installed extensions, in the order they were installed.
    private(set) var installed: [InstalledExtension] = []
    /// Installed extensions whose jar is not on the device.
    private(set) var missingJars: Set<String> = []
    /// Package names being installed, updated or removed.
    private(set) var working: Set<String> = []
    /// The last install, update or removal that failed, until the alert is dismissed.
    var failure: ExtensionActionFailure?
    /// True while the extensions that ship with the app are being set up (first launch).
    private(set) var isPreparingBundled = false

    private let store: ExtensionStore
    private let client: RepoClient
    private let installer: ExtensionInstaller
    /// The first `loadSaved` and `start`; later callers wait for them instead of returning early.
    private var loading: Task<Void, Never>?
    private var starting: Task<Void, Never>?
    /// Sets up the bundled repository and extensions once per device (see `BundledSeeder`).
    private let seeder: BundledSeeder?
    private var seeding: Task<Void, Never>?
    /// What ships with the app, when this build has it: which repository and extensions are the
    /// built-in ones, as opposed to ones the user added themselves.
    private let bundledCatalog: BundledCatalog?

    init(store: ExtensionStore, client: RepoClient, installer: ExtensionInstaller, seedsBundled: Bool = false) {
        self.store = store
        self.client = client
        self.installer = installer
        seeder = seedsBundled ? BundledSeeder(store: store, installer: installer) : nil
        bundledCatalog = seedsBundled ? Self.bundledCatalog() : nil
    }

    /// Whether the user has added a repository themselves (the built-in one doesn't count), so
    /// the add-a-repository guide can hide once they have.
    var hasUserRepository: Bool {
        UserAdded.hasRepository(repos, bundled: bundledCatalog)
    }

    /// Whether the user has installed an extension themselves (a built-in one doesn't count), so
    /// the add-a-source guide can hide once they have.
    var hasUserInstalledExtension: Bool {
        UserAdded.hasInstalledExtension(installed, bundled: bundledCatalog)
    }

    /// Repos in Application Support/Extensions, index copies in Caches/Extensions. Debug builds may
    /// add `http://127.0.0.1` repos, for testing against a local copy of an index.
    static func live(database: ModelContainer? = nil) -> ExtensionsModel {
        let support = URL.applicationSupportDirectory.appending(path: "Extensions")
        let caches = URL.cachesDirectory.appending(path: "Extensions")
        #if DEBUG
        let localHTTP = true
        #else
        let localHTTP = false
        #endif
        let store = ExtensionStore(folder: support, cacheFolder: caches, database: database)
        let installer = ExtensionInstaller(store: store, host: AppExtensionHost(),
                                           downloader: JarDownloader(allowsLocalHTTP: localHTTP))
        return ExtensionsModel(store: store, client: RepoClient(allowsLocalHTTP: localHTTP), installer: installer,
                               seedsBundled: database != nil)
    }

    /// The repository and extensions inside the app (BundledSeed.json and BundledExtensions/), or
    /// nil in a build made without them.
    nonisolated static func bundledCatalog(in bundle: Bundle = .main) -> BundledCatalog? {
        guard let seed = bundle.url(forResource: "BundledSeed", withExtension: "json"),
              let resources = bundle.resourceURL else { return nil }
        do {
            return try BundledCatalog.load(seed: seed, folder: resources.appending(path: "BundledExtensions"))
        } catch {
            Self.log.error("bundled extensions unreadable: \(String(describing: error), privacy: .public)")
            return nil
        }
    }

    nonisolated private static let log = Logger(subsystem: "com.shukanreader.app", category: "extensions")

    /// The installed extension's jar on the device.
    nonisolated func jar(of installed: InstalledExtension) -> URL {
        store.jar(of: installed)
    }

    /// Each installed extension with where it stands against its repository's list.
    var installedItems: [InstalledItem] {
        InstallStatus.items(installed, repos: repos, indexes: indexes) { !missingJars.contains($0.packageName) }
    }

    /// Repos with an index to show, in the order they were added.
    var catalogInputs: [(repo: URL, index: RepoIndex)] {
        repos.compactMap { repo in indexes[repo.url].map { (repo.url, $0) } }
    }

    /// Loads what is saved (repos, index copies, installed extensions) without fetching anything.
    /// Later calls wait for the first one.
    func loadSaved() async {
        if loading == nil {
            loading = Task { await self.readSaved() }
        }
        await loading?.value
    }

    private func readSaved() async {
        guard await reloadRepos() else { return }
        await reloadInstalled()
        await installer.cleanUp()
        startSeeding()
    }

    /// Reads the saved repositories and their index copies. False if they could not be read.
    @discardableResult
    private func reloadRepos() async -> Bool {
        do {
            repos = try await store.repos()
        } catch {
            loadFailure = String(describing: error)
            return false
        }
        for repo in repos where indexes[repo.url] == nil {
            if let cached = await store.cachedIndex(for: repo.url), cached.signingKey == repo.signingKey {
                indexes[repo.url] = cached
            }
        }
        return true
    }

    /// Adds the bundled repository and installs the bundled extensions from the app's own copies,
    /// each once per device, without blocking the screens that wait for the saved data.
    private func startSeeding() {
        guard seeding == nil, let seeder, let catalog = bundledCatalog else { return }
        isPreparingBundled = true
        seeding = Task {
            let failures = await seeder.run(catalog) { try await HostRuntime.shared.start().task.value.service }
            for (step, error) in failures {
                Self.log.error("bundled \(step, privacy: .public) failed: \(String(describing: error), privacy: .public)")
            }
            await self.reloadRepos()
            await self.reloadInstalled()
            self.isPreparingBundled = false
        }
    }

    /// Waits for the bundled setup, so changes to the repository list never overwrite it.
    private func waitForSeeding() async {
        await seeding?.value
    }

    /// Loads what is saved, then fetches every index once. Later calls wait for the first one.
    func start() async {
        if starting == nil {
            starting = Task {
                await self.loadSaved()
                guard self.loadFailure == nil else { return }
                await self.waitForSeeding()   // so the bundled repository is refreshed too
                await self.refresh()
            }
        }
        await starting?.value
    }

    private func reloadInstalled() async {
        do {
            installed = try await store.installed()
        } catch {
            loadFailure = String(describing: error)
            return
        }
        missingJars = Set(installed.filter { !FileManager.default.fileExists(atPath: store.jar(of: $0).path) }.map(\.packageName))
    }

    // MARK: Installing

    /// Installs an extension from the catalogue.
    func install(_ entry: CatalogEntry) async {
        await run(.install, name: entry.item.name, package: entry.item.packageName) {
            try await self.install(entry.item, from: entry.repo)
        }
    }

    /// Updates an installed extension to its repository's version, or puts back its missing jar.
    func update(_ item: InstalledItem) async {
        let record = item.installed
        await run(.update, name: record.name, package: record.packageName) {
            let listed: CatalogExtension?
            switch item.status {
            case .updateAvailable(let newer): listed = newer
            case .missingFile(let available): listed = available
            case .upToDate, .repoRemoved, .notListed: listed = nil
            }
            guard self.repos.contains(where: { $0.url == record.repo }) else { throw ExtensionActionError.repoMissing }
            guard let listed else { throw ExtensionActionError.notListed }
            try await self.install(listed, from: record.repo)
        }
    }

    func remove(_ record: InstalledExtension) async {
        await run(.remove, name: record.name, package: record.packageName) {
            do throws(InstallError) {
                try await self.installer.remove(record.packageName)
            } catch {
                throw ExtensionActionError.install(error)
            }
        }
    }

    #if DEBUG
    /// Lowers the recorded version so the repository's shows as an update, to try updates on a device.
    func markOutdated(_ record: InstalledExtension) async {
        try? await installer.markOutdated(record.packageName)
        await reloadInstalled()
    }
    #endif

    private func install(_ item: CatalogExtension, from repoURL: URL) async throws {
        guard let repo = repos.first(where: { $0.url == repoURL }) else { throw ExtensionActionError.repoMissing }
        guard problems[repoURL] != .keyChanged else { throw ExtensionActionError.repoKeyChanged }
        do throws(InstallError) {
            _ = try await installer.install(item, from: repo)
        } catch {
            throw ExtensionActionError.install(error)
        }
    }

    /// Marks `package` as busy while `body` runs, reloads the installed list after, and turns a
    /// failure into the alert.
    private func run(_ action: ExtensionActionFailure.Action, name: String, package: String,
                     _ body: () async throws -> Void) async {
        guard working.insert(package).inserted else { return }
        defer { working.remove(package) }
        do {
            try await body()
        } catch let error as ExtensionActionError {
            if error != .install(.cancelled) {
                failure = ExtensionActionFailure(action: action, name: name, error: error)
            }
        } catch {
            failure = ExtensionActionFailure(action: action, name: name, error: .install(.checkFailed(String(describing: error))))
        }
        await reloadInstalled()
    }

    /// Fetches every repo's index again, all at once.
    func refresh() async {
        guard !isRefreshing, !repos.isEmpty else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        let client = client
        await withTaskGroup(of: (Repo, Result<ResolvedRepo, RepoFetchError>).self) { group in
            for repo in repos {
                group.addTask {
                    do throws(RepoFetchError) {
                        return (repo, .success(try await client.resolve(repo.url, legacySigningKey: repo.signingKey)))
                    } catch {
                        return (repo, .failure(error))
                    }
                }
            }
            for await (repo, result) in group {
                guard repos.contains(repo) else { continue }   // removed meanwhile
                switch result {
                case .success(let fetched) where fetched.index.signingKey != repo.signingKey:
                    problems[repo.url] = .keyChanged
                case .success(let fetched):
                    indexes[repo.url] = fetched.index
                    problems[repo.url] = nil
                    try? await store.cacheIndex(fetched.index, for: repo.url)
                case .failure(.index(.keyMismatch)):
                    problems[repo.url] = .keyChanged
                case .failure(.network(URLError.Code.cancelled.rawValue)):
                    break   // The screen that asked is gone, which says nothing about the repository.
                case .failure(let error):
                    problems[repo.url] = .fetch(error)
                }
            }
        }
    }

    /// Fetches the index at the typed address so the user can see what they are about to trust.
    func preview(_ text: String, legacySigningKey: String? = nil) async throws(AddRepoError) -> RepoCandidate {
        let url: URL
        do {
            url = try client.address(from: text)
        } catch {
            throw .address(error)
        }
        guard !repos.contains(where: { $0.url == url }) else { throw .alreadyAdded }
        let resolved: ResolvedRepo
        do {
            resolved = try await client.resolve(url, legacySigningKey: legacySigningKey)
        } catch {
            throw .fetch(error)
        }
        guard !repos.contains(where: { $0.indexURL == resolved.indexURL || $0.url == resolved.indexURL }) else {
            throw .alreadyAdded
        }
        return RepoCandidate(url: url, resolved: resolved)
    }

    /// Saves a previewed repository the user confirmed.
    func add(_ candidate: RepoCandidate) async throws {
        await waitForSeeding()
        guard !repos.contains(where: { $0.url == candidate.url }) else { throw AddRepoError.alreadyAdded }
        let updated = repos + [Repo(url: candidate.url, indexURL: candidate.resolved.indexURL, index: candidate.index)]
        try await store.saveRepos(updated)
        repos = updated
        indexes[candidate.url] = candidate.index
        problems[candidate.url] = nil
        try? await store.cacheIndex(candidate.index, for: candidate.url)
    }

    /// Removes a repository. Its installed extensions are removed too if `removingExtensions`,
    /// otherwise they stay, without updates. Nothing more is installed from it meanwhile, and
    /// installs already running finish first. If an extension cannot be removed, the repository
    /// stays and the error is thrown (an `ExtensionActionError`).
    func remove(_ repo: Repo, removingExtensions: Bool) async throws {
        await waitForSeeding()
        await installer.closeRepository(repo.url)
        do {
            try await removeClosed(repo, removingExtensions: removingExtensions)
        } catch {
            await installer.reopenRepository(repo.url)
            throw error
        }
        await installer.reopenRepository(repo.url)
    }

    private func removeClosed(_ repo: Repo, removingExtensions: Bool) async throws {
        if removingExtensions {
            do throws(InstallError) {
                try await installer.removeExtensions(of: repo.url)
            } catch {
                await reloadInstalled()
                throw ExtensionActionError.install(error)
            }
            await reloadInstalled()
        }
        let updated = repos.filter { $0.url != repo.url }
        try await store.saveRepos(updated)
        repos = updated
        indexes[repo.url] = nil
        problems[repo.url] = nil
        await store.removeCachedIndex(for: repo.url)
    }
}
