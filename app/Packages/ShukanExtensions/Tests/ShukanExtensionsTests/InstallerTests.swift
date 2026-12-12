// SPDX-License-Identifier: MPL-2.0

import CryptoKit
import Foundation
import ShukanBridge
import Synchronization
import Testing
@testable import ShukanExtensions

/// Stands in for the Kotlin host. The test "jars" are made-up text files that say what the host
/// should report about them: `FAKEJAR <packageName> <versionCode> <signingKey or ->`.
final class FakeHost: ExtensionHost {
    enum Mode: Sendable { case normal, unavailable, invalid, failing }
    let mode: Mode
    let delay: Duration
    /// `unload` throws, as a host that cannot let go of an extension would.
    let unloadFails: Bool
    /// `unload` throws if its task is cancelled, as `ExtensionService` does before dispatching.
    let unloadRefusesWhenCancelled: Bool
    let unloaded = Mutex<[String]>([])
    let inspected = Mutex<[String]>([])

    init(mode: Mode = .normal, delay: Duration = .zero, unloadFails: Bool = false, unloadRefusesWhenCancelled: Bool = false) {
        self.mode = mode
        self.delay = delay
        self.unloadFails = unloadFails
        self.unloadRefusesWhenCancelled = unloadRefusesWhenCancelled
    }

    static func jar(_ package: String, _ versionCode: Int?, key: String?) -> Data {
        Data("FAKEJAR \(package) \(versionCode.map(String.init) ?? "-") \(key ?? "-")".utf8)
    }

    func inspect(jar: URL) async throws -> ExtensionInfo {
        inspected.withLock { $0.append(jar.lastPathComponent) }
        if delay > .zero { try await Task.sleep(for: delay) }
        switch mode {
        case .unavailable: throw ExtensionHostUnavailable("The Java runtime is not available in the Simulator.")
        case .invalid: throw ExtensionServiceError.host(try HostErrorFactory.make("extensionInvalid", "entry altered"))
        case .failing: throw ExtensionServiceError.host(try HostErrorFactory.make("internal", "boom"))
        case .normal: break
        }
        let parts = try String(contentsOf: jar, encoding: .utf8).split(separator: " ").map(String.init)
        guard parts.count == 4, parts[0] == "FAKEJAR" else {
            throw ExtensionServiceError.host(try HostErrorFactory.make("extensionInvalid", "not a jar"))
        }
        return ExtensionInfo(packageName: parts[1], versionName: "x", versionCode: Int(parts[2]), extensionLib: "1.6",
                             nsfw: false, entryClass: "Entry", signingKey: parts[3] == "-" ? nil : parts[3])
    }

    func convertAPK(_ apk: URL, to jar: URL, cache: URL, signingKey: String,
                    packageName: String, versionCode: Int) async throws -> ExtensionInfo {
        let info = try await inspect(jar: apk)
        if info.signingKey == signingKey, info.packageName == packageName, info.versionCode == versionCode {
            try Data("converted bytecode".utf8).write(to: jar)
        }
        return info
    }

    /// The jars fenced as retired, by file name, in call order.
    let retired = Mutex<[String]>([])

    func unload(packageName: String, retiredJar: URL?) async throws -> Bool {
        if unloadFails { throw ExtensionServiceError.host(try HostErrorFactory.make("internal", "cannot unload")) }
        if unloadRefusesWhenCancelled, Task.isCancelled { throw ExtensionServiceError.cancelled }
        unloaded.withLock { $0.append(packageName) }
        if let retiredJar { retired.withLock { $0.append(retiredJar.lastPathComponent) } }
        return true
    }
}

