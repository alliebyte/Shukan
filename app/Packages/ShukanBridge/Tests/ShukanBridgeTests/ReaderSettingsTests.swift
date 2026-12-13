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

    @Test func widePageIsLandscape() {
        #expect(PagePairing.isWidePage(width: 3200, height: 2300))
        #expect(!PagePairing.isWidePage(width: 1600, height: 2300))
        #expect(!PagePairing.isWidePage(width: 1000, height: 1000))
        #expect(!PagePairing.isWidePage(width: 0, height: 100))
        #expect(!PagePairing.isWidePage(width: 100, height: 0))
        #expect(!PagePairing.isWidePage(width: -5, height: -10))
    }

    @Test func widePagesStandAloneAndRePairWhatFollows() {
        // Pairing from the first page: the wide page 2 is its own spread, and the
        // portrait pages after it pair up (3–4, 5–6) instead of staying shifted by one.
        #expect(PagePairing.fromFirst.spreads(count: 7, widePages: [2]) ==
            [0...1, 2...2, 3...4, 5...6])
        // First page alone: page 1 is left alone by the wide page 2, then 3–4 pair up.
        #expect(PagePairing.firstAlone.spreads(count: 7, widePages: [2]) ==
            [0...0, 1...1, 2...2, 3...4, 5...6])
        // A wide page as the second half of a pair leaves the first half alone.
        #expect(PagePairing.fromFirst.spreads(count: 6, widePages: [3]) ==
            [0...1, 2...2, 3...3, 4...5])
        #expect(PagePairing.fromFirst.range(3, count: 6, widePages: [3]) == 3...3)
        #expect(PagePairing.fromFirst.range(2, count: 6, widePages: [3]) == 2...2)
        // Learning page 2 is wide regroups page 3: paired with 2 before, first of 3–4 after.
        #expect(PagePairing.fromFirst.range(3, count: 6) == 2...3)
        #expect(PagePairing.fromFirst.range(3, count: 6, widePages: [2]) == 3...4)
    }

    @Test func widePagesAtChapterEndsAndTogether() {
        // Wide first page, either pairing: alone, then pairs from page 1.
        #expect(PagePairing.fromFirst.spreads(count: 5, widePages: [0]) == [0...0, 1...2, 3...4])
        #expect(PagePairing.firstAlone.spreads(count: 5, widePages: [0]) == [0...0, 1...2, 3...4])
        // Wide page right after the alone cover.
        #expect(PagePairing.firstAlone.spreads(count: 6, widePages: [1]) ==
            [0...0, 1...1, 2...3, 4...5])
        // Consecutive wide pages each stand alone.
        #expect(PagePairing.firstAlone.spreads(count: 6, widePages: [1, 2]) ==
            [0...0, 1...1, 2...2, 3...4, 5...5])
        // Wide last page, either pairing.
        #expect(PagePairing.fromFirst.spreads(count: 5, widePages: [4]) == [0...1, 2...3, 4...4])
        #expect(PagePairing.firstAlone.spreads(count: 5, widePages: [4]) ==
            [0...0, 1...2, 3...3, 4...4])
        // A single-page chapter, wide or not.
        #expect(PagePairing.fromFirst.spreads(count: 1, widePages: [0]) == [0...0])
        #expect(PagePairing.firstAlone.spreads(count: 0, widePages: [0]).isEmpty)
    }

    @Test func widePagesDoNotAffectSinglePagesOrOutOfRange() {
        #expect(PagePairing.single.spreads(count: 4, widePages: [0, 2]) ==
            [0...0, 1...1, 2...2, 3...3])
        #expect(PagePairing.fromFirst.spreads(count: 3, widePages: [-1, 99]) == [0...1, 2...2])
        #expect(PagePairing.fromFirst.range(9, count: 5, widePages: [2]) == 9...9)
        #expect(PagePairing.fromFirst.range(-1, count: 5, widePages: [2]) == (-1)...(-1))
        #expect(PagePairing.fromFirst.range(0, count: 0, widePages: [0]) == 0...0)
        // With no wide pages known, grouping is the plain pairing.
        #expect(PagePairing.firstAlone.spreads(count: 5) == [0...0, 1...2, 3...4])
        #expect(PagePairing.fromFirst.spreads(count: 5) == [0...1, 2...3, 4...4])
    }

    @Test(arguments: [
        (count: 1, pairing: PagePairing.firstAlone, wide: Set<Int>([0])),
        (count: 5, pairing: PagePairing.fromFirst, wide: Set<Int>([0])),
        (count: 6, pairing: PagePairing.firstAlone, wide: Set<Int>([1, 2])),
        (count: 7, pairing: PagePairing.fromFirst, wide: Set<Int>([2])),
        (count: 7, pairing: PagePairing.firstAlone, wide: Set<Int>([2])),
        (count: 6, pairing: PagePairing.fromFirst, wide: Set<Int>([3])),
        (count: 5, pairing: PagePairing.firstAlone, wide: Set<Int>([4])),
        (count: 9, pairing: PagePairing.fromFirst, wide: Set<Int>([2, 5, 6])),
    ])
    func spreadTurnsWithWidePages(count: Int, pairing: PagePairing, wide: Set<Int>) {
        func turn(_ item: ReaderItem, _ forward: Bool) -> ReaderItem? {
            item.turn(forward: forward, pairing: pairing, pageCount: count, hasNext: true, hasPrevious: true,
                      widePages: wide)
        }
        let spreads = pairing.spreads(count: count, widePages: wide)
        // The spreads partition the chapter in reading order.
        #expect(spreads.flatMap { Array($0) } == Array(0..<count))
        let items: [ReaderItem] = [.chapter(.previous), .transition(.previous)] +
            spreads.map { ReaderItem.page($0.lowerBound) } + [.transition(.next), .chapter(.next)]
        for (a, b) in zip(items, items.dropFirst()) {
            #expect(turn(a, true) == b)
            #expect(turn(b, false) == a)
        }
        // Every page, shown where it is or at its spread's start, turns to its spread's
        // neighbours and groups back to the same start.
        for index in 0..<count {
            let range = pairing.range(index, count: count, widePages: wide)
            #expect(ReaderItem.page(index).spreadStart(pairing, widePages: wide, pageCount: count) == .page(range.lowerBound))
            #expect(turn(.page(index), true) == turn(.page(range.lowerBound), true))
            #expect(turn(.page(index), false) == turn(.page(range.lowerBound), false))
        }
    }

    @Test func jumpDuringSwipeDeferredOnlyForExternalMoves() {
        // Regrouping (or any update) re-requesting the position the swipe started from
        // must not discard the swipe, whether it completes or is cancelled.
        #expect(!SpreadSync.shouldDeferJump(requested: .page(4), swipeStart: .page(4)))
        #expect(!SpreadSync.shouldDeferJump(requested: .transition(.next), swipeStart: .transition(.next)))
        // The slider moving the model mid-swipe is deferred to the swipe's end.
        #expect(SpreadSync.shouldDeferJump(requested: .page(9), swipeStart: .page(4)))
        #expect(SpreadSync.shouldDeferJump(requested: .page(0), swipeStart: .transition(.previous)))
        // No recorded swipe start: nothing to defer against.
        #expect(!SpreadSync.shouldDeferJump(requested: .page(9), swipeStart: nil))
    }

    @Test func spreadSyncRebuildsStaleShapeAndDropsNeighbours() {
        // Shown pair 4–5, but page 4 is now known wide: same start, wrong shape. This is
        // also the completed-swipe case (the destination shown as the stale pair) and the
        // cancelled-swipe case (still on the starting pair).
        #expect(!SpreadSync.matchesShown(item: .page(4), shown: .page(4), shownIsSpread: true,
                                         pairing: .fromFirst, pageCount: 6, widePages: [4]))
        #expect(SpreadSync.action(position: .page(4), shown: .page(4), shownIsSpread: true,
                                  pairing: .fromFirst, pageCount: 6, widePages: [4]) == .rebuildShown)
        // Shown single page 4, but the grouping now pairs 4–5.
        #expect(SpreadSync.action(position: .page(4), shown: .page(4), shownIsSpread: false,
                                  pairing: .fromFirst, pageCount: 6, widePages: []) == .rebuildShown)
        // Regrouping moved the start: page 5 shown as the second of 4–5 is now solo.
        #expect(SpreadSync.action(position: .page(5), shown: .page(4), shownIsSpread: true,
                                  pairing: .fromFirst, pageCount: 6, widePages: [4]) == .rebuildShown)
        // Shape still right: keep the controller, just drop cached neighbours.
        #expect(SpreadSync.matchesShown(item: .page(4), shown: .page(4), shownIsSpread: true,
                                        pairing: .fromFirst, pageCount: 6, widePages: []))
        #expect(SpreadSync.action(position: .page(4), shown: .page(4), shownIsSpread: true,
                                  pairing: .fromFirst, pageCount: 6, widePages: []) == .dropNeighbours)
        #expect(SpreadSync.action(position: .page(4), shown: nil, shownIsSpread: false,
                                  pairing: .fromFirst, pageCount: 6, widePages: [4]) == .none)
    }

    @Test func spreadSyncOnTransitionDropsNeighboursAndTurnsFresh() {
        // The final spread 4–5 sits cached while the next-chapter transition is shown and
        // page 4 turns out wide: the revision must still drop the cached neighbours.
        #expect(SpreadSync.action(position: .transition(.next), shown: .transition(.next), shownIsSpread: false,
                                  pairing: .fromFirst, pageCount: 6, widePages: [4]) == .dropNeighbours)
        #expect(SpreadSync.action(position: .chapter(.next), shown: .chapter(.next), shownIsSpread: false,
                                  pairing: .fromFirst, pageCount: 6, widePages: [4]) == .dropNeighbours)
        #expect(SpreadSync.matchesShown(item: .transition(.next), shown: .transition(.next), shownIsSpread: false,
                                        pairing: .fromFirst, pageCount: 6, widePages: [4]))
        #expect(!SpreadSync.matchesShown(item: .transition(.next), shown: .transition(.previous), shownIsSpread: false,
                                         pairing: .fromFirst, pageCount: 6, widePages: [4]))
        // Turning back from the transition under the new grouping lands on page 5 alone,
        // not the stale 4–5 pair; back again is the wide page 4, then the 2–3 pair.
        func back(_ item: ReaderItem) -> ReaderItem? {
            item.turn(forward: false, pairing: .fromFirst, pageCount: 6, hasNext: true, hasPrevious: true,
                      widePages: [4])
        }
        #expect(back(.transition(.next)) == .page(5))
        #expect(back(.page(5)) == .page(4))
        #expect(back(.page(4)) == .page(2))
    }

    @Test func simultaneousChapterAndSpreadUpdatesOnCancelledTransitionSwipe() {
        // On a transition screen, a swipe starts and both chaptersRevision and spreadsRevision
        // advance before the swipe is cancelled.
        let transition = ReaderItem.transition(.next)
        #expect(!SpreadSync.shouldDeferJump(requested: transition, swipeStart: transition))
        // Flushing spread sync drops stale cached neighbours without replacing the transition
        // controller, so the pending chaptersRevision must stay unconsumed for chapter sync.
        let action = SpreadSync.action(position: transition, shown: transition, shownIsSpread: false,
                                       pairing: .fromFirst, pageCount: 6, widePages: [4])
        #expect(action == .dropNeighbours)
        // After spread sync drops neighbours and chapter sync refreshes the transition, turning
        // back lands on the regrouped final page.
        #expect(transition.turn(forward: false, pairing: .fromFirst, pageCount: 6,
                                hasNext: true, hasPrevious: true, widePages: [4]) == .page(5))
    }

    @Test(arguments: [PagePairing.single, .firstAlone, .fromFirst])
    func rangeMatchesSpreadsExhaustively(pairing: PagePairing) {
        let count = 7
        for mask in 0..<(1 << count) {
            var wide: Set<Int> = []
            for bit in 0..<count where (mask & (1 << bit)) != 0 {
                wide.insert(bit)
            }
            // Also include out-of-range indices to ensure they are ignored.
            wide.insert(-2)
            wide.insert(count + 3)
            let spreads = pairing.spreads(count: count, widePages: wide)
            for page in 0..<count {
                let expected = spreads.first { $0.contains(page) }
                #expect(pairing.range(page, count: count, widePages: wide) == expected)
            }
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
