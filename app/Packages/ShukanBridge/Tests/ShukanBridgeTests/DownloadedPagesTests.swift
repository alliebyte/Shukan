// SPDX-License-Identifier: MPL-2.0

import Foundation
import Testing
@testable import ShukanBridge

private struct FixtureImages: PageImageProvider {
    func image(for page: PageRef, saveTo destination: URL) async throws -> PageImage {
        let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII=")!
        try (page.page.url == "bad" ? Data("html".utf8) : png).write(to: destination)
        return PageImage(file: destination, contentType: nil, cacheKey: page.cacheKey)
    }
}

@Test func offlinePagesSurviveReaderCleanup() async throws {
    let root = FileManager.default.temporaryDirectory
    let id = UUID()
    let files = DownloadedPages(root: root, id: id)
    defer { try? files.remove() }
    try await files.save([Page(index: 7), Page(index: 7)], source: "test", chapterURL: "/a",
                         using: FixtureImages()) { _ in }
    let reopened = DownloadedPages(root: root, id: id)
    #expect(reopened.containsAll(2))
    let ref = PageRef(source: "test", chapterURL: "/a", page: Page(index: 1))
    let destination = root.appending(path: UUID().uuidString)
    let image = try await reopened.image(for: ref, saveTo: destination)
    try FileManager.default.removeItem(at: image.file)
    #expect(files.containsAll(2))
    try files.remove()
    #expect(!reopened.containsAll(2))
    try files.remove()
}

@Test func invalidDownloadDiscardsEarlierPages() async throws {
    let files = DownloadedPages(root: .temporaryDirectory, id: UUID())
    await #expect(throws: DownloadedPages.Failure.invalidImage) {
        try await files.save([Page(index: 0), Page(index: 1, url: "bad")], source: "test",
                             chapterURL: "/a", using: FixtureImages()) { _ in }
    }
    #expect(!files.containsAll(1))
}