/// `HostError` is decoded only, as the host sends it.
enum HostErrorFactory {
    static func make(_ code: String, _ message: String) throws -> HostError {
        try JSONDecoder().decode(HostError.self, from: Data(#"{"code":"\#(code)","message":"\#(message)"}"#.utf8))
    }
}

let trustedKey = String(repeating: "ab", count: 32)
let otherKey = String(repeating: "cd", count: 32)

@Suite(.serialized) struct InstallerTests {
    let root = FileManager.default.temporaryDirectory.appending(path: "shukan-install-\(UUID().uuidString)")
    /// Each test gets its own stub host name, since the stub's answers are shared.
    let base = "https://jars-\(UUID().uuidString.prefix(8).lowercased()).example"
    var store: ExtensionStore { ExtensionStore(folder: root.appending(path: "Extensions"), cacheFolder: root.appending(path: "Caches")) }
    func failingInstaller(_ host: FakeHost = FakeHost()) -> ExtensionInstaller {
        let failing = ExtensionStore(folder: store.folder, cacheFolder: store.cacheFolder) { _ in
            throw CocoaError(.fileWriteOutOfSpace)
        }
        return ExtensionInstaller(store: failing, host: host, downloader: Self.downloader)
    }

    var repo: Repo {
        Repo(url: URL(string: "\(base)/repo/index.pb")!, indexURL: URL(string: "\(base)/repo/index.pb")!, name: "Example Repo",
             badgeLabel: nil, signingKey: trustedKey, website: nil, addedAt: Date(timeIntervalSince1970: 0))
    }

    static let downloader: JarDownloader = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        return JarDownloader(session: URLSession(configuration: configuration))
    }()

    func installer(_ host: FakeHost = FakeHost(), time: Date = Date(timeIntervalSince1970: 1_000)) -> ExtensionInstaller {
        ExtensionInstaller(store: store, host: host, downloader: Self.downloader, now: { time })
    }

    func item(_ package: String = "eu.kanade.tachiyomi.extension.en.examplecomics", version: Int = 106003,
              warning: ContentWarning = .safe) -> CatalogExtension {
        CatalogExtension(name: "Example Comics", packageName: package, versionCode: version, versionName: "1.6.\(version % 10)",
                         extensionLib: "1.6", contentWarning: warning,
                         jarURL: URL(string: "\(base)/jars/\(package)-\(version).jar")!,
                         iconURL: URL(string: "\(base)/icons/\(package).png"), sources: [], language: "en")
    }

    /// Serves `body` as the jar of `item`.
    func serve(_ item: CatalogExtension, _ body: Data, status: Int = 200) {
        StubProtocol.answers.withLock { $0[(item.jarURL ?? item.apkURL)!.absoluteString] = .init(status: status, body: body) }
    }

    @Test func installsConvertedAPKAndRecordsItsOwnDigest() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let original = item()
        var apk = original
        apk.apkURL = URL(string: "\(base)/apk/extension.apk")!
        apk.jarURL = nil
        let host = FakeHost()
        let installer = installer(host)
        serveGood(apk, key: otherKey)
        await #expect(throws: InstallError.wrongSigner) { try await installer.install(apk, from: repo) }
        #expect(try await store.installed().isEmpty)
        serveGood(apk)
        let installed = try await installer.install(apk, from: repo)
        let data = Data("converted bytecode".utf8)
        #expect(installed.convertedFromAPK == true)
        #expect(installed.signingKey == trustedKey)
        #expect(installed.sha256 == ExtensionInstaller.hex(SHA256.hash(data: data)))
        #expect(try Data(contentsOf: store.jar(of: installed)) == data)
        #expect(host.inspected.withLock { $0.allSatisfy { $0.hasSuffix(".apk") } })
    }

    func serveGood(_ item: CatalogExtension, key: String = trustedKey) {
        serve(item, FakeHost.jar(item.packageName, item.versionCode, key: key))
    }

