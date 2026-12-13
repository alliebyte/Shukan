// SPDX-License-Identifier: MPL-2.0

import Foundation

/// How the reader lays out a chapter's pages.
public enum ReadingMode: String, CaseIterable, Sendable, Codable {
    /// One page at a time, turned right to left like a printed manga (the default).
    case rightToLeft
    /// One page at a time, turned left to right like a Western comic.
    case leftToRight
    /// One page at a time, turned upwards (the next page comes up from the bottom).
    case vertical
    /// Every page one under the other in one continuous scroll, for long-strip comics.
    case webtoon

    public static let `default` = ReadingMode.rightToLeft

    /// Whether the reader shows one page at a time (every mode but webtoon).
    public var isPaged: Bool { self != .webtoon }

    /// Whether the page slider runs right to left (page 1 at the right end).
    public var sliderIsRightToLeft: Bool { self == .rightToLeft }
}

/// Where a tap landed on a reader page, and what it does.
///
/// In the horizontal modes the page is split into three equal columns. In right-to-left reading
/// the left column turns to the next page and the right column to the previous one, the way a
/// printed manga's pages turn; left-to-right reading mirrors that. The middle column shows or
/// hides the reader's controls.
///
/// In the vertical modes (vertical paging and webtoon) the zones are L-shaped: the page is split
/// into a three-by-three grid; the top row and the middle row's left cell go back, the bottom
/// row and the middle row's right cell go forward, and the centre cell shows or hides the
/// controls, so either hand reaches both directions.
public enum ReaderTapZone: Sendable, Equatable {
    case next
    case previous
    case menu

    /// The zone for a tap `x` points from the page's left edge on a page `width` points wide.
    public static func zone(atX x: Double, width: Double, rightToLeft: Bool = true) -> ReaderTapZone {
        guard width > 0, x.isFinite else { return .menu }
        let third = width / 3
        if x < third { return rightToLeft ? .next : .previous }
        if x >= width - third { return rightToLeft ? .previous : .next }
        return .menu
    }

    /// The zone for a tap at (`x`, `y`) points from the top left of a page `width` by `height`
    /// points, in reading mode `mode`.
    public static func zone(atX x: Double, y: Double, width: Double, height: Double,
                            mode: ReadingMode) -> ReaderTapZone {
        switch mode {
        case .rightToLeft: return zone(atX: x, width: width, rightToLeft: true)
        case .leftToRight: return zone(atX: x, width: width, rightToLeft: false)
        case .vertical, .webtoon:
            guard width > 0, height > 0, x.isFinite, y.isFinite else { return .menu }
            let third = height / 3
            if y < third { return .previous }
            if y >= height - third { return .next }
            return zone(atX: x, width: width, rightToLeft: false)
        }
    }
}

/// Which way a chapter change goes, in reading order.
public enum ChapterDirection: Sendable, Hashable {
    /// The chapter read after this one (usually the newer one).
    case next
    /// The chapter read before this one.
    case previous
}

/// The chapters either side of the open one.
///
/// Sources list a series' chapters newest first (the convention the extensions follow), so the
/// chapter read after the one at `position` is the one listed just above it (`position - 1`),
/// and the one read before it is listed just below (`position + 1`).
public enum ChapterNeighbours {
    /// The list position of the chapter in `direction` from `position` in a list of `count`
    /// chapters, or `nil` at either end (or for a position outside the list).
    public static func position(_ direction: ChapterDirection, from position: Int, count: Int) -> Int? {
        guard position >= 0, position < count else { return nil }
        let target = direction == .next ? position - 1 : position + 1
        return target >= 0 && target < count ? target : nil
    }
}

/// One screen of the paged reader: a page, the transition shown past either end of the chapter,
/// or the adjacent chapter itself (arriving there opens that chapter).
///
/// A chapter of `pageCount` pages is laid out, in reading order, as
/// `[chapter(.previous)] transition(.previous) page(0) … page(pageCount - 1) transition(.next) [chapter(.next)]`;
/// the `chapter` items exist only when there is such a chapter. Both transitions are always
/// there, so the reader also says when there is no chapter further on.
public enum ReaderItem: Sendable, Hashable {
    case page(Int)
    case transition(ChapterDirection)
    case chapter(ChapterDirection)

    /// The page index, for a page.
    public var page: Int? {
        if case .page(let index) = self { return index }
        return nil
    }

    /// Keep the exact selected page in the model. The pager groups it only for display.
    public func spreadStart(_ pairing: PagePairing) -> Self {
        guard case .page(let index) = self else { return self }
        return .page(pairing.first(index))
    }

    public func turn(forward: Bool, pairing: PagePairing, pageCount: Int, hasNext: Bool, hasPrevious: Bool) -> Self? {
        if !forward {
            return spreadStart(pairing).previous(pageCount: pageCount, hasPrevious: hasPrevious)?.spreadStart(pairing)
        }
        if case .page(let index) = self, pageCount > 0 {
            return Self.page(pairing.range(index, count: pageCount).upperBound).next(pageCount: pageCount, hasNext: hasNext)
        }
        return next(pageCount: pageCount, hasNext: hasNext)
    }

