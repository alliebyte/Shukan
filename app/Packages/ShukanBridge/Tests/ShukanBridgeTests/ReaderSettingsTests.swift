// SPDX-License-Identifier: MPL-2.0

import Foundation
import Testing
import ShukanBridge

@Suite struct ReaderSettingsTests {
    @Test func factorySettings() {
        let settings = ReaderSettings()
        #expect(settings.mode == .rightToLeft)
        #expect(settings.background == .black)
        #expect(!settings.tapNavigation && !settings.invertHorizontal)
        #expect(settings.pageNumber && !settings.keepAwake)
        #expect(settings.scaling == .screen)
        #expect(settings.padding == .none)
        #expect(settings.preload.rawValue == 4)
    }

    @Test func landscapePairing() throws {
        var source = ReaderOverrides()
        source.pageLayout = .single
        source.firstPageAlone = false
        #expect(!ReaderSettings(source: try ReaderOverrides(data: source.encoded)).usesSpreads(landscape: true))
        var series = ReaderOverrides()
        series.pageLayout = .landscape
        for mode in ReadingMode.allCases {
            series.mode = mode
            let settings = ReaderSettings(source: source, series: series)
            #expect(!settings.usesSpreads(landscape: false))
            #expect(settings.usesSpreads(landscape: true) == (mode == .leftToRight || mode == .rightToLeft))
        }
        #expect(ReaderSettings().usesSpreads(landscape: true))
        #expect(ReaderSettings().firstPageAlone)
        series.mode = .rightToLeft
        series.pageLayout = .dual
        #expect(ReaderSettings(series: series).usesSpreads(landscape: false))
        #expect(!ReaderSettings(source: source, series: series).firstPageAlone)
    }

    @Test(arguments: [1, 2, 3, 4, 5, 20], [PagePairing.firstAlone, .fromFirst, .single])
    func spreadTurns(count: Int, pairing: PagePairing) {
        func turn(_ item: ReaderItem, _ forward: Bool) -> ReaderItem? {
            item.turn(forward: forward, pairing: pairing, pageCount: count, hasNext: true, hasPrevious: true)
        }
        let items: [ReaderItem] = [.chapter(.previous), .transition(.previous)] +
            (0..<count).filter { pairing == .single || $0 == 0 || $0 % 2 == (pairing == .firstAlone ? 1 : 0) }
                .map(ReaderItem.page) + [.transition(.next), .chapter(.next)]
        for (a, b) in zip(items, items.dropFirst()) {
            #expect(turn(a, true) == b)
            #expect(turn(b, false) == a)
        }
        for i in 0..<count where !items.contains(.page(i)) {
            #expect(turn(.page(i), true) == turn(.page(i - 1), true))
            #expect(turn(.page(i), false) == turn(.page(i - 1), false))
        }
    }

    @Test func eachFieldInheritsIndependently() throws {
        var global = ReaderOverrides()
        global.mode = .leftToRight
        global.background = .white
        global.tapNavigation = false
        global.invertHorizontal = true
        global.pageNumber = false
        global.keepAwake = true
        global.scaling = .height
        global.padding = .wide
        global.preload = .minimal
        #expect(try ReaderOverrides(data: global.encoded) == global)
        var source = ReaderOverrides()
        source.mode = .webtoon
        source.tapNavigation = true
        source.background = .darkGray
        source.scaling = .width
        source.padding = .narrow
        var series = ReaderOverrides()
        series.mode = .rightToLeft
        series.keepAwake = false
        series.padding = StripPadding.none
        series.preload = .standard
        func resolve() -> ReaderSettings { ReaderSettings(global: global, source: source, series: series) }
        let result = resolve()
        #expect(result.mode == .rightToLeft)
        #expect(result.background == .darkGray)
        #expect(result.tapNavigation && result.invertHorizontal)
        #expect(!result.pageNumber && !result.keepAwake)
        #expect(result.scaling == .width)
        #expect(result.padding == .none)
        #expect(result.preload == .standard)
        series.mode = nil
        #expect(resolve().mode == .webtoon)
        #expect(!resolve().keepAwake)
        series = .init()
        #expect(resolve().keepAwake)
        source = .init()
        #expect(resolve() == ReaderSettings(global: global))
    }

    @Test func sparseAndFutureData() throws {
        let raw = Data(#"{"mode":"future","pageNumber":false,"new":42,"padding":999,"background":"white"}"#.utf8)
        var expected = ReaderOverrides()
        expected.pageNumber = false
        expected.background = .white
        #expect(ReaderOverrides(data: raw) == expected)
        #expect(try ReaderOverrides(data: expected.encoded) == expected)
        #expect(ReaderOverrides(data: Data()) == ReaderOverrides())
        #expect(ReaderOverrides(data: Data("null".utf8)) == ReaderOverrides())
    }

    @Test func tapNavigationOffByDefault() {
        let settings = ReaderSettings()
        #expect(!settings.tapNavigation)
        for zone in [ReaderTapZone.menu, .previous, .next] {
            #expect(settings.action(for: zone) == .menu)
        }
        var overrides = ReaderOverrides()
        overrides.tapNavigation = true
        let enabled = ReaderSettings(series: overrides)
        #expect(enabled.tapNavigation)
        #expect(enabled.action(for: .next) == .next)
        #expect(enabled.action(for: .previous) == .previous)
        overrides.tapNavigation = false
        #expect(!ReaderSettings(series: overrides).tapNavigation)
        for zone in [ReaderTapZone.menu, .previous, .next] {
            #expect(ReaderSettings(series: overrides).action(for: zone) == .menu)
        }
    }

    @Test(arguments: ReadingMode.allCases)
    func tapActions(mode: ReadingMode) {
        var overrides = ReaderOverrides()
        overrides.mode = mode
        overrides.tapNavigation = true
        overrides.invertHorizontal = true
        let settings = ReaderSettings(series: overrides)
        let horizontal = mode == .leftToRight || mode == .rightToLeft
        #expect(settings.action(for: .next) == (horizontal ? .previous : .next))
        #expect(settings.action(for: .previous) == (horizontal ? .next : .previous))
        #expect(settings.action(for: .menu) == .menu)
        overrides.tapNavigation = false
        for zone in [ReaderTapZone.menu, .previous, .next] {
            #expect(ReaderSettings(series: overrides).action(for: zone) == .menu)
        }
    }
}