    func jarFiles() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: store.jarsFolder.path)) ?? []).sorted()
    }

    func cleanup() { try? FileManager.default.removeItem(at: root) }

    // MARK: Install

    @Test func installsAndRecords() async throws {
        defer { cleanup() }
        let item = item()
        serveGood(item)
        let host = FakeHost()
        let record = try await installer(host).install(item, from: repo)

        #expect(record.packageName == item.packageName)
        #expect(record.versionCode == 106003)
        #expect(record.repo == repo.url)
        #expect(record.signingKey == trustedKey)
        #expect(record.language == "en")
        #expect(record.installedAt == Date(timeIntervalSince1970: 1_000))
        #expect(record.updatedAt == nil)
        #expect(record.jarFile.hasPrefix("eu.kanade.tachiyomi.extension.en.examplecomics-106003-"))
        let bytes = FakeHost.jar(item.packageName, 106003, key: trustedKey)
        #expect(record.size == bytes.count)
        #expect(record.sha256 == SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined())
        #expect(try Data(contentsOf: store.jar(of: record)) == bytes)
        #expect(jarFiles() == [record.jarFile])                    // no download left behind
        #expect(try await store.installed() == [record])
        #expect(host.inspected.withLock { $0.count } == 1)

        #expect(record.jarFile == URL(filePath: record.jarFile).lastPathComponent)
        #expect(!FileManager.default.fileExists(atPath: store.folder.appending(path: "installed.json").path))
    }

    @Test func refusesJarsThatFailTheCheck() async throws {
        defer { cleanup() }
        let cases: [(Data, FakeHost.Mode, InstallError)] = [
            (FakeHost.jar("eu.kanade.tachiyomi.extension.en.examplecomics", 106003, key: nil), .normal, .unsigned),
            (FakeHost.jar("eu.kanade.tachiyomi.extension.en.examplecomics", 106003, key: otherKey), .normal, .wrongSigner),
            (FakeHost.jar("eu.kanade.tachiyomi.extension.en.other", 106003, key: trustedKey), .normal,
             .notTheListedExtension(packageName: "eu.kanade.tachiyomi.extension.en.other", versionCode: 106003)),
            (FakeHost.jar("eu.kanade.tachiyomi.extension.en.examplecomics", 106002, key: trustedKey), .normal,
             .notTheListedExtension(packageName: "eu.kanade.tachiyomi.extension.en.examplecomics", versionCode: 106002)),
            (FakeHost.jar("eu.kanade.tachiyomi.extension.en.examplecomics", nil, key: trustedKey), .normal,
             .notTheListedExtension(packageName: "eu.kanade.tachiyomi.extension.en.examplecomics", versionCode: nil)),
            (Data("PK not really a jar".utf8), .normal, .damaged("not a jar")),
            (Data(), .invalid, .damaged("entry altered")),
            (Data(), .unavailable, .hostUnavailable("The Java runtime is not available in the Simulator.")),
            (Data(), .failing, .checkFailed("internal: boom")),
        ]
        for (body, mode, expected) in cases {
            let item = item()
            serve(item, body)
            await #expect(throws: expected) { try await installer(FakeHost(mode: mode)).install(item, from: repo) }
            #expect(try await store.installed().isEmpty)
            #expect(jarFiles().isEmpty)
        }
    }

    @Test func downloadFailures() async throws {
        defer { cleanup() }
        let missing = item(version: 1)
        serve(missing, Data(), status: 404)
        await #expect(throws: InstallError.download(.http(404))) { try await installer().install(missing, from: repo) }

        let huge = item(version: 2)
        serve(huge, Data(count: JarDownloader.maximumJarSize + 1))
        await #expect(throws: InstallError.download(.tooLarge)) { try await installer().install(huge, from: repo) }

        var plain = item(version: 3)
        plain.jarURL = URL(string: "http://example.org/a.jar")!
        await #expect(throws: InstallError.badJarAddress) { try await installer().install(plain, from: repo) }

        let nowhere = item(version: 4)   // nothing served
        await #expect(throws: InstallError.download(.network(URLError.Code.cannotFindHost.rawValue))) {
            try await installer().install(nowhere, from: repo)
        }
        #expect(jarFiles().isEmpty)
    }

    @Test func refusesUnsafePackageNames() async throws {
        defer { cleanup() }
        for name in ["../../evil", "a/b", ".hidden", "", "with space", "ü.x"] {
            await #expect(throws: InstallError.badPackageName) { try await installer().install(item(name), from: repo) }
        }
        #expect(ExtensionInstaller.isUsablePackageName("eu.kanade.tachiyomi.extension.all.example_2"))
    }

    // MARK: Update

    @Test func updatesToANewerVersion() async throws {
        defer { cleanup() }
        let old = item(version: 106003)
        serveGood(old)
        let host = FakeHost()
        let first = try await installer(host).install(old, from: repo)

        // Same version again: nothing to do.
        await #expect(throws: InstallError.alreadyInstalled) { try await installer(host).install(old, from: repo) }

        let new = item(version: 106004)
        serveGood(new)
        let updated = try await installer(host, time: Date(timeIntervalSince1970: 2_000)).install(new, from: repo)
        #expect(updated.versionCode == 106004)
        #expect(updated.installedAt == first.installedAt)
        #expect(updated.updatedAt == Date(timeIntervalSince1970: 2_000))
        #expect(updated.jarFile != first.jarFile)
        #expect(try await store.installed() == [updated])
        #expect(jarFiles() == [updated.jarFile])                    // the old jar is gone
        #expect(host.unloaded.withLock { $0 } == [old.packageName])  // and unloaded from the host
        #expect(host.retired.withLock { $0 } == [first.jarFile])     // exactly the old jar is fenced, never the new one

        // An older version is not an update.
        await #expect(throws: InstallError.alreadyInstalled) { try await installer(host).install(old, from: repo) }
    }

    @Test func updateSignedWithAnotherKeyIsRefused() async throws {
        defer { cleanup() }
        let old = item(version: 1)
        serveGood(old)
        let host = FakeHost()
        let first = try await installer(host).install(old, from: repo)

        // The repository was removed and added again with a new key, and the jar matches that key.
        var rekeyed = repo
        rekeyed.signingKey = otherKey
        let new = item(version: 2)
        serveGood(new, key: otherKey)
        await #expect(throws: InstallError.signerChanged) { try await installer(host).install(new, from: rekeyed) }

        // Signed with the installed key, but not the repository's.
        serveGood(new, key: trustedKey)
        await #expect(throws: InstallError.wrongSigner) { try await installer(host).install(new, from: rekeyed) }

        #expect(try await store.installed() == [first])
        #expect(jarFiles() == [first.jarFile])
        #expect(host.unloaded.withLock { $0 }.isEmpty)   // a refused update unloads and retires nothing
        #expect(host.retired.withLock { $0 }.isEmpty)
    }

    @Test func aFailedOrCancelledUpdateRetiresNothing() async throws {
        defer { cleanup() }
        let old = item(version: 1)
        serveGood(old)
        let host = FakeHost(unloadRefusesWhenCancelled: true)
        let first = try await installer(host).install(old, from: repo)
        let new = item(version: 2)

        // The download fails.
        serve(new, Data(), status: 500)
        await #expect(throws: InstallError.download(.http(500))) { try await installer(host).install(new, from: repo) }

        // Cancelled before the store has the change.
        serveGood(new)
        let installer = installer(host)
        let repo = repo
        let cancelled = Task { () async -> InstallError? in
            withUnsafeCurrentTask { $0?.cancel() }
            do { _ = try await installer.install(new, from: repo) } catch { return error as? InstallError }
            return nil
        }
        #expect(await cancelled.value == .cancelled)

        // The store cannot be written: the new jar is deleted and the old one stays in use.
        let failing = failingInstaller(host)
        var failure: InstallError?
        do { _ = try await failing.install(new, from: repo) } catch { failure = error }
        if case .storage = failure {} else { Issue.record("expected a storage error, got \(String(describing: failure))") }

        #expect(try await store.installed() == [first])
        #expect(jarFiles() == [first.jarFile])
        #expect(host.unloaded.withLock { $0 }.isEmpty)
        #expect(host.retired.withLock { $0 }.isEmpty)
    }

    @Test func cancellingAfterTheStoreHasTheChangeStillRetiresTheOldJar() async throws {
        defer { cleanup() }
        let item = item()
        serveGood(item)
        let host = FakeHost(unloadRefusesWhenCancelled: true)
        let installed = try await installer(host).install(item, from: repo)
        let installer = installer(host)
        let package = item.packageName
        let removal = Task { () async -> InstallError? in
            withUnsafeCurrentTask { $0?.cancel() }
            do { try await installer.remove(package) } catch { return error as? InstallError }
            return nil
        }
        #expect(await removal.value == nil)
        #expect(host.retired.withLock { $0 } == [installed.jarFile])   // the fence reached the host
        #expect(await installer.retiringJars.isEmpty)
        #expect(jarFiles().isEmpty)
    }

    @Test func updatesComeOnlyFromTheRepositoryItWasInstalledFrom() async throws {
        defer { cleanup() }
        let old = item(version: 1)
        serveGood(old)
        _ = try await installer().install(old, from: repo)
        var other = repo
        other.url = URL(string: "\(base)/other/index.pb")!
        let new = item(version: 2)
        serveGood(new)
        await #expect(throws: InstallError.installedFromAnotherRepo) { try await installer().install(new, from: other) }
    }

    @Test func reinstallsAMissingJar() async throws {
        defer { cleanup() }
        let item = item()
        serveGood(item)
        let first = try await installer().install(item, from: repo)
        try FileManager.default.removeItem(at: store.jar(of: first))
        let again = try await installer().install(item, from: repo)
        #expect(FileManager.default.fileExists(atPath: store.jar(of: again).path))
        #expect(try await store.installed() == [again])
    }

    @Test func oneJobPerExtensionAtATime() async throws {
        defer { cleanup() }
        let item = item()
        serveGood(item)
        let installer = installer(FakeHost(delay: .milliseconds(300)))
        let first = Task { try await installer.install(item, from: repo) }
        try await Task.sleep(for: .milliseconds(100))
        await #expect(throws: InstallError.busy) { try await installer.install(item, from: repo) }
        await #expect(throws: InstallError.busy) { try await installer.remove(item.packageName) }
        _ = try await first.value
    }

    // MARK: Remove

    @Test func removesTheRecordAndTheJar() async throws {
        defer { cleanup() }
        let a = item("eu.kanade.tachiyomi.extension.en.a")
        let b = item("eu.kanade.tachiyomi.extension.en.b")
        serveGood(a)
        serveGood(b)
        let host = FakeHost()
        let removed = try await installer(host).install(a, from: repo)
        let kept = try await installer(host).install(b, from: repo)
        try await installer(host).remove(a.packageName)
        #expect(try await store.installed() == [kept])
        #expect(jarFiles() == [kept.jarFile])
        #expect(host.unloaded.withLock { $0 } == [a.packageName])
        #expect(host.retired.withLock { $0 } == [removed.jarFile])   // only the removed extension's jar is fenced
        await #expect(throws: InstallError.notInstalled) { try await installer(host).remove(a.packageName) }
    }

    @Test func removingWorksWithoutTheHost() async throws {
        defer { cleanup() }
        let item = item()
        serveGood(item)
        _ = try await installer().install(item, from: repo)
        try await installer(FakeHost(mode: .unavailable)).remove(item.packageName)
        #expect(try await store.installed().isEmpty)
        #expect(jarFiles().isEmpty)
    }

    // MARK: Housekeeping

    @Test func markOutdatedShowsTheRepositoryVersionAsAnUpdate() async throws {
        defer { cleanup() }
        let item = item(version: 5)
        serveGood(item)
        _ = try await installer().install(item, from: repo)
        let marked = try await installer().markOutdated(item.packageName)
        #expect(marked.versionCode == 4)
        let index = RepoIndex(name: "Example Repo", badgeLabel: nil, signingKey: trustedKey, website: nil,
                              extensions: [item], skippedWithoutArtifact: 0)
        let items = InstallStatus.items(try await store.installed(), repos: [repo], indexes: [repo.url: index]) { _ in true }
        #expect(items.first?.status == .updateAvailable(item))
        // And the update goes through: the jar really is the listed version.
        #expect(try await installer().install(item, from: repo).versionCode == 5)
        await #expect(throws: InstallError.notInstalled) { try await installer().markOutdated("eu.kanade.none") }
    }

    @Test func cleanUpLeavesAloneWhatChangedWhileItRead() async throws {
        defer { cleanup() }
        let first = item("eu.kanade.tachiyomi.extension.en.a")
        let second = item("eu.kanade.tachiyomi.extension.en.b")
        serveGood(first)
        serveGood(second)
        let installer = installer()
        _ = try await installer.install(first, from: repo)
        let repo = repo
        // An install that starts and finishes while cleanUp waits for the list must keep its jar.
        await installer.cleanUp(afterReading: {
            _ = try? await installer.install(second, from: repo)
        })
        let list = try await store.installed()
        #expect(list.count == 2)
        #expect(jarFiles() == list.map(\.jarFile).sorted())
    }

    @Test func aJarTheHostCannotUnloadIsKeptUntilALaterLaunch() async throws {
        defer { cleanup() }
        let old = item(version: 1)
        serveGood(old)
        let stuck = FakeHost(unloadFails: true)
        let first = try await installer(stuck).install(old, from: repo)
        let new = item(version: 2)
        serveGood(new)
        let installer = installer(stuck)
        let updated = try await installer.install(new, from: repo)
        #expect(await installer.retiringJars == [first.jarFile])
        #expect(jarFiles() == [first.jarFile, updated.jarFile].sorted())   // the old jar stays
        await installer.cleanUp()
        #expect(jarFiles() == [first.jarFile, updated.jarFile].sorted())   // even through cleanUp

        try await installer.remove(new.packageName)
        #expect(try await store.installed().isEmpty)
        #expect(jarFiles() == [first.jarFile, updated.jarFile].sorted())

        await self.installer().cleanUp()   // the next launch: no VM holds them
        #expect(jarFiles().isEmpty)
    }

    @Test func removingARepositoryWaitsForItsInstallsAndBlocksNewOnes() async throws {
        defer { cleanup() }
        let a = item("eu.kanade.tachiyomi.extension.en.a")
        let b = item("eu.kanade.tachiyomi.extension.en.b")
        let other = item("eu.kanade.tachiyomi.extension.en.other")
        serveGood(a)
        serveGood(b)
        serveGood(other)
        var otherRepo = repo
        otherRepo.url = URL(string: "\(base)/other/index.pb")!
        let installer = installer(FakeHost(delay: .milliseconds(300)))
        _ = try await installer.install(other, from: otherRepo)
        let repo = repo
        let running = Task { try await installer.install(a, from: repo) }
        try await Task.sleep(for: .milliseconds(100))

        await installer.closeRepository(repo.url)
        // The install that was running finished first.
        #expect(try await store.installed().map(\.packageName).contains(a.packageName))
        _ = try await running.value
        await #expect(throws: InstallError.repoClosing) { try await installer.install(b, from: repo) }

        try await installer.removeExtensions(of: repo.url)
        #expect(try await store.installed().map(\.packageName) == [other.packageName])
        await installer.reopenRepository(repo.url)
        _ = try await installer.install(b, from: repo)
    }

    @Test func removingARepositoryReportsAFailure() async throws {
        defer { cleanup() }
        let a = item("eu.kanade.tachiyomi.extension.en.a")
        serveGood(a)
        _ = try await installer().install(a, from: repo)
        let installer = failingInstaller()
        await installer.closeRepository(repo.url)
        await #expect(throws: InstallError.self) { try await installer.removeExtensions(of: repo.url) }
    }

    @Test func cleanUpDeletesUnusedFiles() async throws {
        defer { cleanup() }
        let item = item()
        serveGood(item)
        let record = try await installer().install(item, from: repo)
        try Data("x".utf8).write(to: store.jarsFolder.appending(path: ".incoming-1.jar"))
        try Data("x".utf8).write(to: store.jarsFolder.appending(path: "old-1.jar"))
        await installer().cleanUp()
        #expect(jarFiles() == [record.jarFile])
    }

    /// The M6 import format. If this test has to change, the migration must handle both.
    @Test func readsTheM6InstalledFormat() async throws {
        defer { cleanup() }
        let folder = root.appending(path: "Extensions")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("""
        { "format" : 1, "extensions" : [ { "contentWarning" : "mixed", "iconURL" : "https://example.org/icon.png",
          "installedAt" : "2026-12-10T10:00:00Z", "jarFile" : "eu.kanade.tachiyomi.extension.en.example-7-0a1b2c3d.jar",
          "language" : "en", "name" : "Example", "packageName" : "eu.kanade.tachiyomi.extension.en.example",
          "repo" : "https://example.org/index.pb", "sha256" : "\(String(repeating: "0", count: 64))",
          "signingKey" : "\(trustedKey)", "size" : 1234, "updatedAt" : "2026-12-11T10:00:00Z",
          "versionCode" : 7, "versionName" : "1.4.7" } ] }
        """.utf8).write(to: folder.appending(path: "installed.json"))
        // Interrupt between the local file save and publishing the imported records.
        let interrupted = ExtensionStore(folder: folder, cacheFolder: store.cacheFolder) { _ in
            throw CocoaError(.fileWriteOutOfSpace)
        }
        await #expect(throws: CocoaError.self) { try await interrupted.installed() }
        let list = try await store.installed()
        try #require(list.count == 1)
        let original = try await store.legacyInstalled()
        #expect(list == original)
        #expect(list.first?.contentWarning == .mixed)
        #expect(list.first?.versionCode == 7)
        #expect(list.first?.updatedAt != nil)
        #expect(store.jar(of: list[0]).lastPathComponent == "eu.kanade.tachiyomi.extension.en.example-7-0a1b2c3d.jar")
    }
}

