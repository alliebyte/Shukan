// SPDX-License-Identifier: MPL-2.0

import Foundation

/// The typed face of the bridge to the Kotlin extension host (docs/bridge-contract.md section 7.2).
///
/// Calls run concurrently: the actor only guards its request counter, and every call awaits its
/// own answer. Cancelling the calling `Task` sends `host.cancel` for that call.
public actor ExtensionService {
    /// The contract version this code speaks. `start` refuses a host that speaks another.
    public static let contractVersion = 1

    private let transport: any HostTransport
    private var counter = 0

    public init(transport: any HostTransport) {
        self.transport = transport
    }

    // MARK: Host

    /// Initialises the host. Call once before anything else. `persistentDirectory`, if given, is a
    /// folder kept across launches where the host keeps its cookies (logins, Cloudflare clearances).
    @discardableResult
    public func start(dataDirectory: URL, persistentDirectory: URL? = nil) async throws -> HostInfo {
        let info: HostInfo = try await call("host.init", InitArguments(
            dataDirectory: dataDirectory.path, contractVersion: Self.contractVersion, persistentDirectory: persistentDirectory?.path))
        guard info.contractVersion == Self.contractVersion else {
            throw ExtensionServiceError.decoding("The host speaks contract version \(info.contractVersion), the app \(Self.contractVersion).")
        }
        return info
    }

    // MARK: Extensions

    /// Reads an extension jar's manifest without running any of its code.
    public func inspect(jar: URL) async throws -> ExtensionInfo {
        try await call("extension.inspect", JarArguments(jar: jar.path))
    }

    /// Verifies the APK and reads its manifest. Writes a converted jar only when its signer, package,
    /// and version match the expected values. The returned signer belongs to the APK.
    public func convertAPK(_ apk: URL, to jar: URL, cache: URL, signingKey: String,
                           packageName: String, versionCode: Int) async throws -> ExtensionInfo {
        try await call("extension.convertApk", APKArguments(apk: apk.path, jar: jar.path, cache: cache.path,
                                                            signingKey: signingKey, packageName: packageName,
                                                            versionCode: versionCode))
    }

    /// Loads an extension and lists its sources. Loading the same jar again returns the same sources.
    public func load(jar: URL, sha256: String? = nil) async throws -> LoadedExtension {
        try await call("extension.load", JarArguments(jar: jar.path, sha256: sha256))
    }

    /// Unloads an extension; returns whether it was unloaded. With `retiredJar`, the host also
    /// retires that jar, even if nothing was loaded, so a load of it handed over earlier is
    /// refused (`extensionInvalid`), and it unloads the extension only if it is loaded from that
    /// jar, never from another one such as an update's. Without it, this is the plain unload and
    /// the jar may be loaded again.
    @discardableResult
    public func unload(packageName: String, retiredJar: URL? = nil) async throws -> Bool {
        let answer: UnloadAnswer = try await call("extension.unload", UnloadArguments(packageName: packageName, retiredJar: retiredJar?.path))
        return answer.unloaded
    }

    // MARK: Sources

    public func filters(_ source: SourceID) async throws -> [Filter] {
        let answer: FiltersAnswer = try await call("source.filters", SourceArguments(sourceId: source))
        return answer.filters
    }

    public func popular(_ source: SourceID, page: Int) async throws -> MangaPage {
        try await call("source.popular", PageArguments(sourceId: source, page: page))
    }

    public func latest(_ source: SourceID, page: Int) async throws -> MangaPage {
        try await call("source.latest", PageArguments(sourceId: source, page: page))
    }

    /// Searches a source. Pass `filters` as the tree from `filters(_:)` with the states you want.
    public func search(_ source: SourceID, page: Int, query: String, filters: [Filter]? = nil) async throws -> MangaPage {
        try await call("source.search", SearchArguments(sourceId: source, page: page, query: query, filters: filters))
    }

    /// Details and chapter list of a series, as the extension returns them.
    public func mangaUpdate(
        _ source: SourceID, manga: Manga, chapters: [Chapter] = [],
        fetchDetails: Bool = true, fetchChapters: Bool = true
    ) async throws -> MangaUpdate {
        try await call("source.mangaUpdate", MangaUpdateArguments(
            sourceId: source, manga: manga, chapters: chapters, fetchDetails: fetchDetails, fetchChapters: fetchChapters))
    }

    public func pages(_ source: SourceID, chapter: Chapter) async throws -> [Page] {
        let answer: PagesAnswer = try await call("source.pages", ChapterArguments(sourceId: source, chapter: chapter))
        return answer.pages
    }

    /// Fetches one page image through the extension's own client and writes it to `destination`.
    public func pageImage(_ source: SourceID, page: Page, to destination: URL) async throws -> FetchedFile {
        try await call("source.pageImage", PageImageArguments(sourceId: source, page: page, destination: destination.path))
    }

    /// Fetches any URL through the source's client and headers (covers, in practice) into `destination`.
    public func fetchFile(_ source: SourceID, url: URL, to destination: URL) async throws -> FetchedFile {
        try await call("source.fetchUrl", FetchArguments(sourceId: source, url: url.absoluteString, destination: destination.path))
    }

    /// The address of a series on the site, to open in a browser.
    public func webURL(_ source: SourceID, manga: Manga) async throws -> URL {
        let answer: URLAnswer = try await call("source.mangaUrl", MangaArguments(sourceId: source, manga: manga))
        return try answer.resolved()
    }

    /// The address of a chapter on the site, to open in a browser.
    public func webURL(_ source: SourceID, chapter: Chapter) async throws -> URL {
        let answer: URLAnswer = try await call("source.chapterUrl", ChapterArguments(sourceId: source, chapter: chapter))
        return try answer.resolved()
    }

    /// The settings screen of a configurable source (`isConfigurable == true`).
    public func preferences(_ source: SourceID) async throws -> [SourcePreference] {
        let answer: PreferencesAnswer = try await call("source.preferences", SourceArguments(sourceId: source))
        return answer.preferences
    }

    /// Updates one setting of a configurable source, running its change listener and persisting on approval.
    public func setPreference(_ source: SourceID, key: String, value: PreferenceValue) async throws -> PreferenceUpdate {
        try await call("source.setPreference", SetPreferenceArguments(sourceId: source, key: key, value: value))
    }

    // MARK: Cookies

    /// The cookies the host's jar sends to `url` (shared by every extension and their web views).
    public func cookies(for url: URL) async throws -> [HostCookie] {
        let answer: CookiesAnswer = try await call("cookies.get", URLArguments(url: url.absoluteString))
        return answer.cookies
    }

    /// Stores cookies in the host's jar (from the app's web views, after a login); returns how many it kept.
    /// `userAgent` is the web view's: with it, a `cf_clearance` among the cookies counts as a Cloudflare
    /// clearance for its site, and the host sends that site the same User-Agent from then on.
    @discardableResult
    public func setCookies(_ cookies: [HostCookie], userAgent: String? = nil) async throws -> Int {
        let answer: StoredAnswer = try await call("cookies.set", CookiesArguments(cookies: cookies, userAgent: userAgent))
        return answer.stored
    }

    /// Empties the host's jar and forgets every Cloudflare clearance.
    public func clearCookies() async throws {
        let _: ClearedAnswer = try await call("cookies.clear", EmptyArguments())
    }

    // MARK: The call itself

    private func nextID() -> String {
        counter += 1
        return "c-\(counter)"
    }

    func call<Arguments: Encodable & Sendable, Result: Decodable & Sendable>(
        _ method: String, _ arguments: Arguments
    ) async throws -> Result {
        let id = nextID()
        let request: Data
        do {
            request = try JSONEncoder().encode(Request(id: id, method: method, args: arguments))
        } catch {
            throw ExtensionServiceError.decoding("Could not build the \(method) request: \(error)")
        }
        let transport = self.transport

        // A task cancelled before dispatch sends nothing: its `host.cancel` would name an ID
        // the host has never seen, which the contract treats as "not cancelled".
        if Task.isCancelled { throw ExtensionServiceError.cancelled }

        let response: Data
        do {
            response = try await withTaskCancellationHandler {
                try await transport.send(request)
            } onCancel: {
                Task { await Self.sendCancel(of: id, over: transport) }
            }
        } catch is CancellationError {
            throw ExtensionServiceError.cancelled
        } catch let error as ExtensionServiceError {
            throw error
        } catch {
            throw ExtensionServiceError.transport(error)
        }

        // The cancel may have reached the host before this call was registered (an unknown
        // ID, above), so the call ran anyway. Its answer is discarded, never delivered.
        if Task.isCancelled { throw ExtensionServiceError.cancelled }

        let envelope: Envelope<Result>
        do {
            envelope = try JSONDecoder().decode(Envelope<Result>.self, from: response)
        } catch {
            throw ExtensionServiceError.decoding("Could not read the answer to \(method): \(error)")
        }
        if let failure = envelope.error {
            // Even "cancelled", which the host should not say here: this task was not (see above), and
            // screens show nothing for a cancelled call, so they would keep loading.
            throw ExtensionServiceError.host(failure)
        }
        guard let result = envelope.ok else {
            throw ExtensionServiceError.decoding("The answer to \(method) has neither ok nor error.")
        }
        return result
    }

    /// Asks the host to stop the call with this ID. Failures are ignored: the call is being
    /// abandoned anyway, and a host that already finished it answers `cancelled: false`.
    private static func sendCancel(of id: String, over transport: any HostTransport) async {
        guard let data = try? JSONEncoder().encode(Request(id: "x-\(id)", method: "host.cancel", args: CancelArguments(target: id))) else { return }
        _ = try? await transport.sendControl(data)
    }
}

