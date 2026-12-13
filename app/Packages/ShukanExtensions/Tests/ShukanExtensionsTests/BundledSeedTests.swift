// SPDX-License-Identifier: MPL-2.0

import CryptoKit
import Foundation
import ShukanBridge
import Synchronization
import Testing
@testable import ShukanExtensions

/// A host that keeps source settings in memory, as the Kotlin host keeps them in shared preferences.
final class FakeSettingsHost: SourceSettingsHost {
    let values: Mutex<[String: [String: String]]>
    let loads = Mutex(0)
    let refuse: Mutex<Set<String>>

    init(values: [String: [String: String]] = [:], refuse: Set<String> = []) {
        self.values = Mutex(values)
        self.refuse = Mutex(refuse)
    }

    func load(jar: URL, sha256: String?) async throws -> LoadedExtension {
        loads.withLock { $0 += 1 }
        return LoadedExtension(info: ExtensionInfo(packageName: "p", versionName: "1", versionCode: 1, extensionLib: "1.6",
                                                   nsfw: false, entryClass: "E", signingKey: trustedKey),
                               sources: [], skippedSources: 0)
    }

    func preferences(_ source: SourceID) async throws -> [SourcePreference] {
        let current = values.withLock { $0[source.rawValue] ?? [:] }
        return ["Address", "Username", "Password", "API key"].map { key in
            SourcePreference(key: key, kind: .text(value: current[key] ?? "", dialogTitle: nil, dialogMessage: nil))
        }
    }

    func setPreference(_ source: SourceID, key: String, value: PreferenceValue) async throws -> PreferenceUpdate {
        guard !refuse.withLock({ $0.contains(key) }) else { return PreferenceUpdate(accepted: false, preferences: []) }
        if case .string(let text) = value {
            values.withLock { $0[source.rawValue, default: [:]][key] = text }
        }
        return PreferenceUpdate(accepted: true, preferences: try await preferences(source))
    }
}

@Suite(.serialized) struct BundledSeedTests {
    let root = FileManager.default.temporaryDirectory.appending(path: "shukan-seed-\(UUID().uuidString)")
    let package = "eu.kanade.tachiyomi.extension.all.exampleserver"
    let sourceID = "4242"
    var store: ExtensionStore { ExtensionStore(folder: root.appending(path: "Extensions"), cacheFolder: root.appending(path: "Caches")) }
    let repoURL = URL(string: "https://bundled.example/index.json")!

    func catalog(key: String = trustedKey, version: Int = 106001) throws -> BundledCatalog {
        let folder = root.appending(path: "Bundle")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let jar = folder.appending(path: "server.jar")
        let data = FakeHost.jar(package, version, key: key)
        try data.write(to: jar)
        let item = CatalogExtension(name: "Example Server", packageName: package, versionCode: version, versionName: "1.6.1",
                                    extensionLib: "1.6", contentWarning: .safe,
                                    jarURL: URL(string: "https://bundled.example/server.jar"), iconURL: nil,
                                    sources: [CatalogSource(id: sourceID, name: "Example Server", language: "all", homeURL: nil)],
                                    language: "all")
        let index = RepoIndex(name: "Bundled", badgeLabel: nil, signingKey: trustedKey, website: nil,
                              extensions: [item], skippedWithoutArtifact: 0)
        let settings = BundledCatalog.SourceSettings(
            sourceId: sourceID, onlyIfEmpty: ["Address", "Username", "Password", "API key"],
            values: [.init(key: "Address", value: "https://demo.example"),
                     .init(key: "Username", value: "demo@example.org"),
                     .init(key: "Password", value: "demo")])
        return BundledCatalog(repoURL: repoURL, index: index, extensions: [
            .init(item: item, jar: jar, sha256: ExtensionInstaller.hex(SHA256.hash(data: data)), settings: [settings])
        ])
    }

    func seeder(_ host: FakeHost = FakeHost()) -> BundledSeeder {
        BundledSeeder(store: store, installer: ExtensionInstaller(store: store, host: host), now: { Date(timeIntervalSince1970: 5) })
    }