/// Sends a body that never ends, 64 KB at a time, until the client stops it, and counts what it sent.
final class EndlessProtocol: URLProtocol, @unchecked Sendable {
    static let sent = Mutex<Int>(0)
    static let stopped = Mutex<Bool>(false)
    private let stop = Mutex<Bool>(false)

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        Thread.detachNewThread { [self] in
            for _ in 0..<2_000 {   // 128 MB at most, if nothing stops it
                if stop.withLock({ $0 }) { return }
                client?.urlProtocol(self, didLoad: Data(count: 64 * 1024))
                Self.sent.withLock { $0 += 1 }
                Thread.sleep(forTimeInterval: 0.001)
            }
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    override func stopLoading() {
        stop.withLock { $0 = true }
        Self.stopped.withLock { $0 = true }
    }
}

@Suite(.serialized) struct JarDownloadLimitTests {
    @Test func anEndlessBodyIsCutOffAtTheLimit() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [EndlessProtocol.self]
        let downloader = JarDownloader(session: URLSession(configuration: configuration), maximumSize: 256 * 1024)
        await #expect(throws: InstallError.download(.tooLarge)) {
            try await downloader.download(URL(string: "https://endless.example/a.jar")!)
        }
        try await Task.sleep(for: .milliseconds(200))
        #expect(EndlessProtocol.stopped.withLock { $0 })          // the download was cancelled
        #expect(EndlessProtocol.sent.withLock { $0 } < 100)       // long before the 2,000 chunks
    }

    @Test func anAnnouncedSizeOverTheLimitIsRefusedAtOnce() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        let downloader = JarDownloader(session: URLSession(configuration: configuration), maximumSize: 1024)
        let url = "https://announced-\(UUID().uuidString.prefix(8).lowercased()).example/a.jar"
        StubProtocol.answers.withLock { $0[url] = .init(status: 200, body: Data(count: 10), headers: ["Content-Length": "2048"]) }
        await #expect(throws: InstallError.download(.tooLarge)) { try await downloader.download(URL(string: url)!) }
        let exact = "https://exact-\(UUID().uuidString.prefix(8).lowercased()).example/a.jar"
        StubProtocol.answers.withLock { $0[exact] = .init(status: 200, body: Data(count: 1024)) }
        #expect(try await downloader.download(URL(string: exact)!).count == 1024)
    }
}

