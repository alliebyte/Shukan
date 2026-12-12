// SPDX-License-Identifier: MPL-2.0

import Foundation
import Testing
@testable import ShukanBridge

@Suite("Reader modes and navigation")
struct ReaderModesTests {
    // MARK: - ReadingMode

    @Test("ReadingMode lists its four cases in order, right-to-left first")
    func readingModeAllCasesOrder() {
        #expect(ReadingMode.allCases == [.rightToLeft, .leftToRight, .vertical, .webtoon])
        #expect(ReadingMode.allCases.count == 4)
    }

    @Test("the default reading mode is right-to-left")
    func readingModeDefault() {
        #expect(ReadingMode.`default` == .rightToLeft)
    }

    @Test("every mode but webtoon is paged")
    func readingModeIsPaged() {
        #expect(ReadingMode.rightToLeft.isPaged)
        #expect(ReadingMode.leftToRight.isPaged)
        #expect(ReadingMode.vertical.isPaged)
        #expect(!ReadingMode.webtoon.isPaged)
    }

    @Test("only right-to-left reading runs the page slider right to left")
    func readingModeSliderIsRightToLeft() {
        #expect(ReadingMode.rightToLeft.sliderIsRightToLeft)
        #expect(!ReadingMode.leftToRight.sliderIsRightToLeft)
        #expect(!ReadingMode.vertical.sliderIsRightToLeft)
        #expect(!ReadingMode.webtoon.sliderIsRightToLeft)
    }

    @Test("reading mode raw values are the case names and round-trip, and unknown values are nil")
    func readingModeRawValuesRoundTrip() {
        #expect(ReadingMode.rightToLeft.rawValue == "rightToLeft")
        #expect(ReadingMode.leftToRight.rawValue == "leftToRight")
        #expect(ReadingMode.vertical.rawValue == "vertical")
        #expect(ReadingMode.webtoon.rawValue == "webtoon")
        for mode in ReadingMode.allCases {
            #expect(ReadingMode(rawValue: mode.rawValue) == mode)
        }
        #expect(ReadingMode(rawValue: "") == nil)
        #expect(ReadingMode(rawValue: "rtl") == nil)
        #expect(ReadingMode(rawValue: "right-to-left") == nil)
        #expect(ReadingMode(rawValue: "RightToLeft") == nil)
        #expect(ReadingMode(rawValue: "paged") == nil)
    }

    @Test("reading modes round-trip through Codable as their raw value")
    func readingModeCodableRoundTrip() throws {
        let encoder = JSONEncoder()
        let decoder = JSONDecoder()
        for mode in ReadingMode.allCases {
            let data = try encoder.encode(mode)
            #expect(String(data: data, encoding: .utf8) == "\"\(mode.rawValue)\"")
            #expect(try decoder.decode(ReadingMode.self, from: data) == mode)
            let rawData = Data("\"\(mode.rawValue)\"".utf8)
            #expect(try decoder.decode(ReadingMode.self, from: rawData) == mode)
        }
    }

    // MARK: - ReaderTapZone in the paged horizontal modes

