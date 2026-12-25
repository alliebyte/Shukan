// SPDX-License-Identifier: MPL-2.0

import ShukanBridge
import Testing
import UIKit
@testable import Shukan

/// Answers every page with an upright 300 × 400 picture.
private struct Pictures: PageImageProvider {
    func image(for page: PageRef, saveTo destination: URL) async throws -> PageImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        try UIGraphicsImageRenderer(size: CGSize(width: 300, height: 400), format: format)
            .pngData { _ in }.write(to: destination)
        return PageImage(file: destination, contentType: nil, cacheKey: page.cacheKey)
    }
}

@MainActor @Suite(.timeLimit(.minutes(1)))
struct ReaderPagerTests {
    @Test func aPageFitsTheScreenAfterItTurnedWhileZoomedIn() async throws {
        let source = SourceInfo(id: "test", name: "Fixture", lang: "en", supportsLatest: false,
                                baseUrl: nil, isConfigurable: false)
        let row = ChapterRow(position: 0, chapter: Chapter(url: "/chapter", name: "Chapter"))
        let model = ReaderModel(route: ReaderRoute(source: source, seriesTitle: "Fixture", row: row)) {
            ReaderBackend(pages: { _, _ in [Page(index: 0)] }, images: Pictures())
        }
        defer { model.close() }
        model.start()
        let page = ReaderPageViewController(index: 0, model: model)
        page.view.frame = CGRect(x: 0, y: 0, width: 300, height: 600)
        let scroll = try #require(page.view.subviews.lazy.compactMap { $0 as? UIScrollView }.first)
        let picture = try #require(scroll.subviews.lazy.compactMap { $0 as? UIImageView }.first)
        while picture.image == nil {
            try await Task.sleep(for: .milliseconds(10))
            page.apply()
        }
        page.view.layoutIfNeeded()
        #expect(picture.frame.size == CGSize(width: 300, height: 400))

        scroll.setZoomScale(2, animated: false)
        page.view.frame = CGRect(x: 0, y: 0, width: 600, height: 300)
        page.view.layoutIfNeeded()
        scroll.setZoomScale(1, animated: false)
        page.view.layoutIfNeeded()
        #expect(picture.frame == CGRect(x: 187.5, y: 0, width: 225, height: 300))
    }
}