@Suite struct InstallStatusTests {
    let repoURL = URL(string: "https://example.org/index.pb")!

    func record(_ package: String, version: Int, repo: URL? = nil, warning: ContentWarning = .safe) -> InstalledExtension {
        InstalledExtension(packageName: package, name: package.uppercased(), versionCode: version, versionName: "\(version)",
                           language: "en", contentWarning: warning, iconURL: nil, repo: repo ?? repoURL, signingKey: trustedKey,
                           jarFile: "\(package).jar", sha256: "", size: 0, installedAt: .distantPast)
    }

    func listed(_ package: String, version: Int) -> CatalogExtension {
        CatalogExtension(name: package, packageName: package, versionCode: version, versionName: "\(version)", extensionLib: nil,
                         contentWarning: .safe, jarURL: URL(string: "https://example.org/\(package).jar")!, iconURL: nil,
                         sources: [], language: "en")
    }

    @Test func statuses() {
        let repo = Repo(url: repoURL, indexURL: repoURL, name: "R", badgeLabel: nil, signingKey: trustedKey, website: nil,
                        addedAt: .distantPast)
        let index = RepoIndex(name: "R", badgeLabel: nil, signingKey: trustedKey, website: nil,
                              extensions: [listed("same", version: 2), listed("newer", version: 3), listed("gone", version: 2)],
                              skippedWithoutArtifact: 0)
        let installed = [
            record("same", version: 2), record("newer", version: 2), record("unlisted", version: 1),
            record("orphan", version: 1, repo: URL(string: "https://removed.example/index.pb")!), record("gone", version: 2),
        ]
        let items = InstallStatus.items(installed, repos: [repo], indexes: [repoURL: index]) { $0.packageName != "gone" }
        let byName = Dictionary(uniqueKeysWithValues: items.map { ($0.installed.packageName, $0.status) })
        #expect(byName["same"] == .upToDate)
        #expect(byName["newer"] == .updateAvailable(listed("newer", version: 3)))
        #expect(byName["unlisted"] == .notListed)
        #expect(byName["orphan"] == .repoRemoved)
        #expect(byName["gone"] == .missingFile(listed("gone", version: 2)))
        #expect(items.map(\.installed.packageName) == installed.map(\.packageName))   // order kept
    }

    @Test func adultAndNameFiltersApplyLanguagesDoNot() {
        let safe = record("eu.kanade.tachiyomi.extension.ja.safe", version: 1)
        let adult = record("eu.kanade.tachiyomi.extension.en.adult", version: 1, warning: .nsfw)
        let filter = CatalogFilter(languages: ["en"], showAdult: false)
        #expect(InstallStatus.allows(safe, filter: filter))
        #expect(!InstallStatus.allows(adult, filter: filter))
        #expect(InstallStatus.allows(adult, filter: CatalogFilter(languages: [], showAdult: true)))
        #expect(!InstallStatus.allows(safe, filter: CatalogFilter(languages: ["ja"], showAdult: true, text: "adult")))
        #expect(InstallStatus.allows(safe, filter: CatalogFilter(languages: [], showAdult: false, text: "SAFE")))
    }
}
