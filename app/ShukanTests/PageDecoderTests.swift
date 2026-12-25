// SPDX-License-Identifier: MPL-2.0

import Foundation
import Testing
import UIKit
@testable import Shukan

@MainActor struct PageDecoderTests {
    @Test func keepsOnlyThePagesNextToTheShownOne() async throws {
        let folder = URL.temporaryDirectory.appending(path: "PageDecoderTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let data = UIGraphicsImageRenderer(size: CGSize(width: 30, height: 40), format: format).pngData { _ in }
        let pages = try (0..<4).map { index in
            let page = folder.appending(path: "\(index).png")
            try data.write(to: page)
            return page
        }
        let decoder = PageDecoder()
        decoder.wanted = Set(pages[0...2])
        for page in pages[0...2] {
            guard case .image(let image) = await decoder.image(for: page) else { Issue.record("not decoded"); return }
            #expect(image.size == CGSize(width: 30, height: 40))
        }
        #expect(pages.map { decoder.cached($0) != nil } == [true, true, true, false])
        decoder.wanted = Set(pages[1...3])
        #expect(pages.map { decoder.cached($0) != nil } == [false, true, true, false])
        // Going back decodes a page that was let go again.
        decoder.wanted = Set(pages[0...1])
        guard case .image = await decoder.image(for: pages[0]) else { Issue.record("not decoded again"); return }
        #expect(pages.map { decoder.cached($0) != nil } == [true, true, false, false])
        decoder.close()
        #expect(pages.allSatisfy { decoder.cached($0) == nil })
    }
}
