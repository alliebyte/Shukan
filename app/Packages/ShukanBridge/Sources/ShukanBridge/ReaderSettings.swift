// SPDX-License-Identifier: MPL-2.0

import Foundation

public enum ReaderBackground: String, Codable, CaseIterable, Sendable {
    case black, darkGray, white
}

public enum PageScaling: String, Codable, CaseIterable, Sendable {
    case screen, width, height
}

public enum StripPadding: Int, Codable, CaseIterable, Sendable {
    case none = 0, narrow = 8, wide = 24
}

public enum PageLayout: String, Codable, CaseIterable, Sendable {
    case single, landscape, dual
}

public enum ReaderPreload: Int, Codable, CaseIterable, Sendable {
    case minimal = 1, standard = 4
}

/// Each level stores only explicit choices. An explicit false or factory value still wins.
public struct ReaderOverrides: Codable, Equatable, Sendable {
    public var mode: ReadingMode?
    public var background: ReaderBackground?
    public var tapNavigation: Bool?
    public var invertHorizontal: Bool?
    public var pageNumber: Bool?
    public var keepAwake: Bool?
    public var pageLayout: PageLayout?
    public var firstPageAlone: Bool?
    public var scaling: PageScaling?
    public var padding: StripPadding?
    public var preload: ReaderPreload?

    public init() {}

    public var encoded: Data { get throws { try JSONEncoder().encode(self) } }

    /// Ignore unknown or malformed fields individually so an older client keeps valid choices.
    public init(data: Data) {
        self = (try? JSONDecoder().decode(Self.self, from: data)) ?? Self()
    }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        mode = try? fields.decode(ReadingMode.self, forKey: .mode)
        background = try? fields.decode(ReaderBackground.self, forKey: .background)
        tapNavigation = try? fields.decode(Bool.self, forKey: .tapNavigation)
        invertHorizontal = try? fields.decode(Bool.self, forKey: .invertHorizontal)
        pageNumber = try? fields.decode(Bool.self, forKey: .pageNumber)
        keepAwake = try? fields.decode(Bool.self, forKey: .keepAwake)
        pageLayout = try? fields.decode(PageLayout.self, forKey: .pageLayout)
        firstPageAlone = try? fields.decode(Bool.self, forKey: .firstPageAlone)
        scaling = try? fields.decode(PageScaling.self, forKey: .scaling)
        padding = try? fields.decode(StripPadding.self, forKey: .padding)
        preload = try? fields.decode(ReaderPreload.self, forKey: .preload)
    }
}

public struct ReaderSettings: Equatable, Sendable {
    public let mode: ReadingMode
    public let background: ReaderBackground
    public let tapNavigation: Bool
    public let invertHorizontal: Bool
    public let pageNumber: Bool
    public let keepAwake: Bool
    public let pageLayout: PageLayout
    public let firstPageAlone: Bool
    public let scaling: PageScaling
    public let padding: StripPadding
    public let preload: ReaderPreload

    public init(global: ReaderOverrides = .init(), source: ReaderOverrides = .init(),
                series: ReaderOverrides = .init()) {
        func value<T>(_ key: KeyPath<ReaderOverrides, T?>, _ fallback: T) -> T {
            series[keyPath: key] ?? source[keyPath: key] ?? global[keyPath: key] ?? fallback
        }
        mode = value(\.mode, .default)
        background = value(\.background, .black)
        tapNavigation = value(\.tapNavigation, false)
        invertHorizontal = value(\.invertHorizontal, false)
        pageNumber = value(\.pageNumber, true)
        keepAwake = value(\.keepAwake, false)
        pageLayout = value(\.pageLayout, .landscape)
        firstPageAlone = value(\.firstPageAlone, true)
        scaling = value(\.scaling, .screen)
        padding = value(\.padding, .none)
        preload = value(\.preload, .standard)
    }

    public func usesSpreads(landscape: Bool) -> Bool {
        guard mode == .rightToLeft || mode == .leftToRight else { return false }
        return pageLayout == .dual || (landscape && pageLayout == .landscape)
    }

    public func action(for zone: ReaderTapZone) -> ReaderTapZone {
        guard tapNavigation else { return .menu }
        guard invertHorizontal, mode == .leftToRight || mode == .rightToLeft else { return zone }
        switch zone {
        case .menu: return .menu
        case .next: return .previous
        case .previous: return .next
        }
    }
}
