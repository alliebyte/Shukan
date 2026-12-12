// SPDX-License-Identifier: MPL-2.0

import CryptoKit
import Foundation
import ShukanBridge

/// What the installer needs from the Kotlin host: reading a jar's manifest and signature without
/// running its code, and unloading an extension before its jar goes away. `ExtensionService` is one;
/// the tests use a stand-in. Throw `ExtensionHostUnavailable` when the Java VM cannot be started.
public protocol ExtensionHost: Sendable {
    func inspect(jar: URL) async throws -> ExtensionInfo
    func convertAPK(_ apk: URL, to jar: URL, cache: URL, signingKey: String,
                    packageName: String, versionCode: Int) async throws -> ExtensionInfo
    /// Returns whether it was unloaded. With `retiredJar`, the host retires that exact jar, so a
    /// stale load of it can never run afterwards, and leaves a different jar of the package
    /// loaded. Should not start the VM just to unload.
    func unload(packageName: String, retiredJar: URL?) async throws -> Bool
}

extension ExtensionService: ExtensionHost {}

/// The Java VM (and so the host) could not be started, so no jar can be checked.
public struct ExtensionHostUnavailable: Error, Sendable, CustomStringConvertible {
    public let description: String
    public init(_ description: String) { self.description = description }
}

/// Why installing, updating or removing an extension failed.
public enum InstallError: Error, Hashable, Sendable {
    /// Already being installed, updated or removed.
    case busy
    /// The same or a newer version is installed.
    case alreadyInstalled
    case notInstalled
    /// Installed from another repository; it is updated from that one only.
    case installedFromAnotherRepo
    /// Its repository is being removed.
    case repoClosing
    /// The index's jar address is not `https://` (or not an address at all).
    case badJarAddress
    /// The index's package name could not be a jar file's name (it must be letters, digits, `_` and `.`).
    case badPackageName
    case download(RepoFetchError)
    /// The host could not be started, so the jar could not be checked. Carries the reason, for logs.
    case hostUnavailable(String)
    /// The host found the jar unreadable or not matching its signature (`extensionInvalid`).
    case damaged(String)
    /// The jar is not signed.
    case unsigned
    /// Signed, but not with the repository's key.
    case wrongSigner
    /// An update signed with a different key from the installed version's.
    case signerChanged
    /// The jar is not the extension or version the index listed. Carries what the jar says it is.
    case notTheListedExtension(packageName: String, versionCode: Int?)
    /// Any other failure of the check, for logs.
    case checkFailed(String)
    case cancelled
    /// Reading or writing the files on the device failed.
    case storage(String)
}

/// Downloads extension jars.
public struct JarDownloader: Sendable {
    /// Real jars are a few hundred kilobytes; anything far larger is not one.
    public static let maximumJarSize = 32 * 1024 * 1024

    private let session: URLSession
    private let addresses: RepoClient
    private let maximumSize: Int

    /// Debug builds of the app allow `http://` to this machine, as for repositories.
    public init(session: URLSession = .shared, allowsLocalHTTP: Bool = false, maximumSize: Int = Self.maximumJarSize) {
        self.session = session
        self.addresses = RepoClient(allowsLocalHTTP: allowsLocalHTTP)
        self.maximumSize = maximumSize
    }

    /// The jar's bytes. The body is read as it arrives and the download is cancelled as soon as it
    /// passes the limit (or at once if the server announces a larger size), so a server that sends
    /// an endless body cannot fill the memory.
    public func download(_ url: URL) async throws(InstallError) -> Data {
        guard (try? addresses.address(from: url.absoluteString)) == url else { throw .badJarAddress }
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        do {
            let (bytes, response) = try await session.bytes(for: request)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                bytes.task.cancel()
                throw InstallError.download(.http(http.statusCode))
            }
            if response.expectedContentLength > Int64(maximumSize) {
                bytes.task.cancel()
                throw InstallError.download(.tooLarge)
            }
            var data = Data()
            if response.expectedContentLength > 0 { data.reserveCapacity(Int(response.expectedContentLength)) }
            for try await byte in bytes {
                guard data.count < maximumSize else {
                    bytes.task.cancel()
                    throw InstallError.download(.tooLarge)
                }
                data.append(byte)
            }
            return data
        } catch let error as InstallError {
            throw error
        } catch let error as URLError where error.code == .cancelled {
            throw .cancelled
        } catch let error as URLError {
            throw .download(.network(error.code.rawValue))
        } catch is CancellationError {
            throw .cancelled
        } catch {
            throw .download(.network(URLError.Code.unknown.rawValue))
        }
    }
}

