// SPDX-License-Identifier: MPL-2.0

import Foundation
import Synchronization
import Testing
@testable import ShukanExtensions

@Suite struct ExtensionStoreTests {
    func temporaryStore() -> (ExtensionStore, URL) {
        let root = FileManager.default.temporaryDirectory.appending(path: "shukan-store-\(UUID().uuidString)")
        return (ExtensionStore(folder: root.appending(path: "Extensions"), cacheFolder: root.appending(path: "Caches")), root)
    }

    @Test func reposRoundTrip() async throws {
        let (store, root) = temporaryStore()
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(try await store.repos().isEmpty)

        let index = try Resource.index()
        let repo = Repo(url: URL(string: "https://example.org/index.json")!,
                        indexURL: URL(string: "https://example.org/index.json")!, index: index,
                        addedAt: Date(timeIntervalSince1970: 1_760_000_000))
        try await store.saveRepos([repo])
        #expect(try await store.repos() == [repo])

        let reopened = ExtensionStore(folder: store.folder, cacheFolder: store.cacheFolder)
        #expect(try await reopened.repos() == [repo])
        #expect(!FileManager.default.fileExists(atPath: store.folder.appending(path: "repos.json").path))
    }

    /// The M6 import format. If this test has to change, the migration must handle both.
    @Test func readsTheM6Format() async throws {
        let (store, root) = temporaryStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appending(path: "Extensions")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("""
        { "format" : 1, "repos" : [ { "addedAt" : "2026-10-12T10:00:00Z", "badgeLabel" : "EX", "name" : "Example Repo",
          "signingKey" : "0123456789abcdeffedcba98765432100123456789abcdeffedcba9876543210",
          "url" : "https://example.org/index.json", "website" : "https://example.org" } ] }
        """.utf8).write(to: folder.appending(path: "repos.json"))
        let second = folder.appending(path: "installed.json")
        try Data("bad".utf8).write(to: second)
        await #expect(throws: DecodingError.self) { try await store.repos() }
        try Data(#"{"format":1,"extensions":[]}"#.utf8).write(to: second)
        let repos = try await store.repos()
        #expect(repos.count == 1)
        #expect(repos.first?.name == "Example Repo")
        #expect(repos.first?.url.absoluteString == "https://example.org/index.json")
        try await store.saveRepos([])
        let reopened = ExtensionStore(folder: folder, cacheFolder: store.cacheFolder)
        #expect(try await reopened.repos().isEmpty)
    }

    @Test func indexCopies() async throws {
        let (store, root) = temporaryStore()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = URL(string: "https://example.org/index.json")!
        #expect(await store.cachedIndex(for: url) == nil)
        try await store.cacheIndex(try Resource.index(), for: url)
        #expect(await store.cachedIndex(for: url)?.name == "Example Repo")
        #expect(await store.cachedIndex(for: URL(string: "https://other.example.org/index.json")!) == nil)
        await store.removeCachedIndex(for: url)
        #expect(await store.cachedIndex(for: url) == nil)
    }
}

@Suite struct RepoAddressTests {
    let client = RepoClient()

    @Test func acceptsHTTPSAndAddsAMissingScheme() throws {
        #expect(try client.address(from: " https://example.org/repo/index.json \n").absoluteString == "https://example.org/repo/index.json")
        #expect(try client.address(from: "example.org/index.json").absoluteString == "https://example.org/index.json")
    }

    @Test func refusesOthers() {
        #expect(throws: RepoAddressError.notHTTPS) { try client.address(from: "http://example.org/index.json") }
        #expect(throws: RepoAddressError.notHTTPS) { try client.address(from: "http://127.0.0.1:8000/index.json") }
        #expect(throws: RepoAddressError.invalid) { try client.address(from: "ftp://example.org/index.json") }
        #expect(throws: RepoAddressError.invalid) { try client.address(from: "") }
        #expect(throws: RepoAddressError.invalid) { try client.address(from: "https://") }
    }

