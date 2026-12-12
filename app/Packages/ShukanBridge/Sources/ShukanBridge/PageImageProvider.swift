// SPDX-License-Identifier: MPL-2.0

import CryptoKit
import Foundation

/// The identity of one page of one chapter of one source.
public struct PageRef: Hashable, Sendable {
    public let source: SourceID
    public let chapterURL: String
    /// As returned by `ExtensionService.pages`, unchanged.
    public let page: Page

    public init(source: SourceID, chapterURL: String, page: Page) {
        self.source = source
        self.chapterURL = chapterURL
        self.page = page
    }

    /// The cache key for this page's image. It is built from the page's identity, not from its
    /// image address, because many sources hand out expiring or signed image addresses. A future
    /// native provider produces the same key for the same page (docs/bridge-contract.md section 7.3).
    public var cacheKey: String {
        let identity = "\(source.rawValue)\n\(chapterURL)\n\(page.index)"
        return SHA256.hash(data: Data(identity.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

/// An image that is on disk.
public struct PageImage: Hashable, Sendable {
    public let file: URL
    public let contentType: String?
    public let cacheKey: String

    public init(file: URL, contentType: String?, cacheKey: String) {
        self.file = file
        self.contentType = contentType
        self.cacheKey = cacheKey
    }
}

/// "Give me this page's image." The reader, the image cache and the downloader depend on this and
/// never on Java, so a native provider can be registered for a source later without touching them.
public protocol PageImageProvider: Sendable {
    func image(for page: PageRef, saveTo destination: URL) async throws -> PageImage
}

/// The first and, for now, only provider: every image comes through the extension's own client.
public struct JavaPageImageProvider: PageImageProvider {
    private let service: ExtensionService

    public init(service: ExtensionService) {
        self.service = service
    }

    public func image(for page: PageRef, saveTo destination: URL) async throws -> PageImage {
        let file = try await service.pageImage(page.source, page: page.page, to: destination)
        return PageImage(file: file.url, contentType: file.contentType, cacheKey: page.cacheKey)
    }
}