    @Test func freshInstallAddsRepoInstallsAndConfiguresOnce() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let settings = FakeSettingsHost()
        let catalog = try catalog()
        let failures = await seeder().run(catalog) { settings }
        #expect(failures.isEmpty)
        #expect(try await store.repos().map(\.url) == [repoURL])
        #expect(await store.cachedIndex(for: repoURL) != nil)
        let installed = try await store.installed()
        #expect(installed.map(\.packageName) == [package])
        #expect(installed.first?.repo == repoURL)
        #expect(settings.values.withLock { $0[sourceID] } == [
            "Address": "https://demo.example", "Username": "demo@example.org", "Password": "demo"])

        // A relaunch changes nothing and does not touch the host again.
        let again = await seeder().run(catalog) { settings }
        #expect(again.isEmpty)
        #expect(try await store.repos().count == 1)
        #expect(try await store.installed().count == 1)
        #expect(settings.loads.withLock { $0 } == 1)
    }

    @Test func removedRepoAndExtensionStayRemoved() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let catalog = try catalog()
        let host = FakeHost()
        _ = await seeder(host).run(catalog) { FakeSettingsHost() }
        try await ExtensionInstaller(store: store, host: host).remove(package)
        try await store.saveRepos([])
        let failures = await seeder(host).run(catalog) { FakeSettingsHost() }
        #expect(failures.isEmpty)
        #expect(try await store.repos().isEmpty)
        #expect(try await store.installed().isEmpty)
    }

    @Test func upgradeKeepsExistingExtensionAndItsSettings() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        // An earlier version installed the extension from another repository and the user set their own server.
        let other = Repo(url: URL(string: "https://other.example/index.pb")!, indexURL: nil, name: "Other", badgeLabel: nil,
                         signingKey: trustedKey, website: nil, addedAt: .distantPast)
        try await store.saveRepos([other])
        let catalog = try catalog()
        var listed = catalog.extensions[0].item
        listed.versionCode = 106000
        let host = FakeHost()
        let jarData = FakeHost.jar(package, 106000, key: trustedKey)
        let oldJar = root.appending(path: "old.jar")
        try jarData.write(to: oldJar)
        _ = try await ExtensionInstaller(store: store, host: host).installBundled(listed, from: other, jar: oldJar, sha256: nil)
        let settings = FakeSettingsHost(values: [sourceID: ["Address": "https://mine.example", "Username": "me", "Password": "secret"]])

        let failures = await seeder(host).run(catalog) { settings }
        #expect(failures.isEmpty)
        #expect(try await store.repos().map(\.url) == [other.url, repoURL])
        let installed = try await store.installed()
        #expect(installed.count == 1)
        #expect(installed.first?.repo == other.url)
        #expect(installed.first?.versionCode == 106000)
        #expect(settings.loads.withLock { $0 } == 0)
        #expect(settings.values.withLock { $0[sourceID]?["Address"] } == "https://mine.example")
        #expect(settings.values.withLock { $0[sourceID]?["Password"] } == "secret")
    }

    @Test func existingRepoIsNotAddedTwice() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let same = Repo(url: repoURL, indexURL: repoURL, name: "Bundled", badgeLabel: nil, signingKey: trustedKey,
                        website: nil, addedAt: .distantPast)
        try await store.saveRepos([same])
        _ = await seeder().run(try catalog()) { FakeSettingsHost() }
        #expect(try await store.repos() == [same])
    }

    @Test func settingsTheUserFilledInAreKept() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        // Settings left behind by an earlier install of the extension.
        let settings = FakeSettingsHost(values: [sourceID: ["API key": "key-123"]])
        let failures = await seeder().run(try catalog()) { settings }
        #expect(failures.isEmpty)
        #expect(settings.values.withLock { $0[sourceID] } == ["API key": "key-123"])
    }

    @Test func wrongSignerIsRefusedAndRetriedNextLaunch() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let bad = try catalog(key: otherKey)
        let failures = await seeder().run(bad) { FakeSettingsHost() }
        #expect(failures.keys.contains(BundledSeeder.extensionStep(package)))
        #expect(try await store.installed().isEmpty)
        let good = try catalog()
        #expect(await seeder().run(good) { FakeSettingsHost() }.isEmpty)
        #expect(try await store.installed().count == 1)
    }

    @Test func tamperedJarFailsItsChecksum() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let catalog = try catalog()
        try (FakeHost.jar(package, 106001, key: trustedKey) + Data(" ".utf8)).write(to: catalog.extensions[0].jar)
        let failures = await seeder().run(catalog) { FakeSettingsHost() }
        guard case .damaged? = failures[BundledSeeder.extensionStep(package)] as? InstallError else {
            Issue.record("expected a checksum failure, got \(failures)")
            return
        }
        #expect(try await store.installed().isEmpty)
    }

    @Test func settingsStoppedPartWayAreFinishedNextLaunch() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let catalog = try catalog()
        // Address is saved, then the username is refused.
        let settings = FakeSettingsHost(refuse: ["Username"])
        let failures = await seeder().run(catalog) { settings }
        #expect(failures.keys.contains(BundledSeeder.settingsStep(package)))
        #expect(settings.values.withLock { $0[sourceID] } == ["Address": "https://demo.example"])
        settings.refuse.withLock { $0 = [] }
        #expect(await seeder().run(catalog) { settings }.isEmpty)
        #expect(settings.values.withLock { $0[sourceID] } == [
            "Address": "https://demo.example", "Username": "demo@example.org", "Password": "demo"])
    }

    @Test func repoAddedByFolderAddressIsUsedForTheInstall() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = Repo(url: URL(string: "https://bundled.example/")!, indexURL: repoURL, name: "Bundled", badgeLabel: nil,
                          signingKey: trustedKey, website: nil, addedAt: .distantPast)
        try await store.saveRepos([folder])
        let settings = FakeSettingsHost()
        #expect(await seeder().run(try catalog()) { settings }.isEmpty)
        #expect(try await store.repos() == [folder])
        #expect(try await store.installed().first?.repo == folder.url)
        #expect(settings.values.withLock { $0[sourceID]?["Address"] } == "https://demo.example")
    }

    @Test func loadsSeedAndBundledIndex() throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appending(path: "BundledExtensions")
        try FileManager.default.createDirectory(at: folder.appending(path: "server"), withIntermediateDirectories: true)
        try Data("jar".utf8).write(to: folder.appending(path: "server/server.jar"))
        let index = """
        {"name":"Bundled","signingKey":"\(trustedKey)","extensionList":{"extensions":[{"name":"Example Server",
        "packageName":"\(package)","resources":{"jarUrl":"https://bundled.example/server.jar"},"versionCode":"106001",
        "versionName":"1.6.1","contentWarning":"CONTENT_WARNING_SAFE","sources":[{"id":"\(sourceID)","name":"Example Server","language":"all"}]}]}}
        """
        try Data(index.utf8).write(to: folder.appending(path: "index.json"))
        let seed = root.appending(path: "BundledSeed.json")
        try Data("""
        {"format":1,"repository":"\(repoURL.absoluteString)","index":"index.json","extensions":[{"packageName":"\(package)",
        "jar":"server/server.jar","sha256":"00","settings":[{"sourceId":"\(sourceID)","onlyIfEmpty":["Address"],
        "values":[{"key":"Address","value":"https://demo.example"}]}]}]}
        """.utf8).write(to: seed)
        let catalog = try #require(try BundledCatalog.load(seed: seed, folder: folder))
        #expect(catalog.repoURL == repoURL)
        #expect(catalog.extensions.first?.item.versionCode == 106001)
        #expect(catalog.extensions.first?.settings.first?.values.first?.value == "https://demo.example")
        // Without the bundled files (a Debug build made without them) nothing is seeded.
        #expect(try BundledCatalog.load(seed: seed, folder: root.appending(path: "missing")) == nil)
    }

    func repo(_ url: URL, indexURL: URL? = nil) -> Repo {
        Repo(url: url, indexURL: indexURL, name: "R", badgeLabel: nil, signingKey: trustedKey, website: nil,
             addedAt: .distantPast)
    }

    func installed(_ package: String, from repo: URL? = nil) -> InstalledExtension {
        InstalledExtension(packageName: package, name: "E", versionCode: 1, versionName: "1", language: "en",
                           contentWarning: .safe, iconURL: nil, repo: repo ?? repoURL, signingKey: trustedKey,
                           jarFile: "e.jar", sha256: "00", size: 1, installedAt: .distantPast)
    }

    @Test func bundledRepositoryMatchesSavedAndFolderAddresses() throws {
        let catalog = try catalog()
        let otherURL = URL(string: "https://other.example/index.pb")!
        // As the seeder saves it, as the user adding the same address leaves it, and as a folder
        // address that resolved to the same index leaves it.
        #expect(catalog.isBundledRepository(repo(repoURL, indexURL: repoURL)))
        #expect(catalog.isBundledRepository(repo(repoURL)))
        #expect(catalog.isBundledRepository(repo(URL(string: "https://bundled.example/")!, indexURL: repoURL)))
        #expect(!catalog.isBundledRepository(repo(otherURL)))
        #expect(!catalog.isBundledRepository(repo(otherURL, indexURL: repoURL.appending(path: "other"))))
        #expect(catalog.isBundledExtension(packageName: package))
        #expect(!catalog.isBundledExtension(packageName: "example.other"))
    }

    @Test func userAddedCountsOnlyWhatIsNotBundled() throws {
        let catalog = try catalog()
        let bundled = repo(repoURL, indexURL: repoURL)
        let other = repo(URL(string: "https://other.example/index.pb")!)
        #expect(!UserAdded.hasRepository([], bundled: catalog))
        #expect(!UserAdded.hasRepository([bundled], bundled: catalog))
        #expect(!UserAdded.hasRepository([repo(URL(string: "https://bundled.example/")!, indexURL: repoURL)], bundled: catalog))
        #expect(UserAdded.hasRepository([bundled, other], bundled: catalog))

        // The bundled extension counts as built-in even installed from another repository, and
        // another extension from the bundled repository counts as the user's own.
        let otherPackage = "example.other"
        #expect(!UserAdded.hasInstalledExtension([], bundled: catalog))
        #expect(!UserAdded.hasInstalledExtension([installed(package)], bundled: catalog))
        #expect(!UserAdded.hasInstalledExtension([installed(package, from: other.url)], bundled: catalog))
        #expect(UserAdded.hasInstalledExtension([installed(package), installed(otherPackage)], bundled: catalog))
    }

    @Test func withoutACatalogEverythingCountsAsUserAdded() {
        let any = repo(URL(string: "https://other.example/index.pb")!)
        #expect(!UserAdded.hasRepository([], bundled: nil))
        #expect(UserAdded.hasRepository([any], bundled: nil))
        #expect(!UserAdded.hasInstalledExtension([], bundled: nil))
        #expect(UserAdded.hasInstalledExtension([installed("example.other")], bundled: nil))
    }
}