    /// The item after this one in reading order, or `nil` at the end (or for an empty chapter).
    public func next(pageCount: Int, hasNext: Bool) -> ReaderItem? {
        guard pageCount > 0 else { return nil }
        switch self {
        case .chapter(.previous): return .transition(.previous)
        case .transition(.previous): return .page(0)
        case .page(let index):
            if index < 0 { return .page(0) }
            return index + 1 < pageCount ? .page(index + 1) : .transition(.next)
        case .transition(.next): return hasNext ? .chapter(.next) : nil
        case .chapter(.next): return nil
        }
    }

    /// The item before this one in reading order, or `nil` at the start (or for an empty chapter).
    public func previous(pageCount: Int, hasPrevious: Bool) -> ReaderItem? {
        guard pageCount > 0 else { return nil }
        switch self {
        case .chapter(.next): return .transition(.next)
        case .transition(.next): return .page(pageCount - 1)
        case .page(let index):
            if index >= pageCount { return .page(pageCount - 1) }
            return index > 0 ? .page(index - 1) : .transition(.previous)
        case .transition(.previous): return hasPrevious ? .chapter(.previous) : nil
        case .chapter(.previous): return nil
        }
    }

    /// The item's place in reading order, for telling which way a jump between two items goes:
    /// the previous chapter comes first and the next chapter last.
    public func order(pageCount: Int) -> Int {
        switch self {
        case .chapter(.previous): return -2
        case .transition(.previous): return -1
        case .page(let index): return index
        case .transition(.next): return max(pageCount, 0)
        case .chapter(.next): return max(pageCount, 0) + 1
        }
    }
}

/// The order in which a chapter's page images are fetched while the reader shows one page.
public enum PreloadPlan {
    /// The pages to have on disk while `current` is shown, most wanted first: `current`, then
    /// every page of `visible` (pages also on screen, as in the webtoon strip) nearest `current`
    /// first, then up to `ahead` pages after `current` in reading order, then up to `behind`
    /// pages before it, nearest first. Each page appears once; pages outside `0..<count` are left
    /// out; an out-of-range `current` is clamped.
    public static func order(current: Int, count: Int, ahead: Int, behind: Int,
                             visible: ClosedRange<Int>? = nil) -> [Int] {
        guard count > 0 else { return [] }
        let current = min(max(current, 0), count - 1)
        var order = [current]
        var seen: Set<Int> = [current]
        func add(_ page: Int) {
            guard page >= 0, page < count, seen.insert(page).inserted else { return }
            order.append(page)
        }
        if let visible {
            let pages = visible.clamped(to: 0...(count - 1))
            // Nearest first; of two equally near, the later page (reading on is likelier).
            let nearest = pages.sorted { a, b in
                let (da, db) = (abs(a - current), abs(b - current))
                return da != db ? da < db : a > b
            }
            nearest.forEach(add)
        }
        for step in stride(from: 1, through: max(ahead, 0), by: 1) { add(current + step) }
        for step in stride(from: 1, through: max(behind, 0), by: 1) { add(current - step) }
        return order
    }
}

/// A callback that several views take turns to own, such as the reader's "a page changed" hook
/// while one page view replaces another. Removing it only works for the owner that installed
/// it, so a view torn down after its replacement installed its own callback leaves that in place.
@MainActor
public final class OwnedCallback<Value> {
    private weak var owner: AnyObject?
    private var handler: ((Value) -> Void)?

    public init() {}

    /// Makes `owner` the callback's owner, replacing any earlier one.
    public func install(owner: AnyObject, _ handler: @escaping (Value) -> Void) {
        self.owner = owner
        self.handler = handler
    }

    /// Removes the callback if `owner` installed it; otherwise leaves it alone.
    public func remove(owner: AnyObject) {
        guard self.owner === owner else { return }
        self.owner = nil
        handler = nil
    }

    /// Whether a live owner's callback is installed.
    public var isInstalled: Bool { owner != nil && handler != nil }

    public func callAsFunction(_ value: Value) {
        guard owner != nil else { return }
        handler?(value)
    }
}

/// The text of the reader's page indicator: "3 / 24" for the third of 24 pages.
public enum PageIndicator {
    public static func text(index: Int, count: Int) -> String {
        guard count > 0 else { return "" }
        return "\(min(max(index, 0), count - 1) + 1) / \(count)"
    }
}

/// Zero-based ranges in reading order, independent of the physical left/right layout.
public enum PagePairing: Equatable, Sendable {
    case single, firstAlone, fromFirst

    fileprivate func first(_ index: Int) -> Int {
        guard index > 0, self != .single else { return index }
        return index - (index - (self == .firstAlone ? 1 : 0)) % 2
    }

    public func range(_ index: Int, count: Int) -> ClosedRange<Int> {
        guard self != .single, index >= 0, index < count,
              self != .firstAlone || index != 0 else { return index...index }
        let start = first(index)
        return start...min(start + 1, count - 1)
    }
}
