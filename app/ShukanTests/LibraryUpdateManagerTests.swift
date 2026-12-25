// SPDX-License-Identifier: MPL-2.0

import Foundation
import ShukanBridge
import Testing
@testable import Shukan

@MainActor struct LibraryUpdateManagerTests {
    private let folder = URL.temporaryDirectory.appending(path: "LibraryUpdateManagerTests-\(UUID().uuidString)")

    /// As when the app is opened just after iOS ended its background check.
    @Test(arguments: [false, true]) func aCheckStartedWhileACancelledOneEndsStillRuns(onOpen: Bool) async throws {
        let suite = "LibraryUpdateManagerTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: folder)
        }
        let library = try LibraryStore(folder: folder)
        let source = SourceInfo(id: SourceID("test"), name: "Test", lang: "en", supportsLatest: false,
                                baseUrl: nil, isConfigurable: false)
        let route = SeriesRoute(source: source, manga: Manga(url: "/one", title: "One"), package: "example")
        let entry = try LibraryEntry(route: route, details: SeriesDetails(initial: route.manga),
                                     chaptersLoaded: false, chapterURLs: nil)
        #expect(library.write { $0.insert(entry) })
        let updater = LibraryUpdateManager(library: library, defaults: defaults)

        let first = Task { await updater.refreshManually() }
        while !updater.isUpdating { await Task.yield() }
        updater.cancel()
        if onOpen { await updater.refreshOnOpenIfDue() } else { await updater.refreshManually() }
        await first.value

        // The extension is not installed, so the check that ran reports one failure.
        #expect(updater.lastRunSummary?.cancelled == false)
        #expect(updater.lastRunSummary?.failed == 1)
        #expect(!updater.isUpdating)
    }
}