    @Test func debugBuildsMayUseLocalHTTP() throws {
        let local = RepoClient(allowsLocalHTTP: true)
        #expect(try local.address(from: "http://127.0.0.1:8000/index.json").host() == "127.0.0.1")
        #expect(throws: RepoAddressError.notHTTPS) { try local.address(from: "http://example.org/index.json") }
    }
}

/// Answers every request from a table, so fetching can be tested without a network.
final class StubProtocol: URLProtocol {
    struct Answer: Sendable { var status: Int; var body: Data; var headers: [String: String] = [:] }
    static let answers = Mutex<[String: Answer]>([:])

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let key = request.url?.absoluteString ?? ""
        guard let answer = Self.answers.withLock({ $0[key] }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: answer.status, httpVersion: nil, headerFields: answer.headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: answer.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite(.serialized) struct RepoFetchTests {
    let client: RepoClient = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        return RepoClient(session: URLSession(configuration: configuration))
    }()

    func answer(_ url: String, status: Int = 200, body: Data) {
        StubProtocol.answers.withLock { $0[url] = .init(status: status, body: body) }
    }

    func resolve(_ url: String) async throws(RepoFetchError) -> ResolvedRepo {
        try await client.resolve(URL(string: url)!)
    }

    @Test func protobufAndJSONIndexesDirectly() async throws {
        answer("https://stub.example/a/index.pb", body: try Resource.data("index-sample.pb"))
        answer("https://stub.example/a/index.json", body: try Resource.data("index-sample.json"))
        let pb = try await resolve("https://stub.example/a/index.pb")
        #expect(pb.index.name == "Example Repo")
        #expect(pb.indexURL.absoluteString == "https://stub.example/a/index.pb")
        #expect(pb.data == (try Resource.data("index-sample.pb")))
        #expect(try await resolve("https://stub.example/a/index.json").index == pb.index)
    }

    @Test func repoJSONAndFolderAddressesLeadToTheIndex() async throws {
        answer("https://stub.example/repo", status: 404, body: Data())
        answer("https://stub.example/repo/repo.json", body: try Resource.data("repo-sample.json"))
        answer("https://stub.example/repo/index.pb", body: try Resource.data("index-sample.pb"))
        #expect(try await resolve("https://stub.example/repo/repo.json").indexURL.absoluteString == "https://stub.example/repo/index.pb")
        #expect(try await resolve("https://stub.example/repo").indexURL.absoluteString == "https://stub.example/repo/index.pb")
    }

    @Test func oldIndexAddressFindsRepoJSONBesideIt() async throws {
        answer("https://stub.example/repo/index.min.json", body: try Resource.data("index-mihon-apk.json"))
        answer("https://stub.example/repo/repo.json", body: try Resource.data("repo-sample.json"))
        answer("https://stub.example/repo/index.pb", body: try Resource.data("index-sample.pb"))
        #expect(try await resolve("https://stub.example/repo/index.min.json").index.name == "Example Repo")

        answer("https://stub.example/old/index.min.json", body: try Resource.data("index-mihon-apk.json"))
        answer("https://stub.example/old/repo.json", status: 404, body: Data())
        await #expect(throws: RepoFetchError.index(.legacyNeedsSigningKey)) { try await resolve("https://stub.example/old/index.min.json") }
    }

    @Test func legacyAPKIndexWithPinnedKey() async throws {
        answer("https://stub.example/legacy/index.min.json", body: try Resource.data("index-mihon-apk.json"))
        answer("https://stub.example/legacy/repo.json", status: 404, body: Data())
        let address = URL(string: "https://stub.example/legacy/index.min.json")!
        let resolved = try await client.resolve(address, legacySigningKey: trustedKey)
        let item = try #require(resolved.index.extensions.first)
        #expect(resolved.index.signingKey == trustedKey)
        #expect(item.jarURL == nil)
        #expect(item.apkURL?.absoluteString == "https://stub.example/legacy/apk/tachiyomi-en.examplecomics-v1.4.3.apk")
        #expect(item.sources.first?.name == "Example Comics")
    }

    @Test func repoJSONWithAnotherKeyIsRefused() async throws {
        answer("https://stub.example/mismatch/repo.json",
               body: Data(try String(decoding: Resource.data("repo-other-key.json"), as: UTF8.self)
                   .replacingOccurrences(of: "stub.example/repo/", with: "stub.example/mismatch/").utf8))
        answer("https://stub.example/mismatch/index.pb", body: try Resource.data("index-sample.pb"))
        await #expect(throws: RepoFetchError.index(.keyMismatch)) { try await resolve("https://stub.example/mismatch/repo.json") }
    }

    @Test func reportsFailures() async throws {
        answer("https://stub.example/missing.json", status: 404, body: Data())
        answer("https://stub.example/page.html", body: try Resource.data("not-json.html"))
        answer("https://stub.example/huge.json", body: Data(count: RepoClient.maximumIndexSize + 1))

        await #expect(throws: RepoFetchError.http(404)) { try await resolve("https://stub.example/missing.json") }
        await #expect(throws: RepoFetchError.index(.notJSON)) { try await resolve("https://stub.example/page.html") }
        await #expect(throws: RepoFetchError.tooLarge) { try await resolve("https://stub.example/huge.json") }
        await #expect(throws: RepoFetchError.network(URLError.Code.cannotFindHost.rawValue)) {
            try await resolve("https://stub.example/nowhere.json")
        }
    }
}