// MARK: - Wire format

private struct Request<Arguments: Encodable & Sendable>: Encodable, Sendable {
    let id: String
    let method: String
    let args: Arguments
}

private struct Envelope<Result: Decodable & Sendable>: Decodable, Sendable {
    let id: String?
    let ok: Result?
    let error: HostError?
}

private struct InitArguments: Encodable, Sendable {
    let dataDirectory: String
    let contractVersion: Int
    /// Left out when nil.
    let persistentDirectory: String?
}

private struct EmptyArguments: Encodable, Sendable {}
private struct URLArguments: Encodable, Sendable { let url: String }
private struct CookiesArguments: Encodable, Sendable { let cookies: [HostCookie]; let userAgent: String? }
private struct CookiesAnswer: Decodable, Sendable { let cookies: [HostCookie] }
private struct StoredAnswer: Decodable, Sendable { let stored: Int }
private struct ClearedAnswer: Decodable, Sendable { let cleared: Bool }

private struct CancelArguments: Encodable, Sendable { let target: String }
private struct JarArguments: Encodable, Sendable {
    let jar: String
    var sha256: String? = nil
}
private struct APKArguments: Encodable, Sendable {
    let apk: String
    let jar: String
    let cache: String
    let signingKey: String
    let packageName: String
    let versionCode: Int
}
private struct UnloadArguments: Encodable, Sendable { let packageName: String; let retiredJar: String? }
private struct SourceArguments: Encodable, Sendable { let sourceId: SourceID }
private struct PageArguments: Encodable, Sendable { let sourceId: SourceID; let page: Int }
private struct MangaArguments: Encodable, Sendable { let sourceId: SourceID; let manga: Manga }
private struct ChapterArguments: Encodable, Sendable { let sourceId: SourceID; let chapter: Chapter }
private struct PageImageArguments: Encodable, Sendable { let sourceId: SourceID; let page: Page; let destination: String }
private struct FetchArguments: Encodable, Sendable { let sourceId: SourceID; let url: String; let destination: String }
private struct SetPreferenceArguments: Encodable, Sendable { let sourceId: SourceID; let key: String; let value: PreferenceValue }

