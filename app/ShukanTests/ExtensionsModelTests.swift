// SPDX-License-Identifier: MPL-2.0

import Foundation
import ShukanBridge
import ShukanExtensions
import Testing
@testable import Shukan

@MainActor struct ExtensionsModelTests {
    /// A server that never answers.
    private final class Silent: URLProtocol {
        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
        override func startLoading() {}
        override func stopLoading() {}
    }

    /// Leaving the screen cancels its pull to refresh, which says nothing about the repositories.
    @Test(.timeLimit(.minutes(1))) func aCancelledRefreshReportsNoProblem() async throws {
        let folder = URL.temporaryDirectory.appending(path: "ExtensionsModelTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [Silent.self]
        let store = ExtensionStore(folder: folder.appending(path: "support"), cacheFolder: folder.appending(path: "caches"))
        try await store.saveRepos([Repo(url: URL(string: "https://repo.example/index.json")!, indexURL: nil, name: "Example",
                                        badgeLabel: nil, signingKey: "00", website: nil, addedAt: .now)])
        let model = ExtensionsModel(store: store, client: RepoClient(session: URLSession(configuration: configuration)),
                                    installer: ExtensionInstaller(store: store, host: AppExtensionHost()))
        await model.loadSaved()
        #expect(model.repos.count == 1)

        let refresh = Task { await model.refresh() }
        while !model.isRefreshing { await Task.yield() }
        refresh.cancel()
        await refresh.value
        #expect(model.problems.isEmpty)
        #expect(!model.isRefreshing)
    }
}