/// Installs, updates and removes extensions.
///
/// A download must be signed by the repository's trusted key and match the listed package
/// and version. An update also has to match the installed signer's key. The host verifies an APK
/// before converting its DEX. The store records the resulting jar's SHA-256 for later loads.
///
/// A jar the host may still have loaded is never deleted: if unloading fails on an update or a
/// removal, the old jar stays (in `retiringJars`) until `cleanUp` in a later launch, when no VM has it.
public actor ExtensionInstaller {
    private let store: ExtensionStore
    private let host: any ExtensionHost
    private let downloader: JarDownloader
    private let now: @Sendable () -> Date
    /// Packages being installed, updated or removed.
    private var busy: Set<String> = []
    /// The repository each running install or update comes from.
    private var installingFrom: [String: URL] = [:]
    /// Repositories being removed: nothing more is installed from them.
    private var closing: Set<URL> = []
    /// Counts the changes started, so `cleanUp` can tell that nothing started while it waited.
    private var generation = 0
    /// Old jar files kept because the host could not unload them; deleted by a later launch's `cleanUp`.
    public private(set) var retiringJars: Set<String> = []

    public init(store: ExtensionStore, host: any ExtensionHost, downloader: JarDownloader = JarDownloader(),
                now: @escaping @Sendable () -> Date = { .now }) {
        self.store = store
        self.host = host
        self.downloader = downloader
        self.now = now
    }

    /// Installs `item` from `repo`, or updates it if an older version is installed. Also reinstalls
    /// an installed extension whose jar has gone missing. The caller makes sure `repo`'s current
    /// index still names the trusted key (the model refuses repositories whose key changed).
    public func install(_ item: CatalogExtension, from repo: Repo) async throws(InstallError) -> InstalledExtension {
        try await install(item, from: repo, bundledJar: nil)
    }

    /// Installs `item` from a jar shipped inside the app instead of downloading it, with the same
    /// checks and records as a download: the jar must be signed with `repo`'s key and be the listed
    /// package and version. `sha256`, if given, must match the file. Only plain jars are accepted.
    public func installBundled(_ item: CatalogExtension, from repo: Repo, jar: URL,
                               sha256: String?) async throws(InstallError) -> InstalledExtension {
        try await install(item, from: repo, bundledJar: (jar, sha256))
    }

    private func install(_ item: CatalogExtension, from repo: Repo,
                         bundledJar: (url: URL, sha256: String?)?) async throws(InstallError) -> InstalledExtension {
        let package = item.packageName
        guard Self.isUsablePackageName(package) else { throw .badPackageName }
        guard !closing.contains(repo.url) else { throw .repoClosing }
        guard busy.insert(package).inserted else { throw .busy }
        installingFrom[package] = repo.url
        generation += 1
        defer {
            busy.remove(package)
            installingFrom[package] = nil
        }

        let current: InstalledExtension?
        do {
            current = try await store.installed().first { $0.packageName == package }
        } catch {
            throw .storage(String(describing: error))
        }
        if let current {
            guard current.repo == repo.url else { throw .installedFromAnotherRepo }
            let present = FileManager.default.fileExists(atPath: store.jar(of: current).path)
            let newer = item.versionCode > current.versionCode
            guard newer || (!present && item.versionCode >= current.versionCode) else { throw .alreadyInstalled }
        }

        let isAPK: Bool
        let data: Data
        if let bundledJar {
            isAPK = false
            do {
                data = try Data(contentsOf: bundledJar.url, options: .mappedIfSafe)
            } catch {
                throw .storage(String(describing: error))
            }
            if let expected = bundledJar.sha256, Self.hex(SHA256.hash(data: data)) != expected.lowercased() {
                throw .damaged("The bundled jar does not match its pinned checksum.")
            }
        } else {
            guard let address = item.jarURL ?? item.apkURL else { throw .badJarAddress }
            isAPK = item.jarURL == nil
            if isAPK, let current, current.signingKey != repo.signingKey { throw .signerChanged }
            data = try await downloader.download(address)
        }
        let folder = store.jarsFolder
        let token = ".incoming-\(UUID().uuidString)"
        let incoming = folder.appending(path: token + ".jar")
        let download = isAPK ? folder.appending(path: token + ".apk") : incoming
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try data.write(to: download, options: .atomic)
        } catch {
            throw .storage(String(describing: error))
        }
        var keep = false
        defer {
            if isAPK { try? FileManager.default.removeItem(at: download) }
            if !keep { try? FileManager.default.removeItem(at: incoming) }
        }

        let info: ExtensionInfo
        if isAPK {
            // The cache namespace changes if the converter or output format changes.
            let cache = store.cacheFolder.appending(path: "apk-jars-v1")
            info = try await inspect {
                try await host.convertAPK(download, to: incoming, cache: cache, signingKey: repo.signingKey,
                                          packageName: package, versionCode: item.versionCode)
            }
        } else {
            info = try await inspect { try await host.inspect(jar: incoming) }
        }
        guard let key = info.signingKey else { throw .unsigned }
        guard info.packageName == package, info.versionCode == item.versionCode else {
            throw .notTheListedExtension(packageName: info.packageName, versionCode: info.versionCode)
        }
        if let current, key != current.signingKey { throw .signerChanged }
        guard key == repo.signingKey else { throw .wrongSigner }

        guard !Task.isCancelled else { throw .cancelled }
        let jarData: Data
        do {
            jarData = isAPK ? try Data(contentsOf: incoming, options: .mappedIfSafe) : data
        } catch {
            throw .storage(String(describing: error))
        }

        // Every version gets a new file name, so a jar the host may still have open is never overwritten.
        let name = "\(package)-\(item.versionCode)-\(UUID().uuidString.prefix(8).lowercased()).jar"
        let destination = folder.appending(path: name)
        do {
            try FileManager.default.moveItem(at: incoming, to: destination)
        } catch {
            throw .storage(String(describing: error))
        }
        keep = true

        let time = now()
        let record = InstalledExtension(
            packageName: package, name: item.name, versionCode: item.versionCode, versionName: item.versionName,
            language: item.language, contentWarning: item.contentWarning, iconURL: item.iconURL, repo: repo.url,
            signingKey: key, jarFile: name, sha256: Self.hex(SHA256.hash(data: jarData)), size: jarData.count,
            installedAt: current?.installedAt ?? time, updatedAt: current == nil ? nil : time,
            convertedFromAPK: isAPK ? true : nil)
        do {
            try await store.updateInstalled { list in
                if let index = list.firstIndex(where: { $0.packageName == package }) {
                    list[index] = record
                } else {
                    list.append(record)
                }
            }
        } catch {
            try? FileManager.default.removeItem(at: destination)
            throw .storage(String(describing: error))
        }

        if let current {
            // The next use loads the new jar; the old one can go once the host has let go of it.
            await retire(current)
        }
        return record
    }

    /// Unloads the extension if the host has it loaded, then deletes its record and its jar.
    public func remove(_ packageName: String) async throws(InstallError) {
        guard busy.insert(packageName).inserted else { throw .busy }
        generation += 1
        defer { busy.remove(packageName) }
        let removed: InstalledExtension?
        do {
            removed = try await store.updateInstalled { list in
                list.firstIndex { $0.packageName == packageName }.map { list.remove(at: $0) }
            }
        } catch {
            throw .storage(String(describing: error))
        }
        guard let removed else { throw .notInstalled }
        await retire(removed)
    }

    /// Unloads `record`'s extension from the host, then deletes its jar. If the host cannot unload
    /// it, the jar stays for a later launch's `cleanUp` (a fresh VM never loads an unrecorded jar).
    /// A host that is not running has nothing loaded, so its `false` is fine.
    ///
    /// The host is told the exact jar being retired, so it refuses a load of that jar handed over
    /// earlier (a Browse screen opened before the change) and never unloads a different jar, such
    /// as the update's. This runs only once the store has the change, so a failed or cancelled
    /// install or update retires nothing; and the unload runs in its own task, so cancelling the
    /// caller after that point cannot stop the fence from reaching the host.
    private func retire(_ record: InstalledExtension) async {
        let host = host
        let packageName = record.packageName
        let jar = store.jar(of: record)
        do {
            _ = try await Task { try await host.unload(packageName: packageName, retiredJar: jar) }.value
        } catch {
            retiringJars.insert(record.jarFile)
            return
        }
        try? FileManager.default.removeItem(at: store.jar(of: record))
    }

    // MARK: Removing a repository

    /// Stops installs from `repo` and waits for the running ones to finish. Call before removing the
    /// repository (and its extensions), and `reopenRepository` after.
    public func closeRepository(_ repo: URL) async {
        closing.insert(repo)
        while installingFrom.values.contains(repo) {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    public func reopenRepository(_ repo: URL) {
        closing.remove(repo)
    }

    /// Removes every extension installed from `repo`, which must be closed. Stops at the first
    /// failure, which it throws.
    public func removeExtensions(of repo: URL) async throws(InstallError) {
        precondition(closing.contains(repo), "close the repository first")
        let packages: [String]
        do {
            packages = try await store.installed().filter { $0.repo == repo }.map(\.packageName)
        } catch {
            throw .storage(String(describing: error))
        }
        for package in packages {
            while busy.contains(package) {   // a removal the user started; let it finish
                try? await Task.sleep(for: .milliseconds(50))
            }
            do {
                try await remove(package)
            } catch .notInstalled {
                continue
            }
        }
    }

    /// Lowers the recorded version by one, so the repository's version shows as an update. For
    /// trying updates on a device (Debug builds only offer it); the jar is not touched.
    @discardableResult
    public func markOutdated(_ packageName: String) async throws(InstallError) -> InstalledExtension {
        guard !busy.contains(packageName) else { throw .busy }
        generation += 1
        let changed: InstalledExtension?
        do {
            changed = try await store.updateInstalled { list in
                guard let index = list.firstIndex(where: { $0.packageName == packageName }) else { return nil }
                list[index].versionCode -= 1
                return list[index]
            }
        } catch {
            throw .storage(String(describing: error))
        }
        guard let changed else { throw .notInstalled }
        return changed
    }

    /// Deletes files in the jars folder that no installed extension uses: downloads interrupted
    /// before they were checked, and jars whose record was removed while the app was stopped.
    /// Jars kept because unloading failed in this launch stay. If anything changed while the list
    /// was being read, it does nothing (the next launch tries again).
    public func cleanUp() async {
        await cleanUp(afterReading: {})
    }

    /// `afterReading` runs while the list has been read and nothing deleted yet; for tests.
    func cleanUp(afterReading: @Sendable () async -> Void) async {
        guard busy.isEmpty else { return }
        let started = generation
        guard let list = try? await store.installed() else { return }
        await afterReading()
        // From here on nothing suspends, so no other call runs until the loop is done.
        guard busy.isEmpty, generation == started else { return }
        let used = Set(list.map(\.jarFile)).union(retiringJars)
        let folder = store.jarsFolder
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return }
        for name in names where !used.contains(name) {
            try? FileManager.default.removeItem(at: folder.appending(path: name))
        }
    }

    private func inspect(_ check: () async throws -> ExtensionInfo) async throws(InstallError) -> ExtensionInfo {
        do {
            return try await check()
        } catch let error as ExtensionHostUnavailable {
            throw .hostUnavailable(error.description)
        } catch ExtensionServiceError.host(let error) where error.code == .extensionInvalid {
            throw .damaged(error.message)
        } catch ExtensionServiceError.transport(let error) {
            throw .hostUnavailable(String(describing: error))
        } catch ExtensionServiceError.cancelled {
            throw .cancelled
        } catch is CancellationError {
            throw .cancelled
        } catch ExtensionServiceError.host(let error) {
            throw .checkFailed("\(error.code): \(error.message)")
        } catch {
            throw .checkFailed(String(describing: error))
        }
    }

    /// Letters, digits, `_` and `.`, not starting with a dot: safe as part of a file name.
    static func isUsablePackageName(_ name: String) -> Bool {
        !name.isEmpty && name.count <= 200 && !name.hasPrefix(".") && !name.contains("..")
            && name.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "_" || $0 == ".") }
    }

    static func hex(_ digest: SHA256.Digest) -> String {
        digest.map { String(format: "%02x", $0) }.joined()
    }
}