private struct SearchArguments: Encodable, Sendable {
    let sourceId: SourceID
    let page: Int
    let query: String
    let filters: [Filter]?
}

/// Arguments left at their defaults are left out, as the contract's examples show.
private struct MangaUpdateArguments: Encodable, Sendable {
    let sourceId: SourceID
    let manga: Manga
    let chapters: [Chapter]
    let fetchDetails: Bool
    let fetchChapters: Bool

    private enum CodingKeys: String, CodingKey { case sourceId, manga, chapters, fetchDetails, fetchChapters }

    func encode(to encoder: any Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(sourceId, forKey: .sourceId)
        try c.encode(manga, forKey: .manga)
        if !chapters.isEmpty { try c.encode(chapters, forKey: .chapters) }
        if !fetchDetails { try c.encode(false, forKey: .fetchDetails) }
        if !fetchChapters { try c.encode(false, forKey: .fetchChapters) }
    }
}

private struct UnloadAnswer: Decodable, Sendable { let unloaded: Bool }
private struct FiltersAnswer: Decodable, Sendable { let filters: [Filter] }
private struct PagesAnswer: Decodable, Sendable { let pages: [Page] }
private struct PreferencesAnswer: Decodable, Sendable { let preferences: [SourcePreference] }

private struct URLAnswer: Decodable, Sendable {
    let url: String

    func resolved() throws -> URL {
        guard let parsed = URL(string: url) else {
            throw ExtensionServiceError.decoding("The host sent an address that is not a URL: \(url)")
        }
        return parsed
    }
}
