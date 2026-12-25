// SPDX-License-Identifier: MPL-2.0

import Foundation
import ImageIO

/// One folder per download. Ordinal filenames preserve source order even when
/// indices repeat. Signed image URLs are never needed to reopen a chapter.
public struct DownloadedPages: PageImageProvider {
    public let folder: URL

    public init(root: URL, id: UUID) {
        folder = root.appending(path: id.uuidString, directoryHint: .isDirectory)
    }

    private func name(_ index: Int) -> String { "\(index).img" }
    private func file(_ index: Int) -> URL { folder.appending(path: name(index)) }

    public func containsAll(_ count: Int) -> Bool {
        guard count > 0, let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return false }
        let files = Set(names)
        return (0..<count).allSatisfy { files.contains(name($0)) }
    }

    public func remove() throws {
        do { try FileManager.default.removeItem(at: folder) }
        catch CocoaError.fileNoSuchFile { }
    }

    public enum Failure: Error { case empty, invalidImage }

    /// The caller only publishes a page count after this returns successfully.
    public func save(_ pages: [Page], source: SourceID, chapterURL: String,
                     using provider: any PageImageProvider,
                     progress: @Sendable (Int) async -> Void) async throws {
        guard !pages.isEmpty else { throw Failure.empty }
        try Task.checkCancellation()
        try remove()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        do {
            for (ordinal, page) in pages.enumerated() {
                try Task.checkCancellation()
                let ref = PageRef(source: source, chapterURL: chapterURL, page: page)
                let url = file(ordinal)
                _ = try await provider.image(for: ref, saveTo: url)
                try Task.checkCancellation()
                guard Self.readable(url) else { throw Failure.invalidImage }
                await progress(ordinal + 1)
            }
            try Task.checkCancellation()
        } catch {
            try? remove()
            throw error
        }
    }

    private static func readable(_ url: URL) -> Bool {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetStatus(source) == .statusComplete else { return false }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                         kCGImageSourceThumbnailMaxPixelSize: 32]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) != nil
            && CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete
    }

    public func image(for page: PageRef, saveTo destination: URL) async throws -> PageImage {
        // The preloader owns (and may unlink) every URL it receives.
        try FileManager.default.linkItem(at: file(page.page.index), to: destination)
        return PageImage(file: destination, contentType: nil, cacheKey: page.cacheKey)
    }
}
