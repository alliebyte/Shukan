// SPDX-License-Identifier: MPL-2.0

import ImageIO
import SwiftData
import UIKit

/// The covers saved with library series. They are read and unpacked away from the main thread, in a
/// context of their own so that the library's entries do not keep the image data in memory.
enum LibraryCovers {
    /// The cover and the address it came from. A cancelled caller can get `nil` for a saved cover.
    static func image(of entry: LibraryEntry) async -> (image: UIImage, url: String?)? {
        guard let database = entry.modelContext?.container else { return nil }
        let url = entry.cachedCoverURL
        let key = "\(entry.uuid.uuidString)\n\(url ?? "")" as NSString
        if let cached = CoverCache.cache.object(forKey: key) { return (cached, url) }
        guard let image = await read(entry.persistentModelID, in: database) else { return nil }
        CoverCache.cache.setObject(image, forKey: key, cost: image.cgImage.map { $0.bytesPerRow * $0.height } ?? 0)
        return (image, url)
    }

    /// Saves a cover the series still uses.
    static func save(_ image: UIImage, url: String, of entry: LibraryEntry, in library: LibraryStore) async {
        guard let data = await png(image), entry.modelContext != nil, entry.cover == url else { return }
        library.write { _ in entry.saveCover(data, url: url) }
    }

    @concurrent static func png(_ image: UIImage) async -> Data? {
        image.pngData()
    }

    @concurrent private static func read(_ id: PersistentIdentifier, in database: ModelContainer) async -> UIImage? {
        // Scrolled past before its turn.
        guard !Task.isCancelled else { return nil }
        return autoreleasepool {
            var fetch = FetchDescriptor<LibraryEntry>(predicate: #Predicate { $0.persistentModelID == id })
            fetch.propertiesToFetch = [\.coverData]
            guard let data = try? ModelContext(database).fetch(fetch).first?.coverData else { return nil }
            return unpacked(data)
        }
    }

    /// At full size, in a bitmap that does not keep `data` as well.
    nonisolated private static func unpacked(_ data: Data) -> UIImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(width, height),
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map { UIImage(cgImage: $0) }
    }
}