    @Test("in right-to-left mode the left third goes to the next page, the right third back, and the middle opens the menu, at any height")
    func tapZonesRightToLeftMode() {
        // The y values vary to show the horizontal modes use columns only.
        let cases: [(x: Double, y: Double, expected: ReaderTapZone)] = [
            (0, 0, .next),
            (29, 45, .next),
            (29.5, 90, .next),
            (45, 0, .menu),
            (59, 45, .menu),
            (60, 90, .previous),
            (89, 0, .previous),
            (90, 45, .previous),
        ]
        for tap in cases {
            #expect(ReaderTapZone.zone(atX: tap.x, y: tap.y, width: 90, height: 90,
                                       mode: .rightToLeft) == tap.expected)
        }
    }

    @Test("in left-to-right mode the tap zones mirror right-to-left, at any height")
    func tapZonesLeftToRightMode() {
        let cases: [(x: Double, y: Double, expected: ReaderTapZone)] = [
            (0, 90, .previous),
            (29, 45, .previous),
            (29.5, 0, .previous),
            (45, 90, .menu),
            (59, 0, .menu),
            (60, 45, .next),
            (89, 90, .next),
            (90, 0, .next),
        ]
        for tap in cases {
            #expect(ReaderTapZone.zone(atX: tap.x, y: tap.y, width: 90, height: 90,
                                       mode: .leftToRight) == tap.expected)
        }
    }

    @Test("a tap exactly at a horizontal third falls in the zone to its right, in both horizontal modes")
    func tapZoneHorizontalBoundaries() {
        // Width 90: the thirds are at 30 and at 60 (= 90 - 30).
        #expect(ReaderTapZone.zone(atX: 30, y: 45, width: 90, height: 90, mode: .rightToLeft) == .menu)
        #expect(ReaderTapZone.zone(atX: 60, y: 45, width: 90, height: 90, mode: .rightToLeft) == .previous)
        #expect(ReaderTapZone.zone(atX: 30, y: 45, width: 90, height: 90, mode: .leftToRight) == .menu)
        #expect(ReaderTapZone.zone(atX: 60, y: 45, width: 90, height: 90, mode: .leftToRight) == .next)
        // Just either side of the exact boundaries.
        #expect(ReaderTapZone.zone(atX: 29, y: 45, width: 90, height: 90, mode: .rightToLeft) == .next)
        #expect(ReaderTapZone.zone(atX: 59, y: 45, width: 90, height: 90, mode: .rightToLeft) == .menu)
        #expect(ReaderTapZone.zone(atX: 29, y: 45, width: 90, height: 90, mode: .leftToRight) == .previous)
        #expect(ReaderTapZone.zone(atX: 59, y: 45, width: 90, height: 90, mode: .leftToRight) == .menu)
    }

    @Test("tap zone boundaries are exactly at width/3 and width - width/3 when the thirds are fractional")
    func tapZoneFractionalThirdBoundaries() {
        let width = 100.0
        let third = width / 3
        let lastThird = width - third
        #expect(ReaderTapZone.zone(atX: third, y: 50, width: width, height: 100, mode: .rightToLeft) == .menu)
        #expect(ReaderTapZone.zone(atX: lastThird, y: 50, width: width, height: 100, mode: .rightToLeft) == .previous)
        #expect(ReaderTapZone.zone(atX: third, y: 50, width: width, height: 100, mode: .leftToRight) == .menu)
        #expect(ReaderTapZone.zone(atX: lastThird, y: 50, width: width, height: 100, mode: .leftToRight) == .next)
        #expect(ReaderTapZone.zone(atX: third - 1, y: 50, width: width, height: 100, mode: .rightToLeft) == .next)
        #expect(ReaderTapZone.zone(atX: lastThird - 1, y: 50, width: width, height: 100, mode: .rightToLeft) == .menu)

        // The same exact boundaries along y in a vertical mode.
        let height = 100.0
        let yThird = height / 3
        let yLastThird = height - yThird
        // At height/3 the tap is in the middle row, so its column decides.
        #expect(ReaderTapZone.zone(atX: 0, y: yThird, width: 90, height: height, mode: .vertical) == .previous)
        #expect(ReaderTapZone.zone(atX: 45, y: yThird, width: 90, height: height, mode: .vertical) == .menu)
        #expect(ReaderTapZone.zone(atX: 89, y: yThird, width: 90, height: height, mode: .vertical) == .next)
        // At height - height/3 the tap is in the bottom row, so it always goes next.
        #expect(ReaderTapZone.zone(atX: 0, y: yLastThird, width: 90, height: height, mode: .vertical) == .next)
        #expect(ReaderTapZone.zone(atX: 45, y: yLastThird, width: 90, height: height, mode: .vertical) == .next)
        #expect(ReaderTapZone.zone(atX: 89, y: yLastThird, width: 90, height: height, mode: .vertical) == .next)
        // Just above each boundary.
        #expect(ReaderTapZone.zone(atX: 45, y: yThird - 1, width: 90, height: height, mode: .vertical) == .previous)
        #expect(ReaderTapZone.zone(atX: 45, y: yLastThird - 1, width: 90, height: height, mode: .vertical) == .menu)
    }

    // MARK: - ReaderTapZone in the vertical modes (L-shaped zones)

    /// Asserts the three-by-three grid for a vertical mode on a 90 by 90 page:
    /// the top row goes back and the bottom row goes forward whatever the column; the middle
    /// row goes back on the left, opens the menu in the centre, and goes forward on the right.
    private func expectLShapedZones(mode: ReadingMode) {
        let cases: [(x: Double, y: Double, expected: ReaderTapZone)] = [
            // Top row: previous at every column.
            (0, 0, .previous),
            (29, 0, .previous),
            (30, 29, .previous),
            (45, 0, .previous),
            (60, 29, .previous),
            (89, 0, .previous),
            (89, 29, .previous),
            // Middle row: left previous, centre menu, right next.
            (0, 30, .previous),
            (29, 45, .previous),
            (30, 45, .menu),
            (45, 45, .menu),
            (59, 45, .menu),
            (60, 45, .next),
            (89, 45, .next),
            (0, 59, .previous),
            (45, 59, .menu),
            (89, 59, .next),
            // Bottom row: next at every column.
            (0, 60, .next),
            (30, 60, .next),
            (45, 60, .next),
            (60, 89, .next),
            (89, 60, .next),
            (0, 90, .next),
            (45, 90, .next),
        ]
        for tap in cases {
            #expect(ReaderTapZone.zone(atX: tap.x, y: tap.y, width: 90, height: 90,
                                       mode: mode) == tap.expected)
        }
    }

    @Test("vertical mode uses L-shaped zones: top row back, bottom row forward, middle row split by column")
    func tapZonesVerticalMode() {
        expectLShapedZones(mode: .vertical)
    }

    @Test("webtoon mode uses the same L-shaped zones as vertical mode")
    func tapZonesWebtoonMode() {
        expectLShapedZones(mode: .webtoon)
    }

    @Test("in a vertical mode a tap exactly at a third boundary falls in the row or column below or to its right")
    func tapZoneVerticalBoundaries() {
        for mode in [ReadingMode.vertical, .webtoon] {
            // y exactly at height/3 is the middle row, not the top row.
            #expect(ReaderTapZone.zone(atX: 0, y: 30, width: 90, height: 90, mode: mode) == .previous)
            #expect(ReaderTapZone.zone(atX: 45, y: 30, width: 90, height: 90, mode: mode) == .menu)
            #expect(ReaderTapZone.zone(atX: 89, y: 30, width: 90, height: 90, mode: mode) == .next)
            // y exactly at height - height/3 is the bottom row.
            #expect(ReaderTapZone.zone(atX: 0, y: 60, width: 90, height: 90, mode: mode) == .next)
            #expect(ReaderTapZone.zone(atX: 45, y: 60, width: 90, height: 90, mode: mode) == .next)
            #expect(ReaderTapZone.zone(atX: 89, y: 60, width: 90, height: 90, mode: mode) == .next)
            // x exactly at width/3 or width - width/3 in the middle row.
            #expect(ReaderTapZone.zone(atX: 30, y: 45, width: 90, height: 90, mode: mode) == .menu)
            #expect(ReaderTapZone.zone(atX: 60, y: 45, width: 90, height: 90, mode: mode) == .next)
            // Just above the bottom boundary the middle row still applies.
            #expect(ReaderTapZone.zone(atX: 45, y: 59, width: 90, height: 90, mode: mode) == .menu)
        }
    }

    @Test("a zero, negative or NaN size and a non-finite tap position open the menu in every mode")
    func tapZoneDegenerateSizesAndCoordinates() {
        for mode in ReadingMode.allCases {
            #expect(ReaderTapZone.zone(atX: 10, y: 10, width: 0, height: 90, mode: mode) == .menu)
            #expect(ReaderTapZone.zone(atX: 10, y: 10, width: -90, height: 90, mode: mode) == .menu)
            #expect(ReaderTapZone.zone(atX: 10, y: 10, width: .nan, height: 90, mode: mode) == .menu)
            #expect(ReaderTapZone.zone(atX: .nan, y: 10, width: 90, height: 90, mode: mode) == .menu)
            #expect(ReaderTapZone.zone(atX: .infinity, y: 10, width: 90, height: 90, mode: mode) == .menu)
            #expect(ReaderTapZone.zone(atX: -.infinity, y: 10, width: 90, height: 90, mode: mode) == .menu)
        }
        // Height and y are only consulted in the vertical modes.
        for mode in [ReadingMode.vertical, .webtoon] {
            #expect(ReaderTapZone.zone(atX: 10, y: 10, width: 90, height: 0, mode: mode) == .menu)
            #expect(ReaderTapZone.zone(atX: 10, y: 10, width: 90, height: -90, mode: mode) == .menu)
            #expect(ReaderTapZone.zone(atX: 10, y: 10, width: 90, height: .nan, mode: mode) == .menu)
            #expect(ReaderTapZone.zone(atX: 10, y: .nan, width: 90, height: 90, mode: mode) == .menu)
            #expect(ReaderTapZone.zone(atX: 10, y: .infinity, width: 90, height: 90, mode: mode) == .menu)
            #expect(ReaderTapZone.zone(atX: 10, y: -.infinity, width: 90, height: 90, mode: mode) == .menu)
        }
    }

    // MARK: - ChapterNeighbours

    @Test("chapters are listed newest first, so next is one position up the list and previous one down")
    func chapterNeighboursInFiveChapterList() {
        #expect(ChapterNeighbours.position(.next, from: 0, count: 5) == nil)
        #expect(ChapterNeighbours.position(.next, from: 1, count: 5) == 0)
        #expect(ChapterNeighbours.position(.next, from: 2, count: 5) == 1)
        #expect(ChapterNeighbours.position(.next, from: 3, count: 5) == 2)
        #expect(ChapterNeighbours.position(.next, from: 4, count: 5) == 3)

        #expect(ChapterNeighbours.position(.previous, from: 0, count: 5) == 1)
        #expect(ChapterNeighbours.position(.previous, from: 1, count: 5) == 2)
        #expect(ChapterNeighbours.position(.previous, from: 2, count: 5) == 3)
        #expect(ChapterNeighbours.position(.previous, from: 3, count: 5) == 4)
        #expect(ChapterNeighbours.position(.previous, from: 4, count: 5) == nil)
    }

    @Test("a one-chapter list has no neighbours and a two-chapter list has one each way")
    func chapterNeighboursSingleAndTwoChapterLists() {
        #expect(ChapterNeighbours.position(.next, from: 0, count: 1) == nil)
        #expect(ChapterNeighbours.position(.previous, from: 0, count: 1) == nil)

        #expect(ChapterNeighbours.position(.next, from: 0, count: 2) == nil)
        #expect(ChapterNeighbours.position(.previous, from: 0, count: 2) == 1)
        #expect(ChapterNeighbours.position(.next, from: 1, count: 2) == 0)
        #expect(ChapterNeighbours.position(.previous, from: 1, count: 2) == nil)
    }

    @Test("an empty list, a negative count, and out-of-range positions have no neighbours")
    func chapterNeighboursOutOfRangeAndEmpty() {
        for direction in [ChapterDirection.next, .previous] {
            #expect(ChapterNeighbours.position(direction, from: 0, count: 0) == nil)
            #expect(ChapterNeighbours.position(direction, from: -1, count: 0) == nil)
            #expect(ChapterNeighbours.position(direction, from: 1, count: 0) == nil)
            #expect(ChapterNeighbours.position(direction, from: 0, count: -3) == nil)

            #expect(ChapterNeighbours.position(direction, from: -1, count: 5) == nil)
            #expect(ChapterNeighbours.position(direction, from: -100, count: 5) == nil)
            #expect(ChapterNeighbours.position(direction, from: 5, count: 5) == nil)
            #expect(ChapterNeighbours.position(direction, from: 99, count: 5) == nil)
        }
    }

    // MARK: - ReaderItem

    /// Walks forward from `start`, collecting items until `next` is nil. The bound
    /// keeps a cycling walk a failed equality instead of a hang.
    private func forwardWalk(from start: ReaderItem, pageCount: Int, hasNext: Bool) -> [ReaderItem] {
        var items: [ReaderItem] = []
        var current: ReaderItem? = start
        while let item = current, items.count < 100 {
            items.append(item)
            current = item.next(pageCount: pageCount, hasNext: hasNext)
        }
        return items
    }

    /// Walks backward from `start`, collecting items until `previous` is nil.
    private func backwardWalk(from start: ReaderItem, pageCount: Int, hasPrevious: Bool) -> [ReaderItem] {
        var items: [ReaderItem] = []
        var current: ReaderItem? = start
        while let item = current, items.count < 100 {
            items.append(item)
            current = item.previous(pageCount: pageCount, hasPrevious: hasPrevious)
        }
        return items
    }

    @Test("only a page item has a page index, and it is the index it was made with")
    func readerItemPageIndex() {
        #expect(ReaderItem.page(0).page == 0)
        #expect(ReaderItem.page(4).page == 4)
        #expect(ReaderItem.page(-1).page == -1)
        #expect(ReaderItem.chapter(.previous).page == nil)
        #expect(ReaderItem.chapter(.next).page == nil)
        #expect(ReaderItem.transition(.previous).page == nil)
        #expect(ReaderItem.transition(.next).page == nil)
    }

    @Test("with both neighbouring chapters, walking forward through five pages visits the previous chapter, its transition, every page, the next transition, then the next chapter")
    func readerItemForwardWalkFivePagesBothNeighbours() {
        let expected: [ReaderItem] = [
            .chapter(.previous),
            .transition(.previous),
            .page(0), .page(1), .page(2), .page(3), .page(4),
            .transition(.next),
            .chapter(.next),
        ]
        #expect(forwardWalk(from: .chapter(.previous), pageCount: 5, hasNext: true) == expected)
    }

    @Test("with both neighbouring chapters, walking backward through five pages is the forward walk in reverse")
    func readerItemBackwardWalkFivePagesBothNeighbours() {
        let expected: [ReaderItem] = [
            .chapter(.next),
            .transition(.next),
            .page(4), .page(3), .page(2), .page(1), .page(0),
            .transition(.previous),
            .chapter(.previous),
        ]
        #expect(backwardWalk(from: .chapter(.next), pageCount: 5, hasPrevious: true) == expected)
    }

    @Test("a one-page chapter with both neighbours walks chapter, transition, the page, transition, chapter, in both directions")
    func readerItemWalksOnePageBothNeighbours() {
        let forward: [ReaderItem] = [
            .chapter(.previous),
            .transition(.previous),
            .page(0),
            .transition(.next),
            .chapter(.next),
        ]
        #expect(forwardWalk(from: .chapter(.previous), pageCount: 1, hasNext: true) == forward)
        #expect(backwardWalk(from: .chapter(.next), pageCount: 1, hasPrevious: true) == Array(forward.reversed()))
    }

    @Test("one- and five-page walks include each neighbouring chapter exactly when there is one, and end at the transitions otherwise")
    func readerItemWalksEveryNeighbourCombination() {
        for pageCount in [1, 5] {
            for hasPrevious in [false, true] {
                for hasNext in [false, true] {
                    var expected: [ReaderItem] = []
                    if hasPrevious { expected.append(.chapter(.previous)) }
                    expected.append(.transition(.previous))
                    expected += (0..<pageCount).map { ReaderItem.page($0) }
                    expected.append(.transition(.next))
                    if hasNext { expected.append(.chapter(.next)) }

                    let forwardStart: ReaderItem = hasPrevious ? .chapter(.previous) : .transition(.previous)
                    let backwardStart: ReaderItem = hasNext ? .chapter(.next) : .transition(.next)
                    #expect(forwardWalk(from: forwardStart, pageCount: pageCount, hasNext: hasNext) == expected)
                    #expect(backwardWalk(from: backwardStart, pageCount: pageCount, hasPrevious: hasPrevious) == Array(expected.reversed()))
                }
            }
        }
    }

    @Test("the steps past either transition reach the neighbouring chapter only when there is one, and the chapter items are the ends")
    func readerItemStepsAtChapterEnds() {
        #expect(ReaderItem.transition(.previous).previous(pageCount: 5, hasPrevious: true) == .chapter(.previous))
        #expect(ReaderItem.transition(.previous).previous(pageCount: 5, hasPrevious: false) == nil)
        #expect(ReaderItem.transition(.next).next(pageCount: 5, hasNext: true) == .chapter(.next))
        #expect(ReaderItem.transition(.next).next(pageCount: 5, hasNext: false) == nil)

        #expect(ReaderItem.chapter(.previous).next(pageCount: 5, hasNext: true) == .transition(.previous))
        #expect(ReaderItem.chapter(.next).previous(pageCount: 5, hasPrevious: true) == .transition(.next))
        #expect(ReaderItem.chapter(.previous).previous(pageCount: 5, hasPrevious: true) == nil)
        #expect(ReaderItem.chapter(.next).next(pageCount: 5, hasNext: true) == nil)
    }

    @Test("an empty chapter has no next or previous item from any item, whatever the neighbour flags")
    func readerItemEmptyChapter() {
        let items: [ReaderItem] = [
            .chapter(.previous),
            .transition(.previous),
            .page(-1),
            .page(0),
            .page(9),
            .transition(.next),
            .chapter(.next),
        ]
        for item in items {
            for flag in [false, true] {
                #expect(item.next(pageCount: 0, hasNext: flag) == nil)
                #expect(item.previous(pageCount: 0, hasPrevious: flag) == nil)
                #expect(item.next(pageCount: -2, hasNext: flag) == nil)
                #expect(item.previous(pageCount: -2, hasPrevious: flag) == nil)
            }
        }
    }

    @Test("a page before the first steps to the first page and a page after the last steps back to the last page")
    func readerItemOutOfRangePagesClamp() {
        #expect(ReaderItem.page(-1).next(pageCount: 5, hasNext: true) == .page(0))
        #expect(ReaderItem.page(-1).next(pageCount: 5, hasNext: false) == .page(0))
        #expect(ReaderItem.page(9).previous(pageCount: 5, hasPrevious: true) == .page(4))
        #expect(ReaderItem.page(9).previous(pageCount: 5, hasPrevious: false) == .page(4))

        #expect(ReaderItem.page(-100).next(pageCount: 1, hasNext: true) == .page(0))
        #expect(ReaderItem.page(100).previous(pageCount: 1, hasPrevious: true) == .page(0))
        #expect(ReaderItem.page(5).previous(pageCount: 5, hasPrevious: true) == .page(4))
        #expect(ReaderItem.page(0).next(pageCount: 5, hasNext: true) == .page(1))
        #expect(ReaderItem.page(4).previous(pageCount: 5, hasPrevious: true) == .page(3))
    }

    @Test("order places the previous chapter first and the next chapter last, and strictly increases along every forward walk")
    func readerItemOrder() {
        #expect(ReaderItem.chapter(.previous).order(pageCount: 5) == -2)
        #expect(ReaderItem.transition(.previous).order(pageCount: 5) == -1)
        #expect(ReaderItem.page(0).order(pageCount: 5) == 0)
        #expect(ReaderItem.page(4).order(pageCount: 5) == 4)
        #expect(ReaderItem.transition(.next).order(pageCount: 5) == 5)
        #expect(ReaderItem.chapter(.next).order(pageCount: 5) == 6)

        let fiveBothNeighbours: [ReaderItem] = [
            .chapter(.previous), .transition(.previous),
            .page(0), .page(1), .page(2), .page(3), .page(4),
            .transition(.next), .chapter(.next),
        ]
        #expect(fiveBothNeighbours.map { $0.order(pageCount: 5) } == [-2, -1, 0, 1, 2, 3, 4, 5, 6])
        let oneBothNeighbours: [ReaderItem] = [
            .chapter(.previous), .transition(.previous), .page(0),
            .transition(.next), .chapter(.next),
        ]
        #expect(oneBothNeighbours.map { $0.order(pageCount: 1) } == [-2, -1, 0, 1, 2])

        for pageCount in [1, 5] {
            for hasPrevious in [false, true] {
                for hasNext in [false, true] {
                    let start: ReaderItem = hasPrevious ? .chapter(.previous) : .transition(.previous)
                    let walk = forwardWalk(from: start, pageCount: pageCount, hasNext: hasNext)
                    let orders = walk.map { $0.order(pageCount: pageCount) }
                    for (earlier, later) in zip(orders, orders.dropFirst()) {
                        #expect(earlier < later)
                    }
                }
            }
        }
    }
}
