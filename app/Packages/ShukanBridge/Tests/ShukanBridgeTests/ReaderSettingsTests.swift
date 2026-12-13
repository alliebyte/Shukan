// SPDX-License-Identifier: MPL-2.0

import Foundation
import Testing
import ShukanBridge

@Suite struct ReaderSettingsTests {
    @Test func factorySettings() {
        let settings = ReaderSettings()
        #expect(settings.mode == .rightToLeft)
        #expect(settings.background == .black)
        #expect(settings.tapNavigation && !settings.invertHorizontal)
        #expect(settings.pageNumber && !settings.keepAwake)
        #expect(settings.scaling == .screen)
        #expect(settings.padding == .none)
        #expect(settings.preload.rawValue == 4)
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

    @Test(arguments: ReadingMode.allCases)
    func tapActions(mode: ReadingMode) throws {
        var overrides = ReaderOverrides()
        overrides.mode = mode
        overrides.invertHorizontal = true
        let settings = ReaderSettings(series: try ReaderOverrides(data: overrides.encoded))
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
