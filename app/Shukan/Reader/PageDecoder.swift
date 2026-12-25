//
//  PageDecoder.swift
//  Shukan
//
//  Turns a fetched page file into an image the reader can show, off the main thread, and keeps
//  those next to the shown page in memory so turning to a preloaded page shows it at once.
//
//  Pages are decoded at full resolution, so zooming in stays sharp, unless the page is very
//  large: anything over `maxPixels` is scaled down to that many pixels, which keeps one page's
//  bitmap under about 48 MB however tall a long-strip page is. At most `maxConcurrent` pages
//  decode at once; a decode still queued for a page that is no longer next to the shown one is
//  skipped, and nothing is decoded or cached after `close`.
//

import ImageIO
import UIKit

@MainActor
final class PageDecoder {
    enum Outcome {
        case image(UIImage)
        /// The file is not an image ImageIO can read.
        case unreadable
        /// Not decoded: the page is no longer next to the shown one, or the reader closed.
        case skipped
    }

    /// The largest bitmap kept for one page, in pixels (12 megapixels, about 48 MB).
    nonisolated static let maxPixels = 12_000_000
    static let maxConcurrent = 2

    #if DEBUG
    var timings: ReaderTimings?
    #endif
    /// The files of the shown page and its neighbours; only these are decoded and kept.
    var wanted: Set<URL> = [] {
        didSet {
            for file in oldValue.subtracting(wanted) { cache.removeObject(forKey: file.path as NSString) }
        }
    }

    private let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.countLimit = 8
        cache.totalCostLimit = 160 * 1024 * 1024
        return cache
    }()
    private var running: [URL: Task<Outcome, Never>] = [:]
    private var active = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var closed = false
    /// Bumped by `reset`; a decode started before it caches nothing.
    private var epoch = 0

    func cached(_ file: URL) -> UIImage? {
        cache.object(forKey: file.path as NSString)
    }

    /// The decoded page, from the cache or decoded now.
    func image(for file: URL) async -> Outcome {
        while true {
            if let image = cached(file) { return .image(image) }
            let task: Task<Outcome, Never>
            if let running = running[file] {
                task = running
            } else {
                task = Task {
                    let outcome = await self.decodeWhenTurnComes(file)
                    self.running[file] = nil
                    return outcome
                }
                running[file] = task
            }
            let outcome = await task.value
            // Skipped while the page was away, but wanted again by now (the reader came back
            // to it): decode it after all rather than leave it on a spinner.
            if case .skipped = outcome, !closed, wanted.contains(file) { continue }
            return outcome
        }
    }

    /// Starts decoding a page that will probably be shown soon.
    func prefetch(_ file: URL) {
        guard !closed, cached(file) == nil, running[file] == nil else { return }
        Task { _ = await image(for: file) }
    }

    /// The reader closed: drops the cache, skips queued decodes and caches nothing more.
    func close() {
        closed = true
        wanted = []
        cache.removeAllObjects()
    }

    /// Another chapter opened: drops the cache and what was wanted; decodes still running for the
    /// old chapter's pages are not cached.
    func reset() {
        epoch += 1
        wanted = []
        cache.removeAllObjects()
    }

    private func decodeWhenTurnComes(_ file: URL) async -> Outcome {
        if active >= Self.maxConcurrent {
            await withCheckedContinuation { waiting.append($0) }
        } else {
            active += 1
        }
        defer {
            if waiting.isEmpty { active -= 1 } else { waiting.removeFirst().resume() }
        }
        guard !closed, wanted.contains(file) else { return .skipped }
        let started = epoch
        #if DEBUG
        let start = timings == nil ? nil : ContinuousClock.now
        #endif
        let image = await Task.detached(priority: .userInitiated) { Self.decode(file) }.value
        guard !closed, started == epoch else { return .skipped }
        guard let image else { return .unreadable }
        #if DEBUG
        if let start { timings?.decode.append(ReaderTimings.milliseconds(start.duration(to: .now))) }
        #endif
        let cost = image.cgImage.map { $0.bytesPerRow * $0.height } ?? 0
        if wanted.contains(file) { cache.setObject(image, forKey: file.path as NSString, cost: cost) }
        return .image(image)
    }

    /// The image's pixel size from its file header (no decoding), turned upright the way
    /// `decode` shows it: orientations 5 to 8 turn the image a quarter, swapping its sides.
    nonisolated static func dimensions(of file: URL) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0 else { return nil }
        let orientation = properties[kCGImagePropertyOrientation] as? UInt32 ?? 1
        return orientation >= 5 ? (width: height, height: width) : (width: width, height: height)
    }

    /// Decodes the whole file now (not lazily at first draw), honouring its orientation.
    nonisolated static func decode(_ file: URL) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { return nil }
        var longest = 0
        var pixels = 0
        if let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let width = properties[kCGImagePropertyPixelWidth] as? Int,
           let height = properties[kCGImagePropertyPixelHeight] as? Int {
            longest = max(width, height)
            pixels = width * height
        }
        var options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        if longest > 0 {
            let scale = pixels > maxPixels ? (Double(maxPixels) / Double(pixels)).squareRoot() : 1
            options[kCGImageSourceThumbnailMaxPixelSize] = max(Int(Double(longest) * scale), 1)
        }
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }
}
