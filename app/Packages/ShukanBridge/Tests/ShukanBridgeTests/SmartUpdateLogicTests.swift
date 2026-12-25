// SPDX-License-Identifier: MPL-2.0

import Foundation
import Testing
@testable import ShukanBridge

@Suite("M14 Smart Updates logic")
struct SmartUpdateLogicTests {
    private static let day: TimeInterval = 86_400

    private static func makeDate(year: Int, month: Int, day: Int, hour: Int = 12) -> Date {
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        components.hour = hour
        components.timeZone = TimeZone(secondsFromGMT: 0)
        return FetchInterval.utcCalendar.date(from: components)!
    }

    private static func chapter(_ url: String, daysAgo: Int, from now: Date) -> Chapter {
        let uploadDate = now.addingTimeInterval(-Double(daysAgo) * day)
        return Chapter(url: url, name: "Chapter \(url)", dateUpload: Int64(uploadDate.timeIntervalSince1970 * 1000))
    }

    // MARK: - FetchInterval

    @Test("FetchInterval computes weekly cadence and schedules next update from latest release")
    func fetchIntervalWeekly() {
        let now = Self.makeDate(year: 2026, month: 6, day: 15)
        let chapters = [
            Self.chapter("/c/4", daysAgo: 2, from: now),
            Self.chapter("/c/3", daysAgo: 9, from: now),
            Self.chapter("/c/2", daysAgo: 16, from: now),
            Self.chapter("/c/1", daysAgo: 23, from: now),
        ]

        let result = FetchInterval.calculate(chapters: chapters, now: now)
        #expect(result.intervalDays == 7)
        // Latest release was 2 days ago, so next expected update is 5 days from now.
        let expectedNext = now.addingTimeInterval(5 * Self.day)
        #expect(abs(result.nextUpdate.timeIntervalSince(expectedNext)) < 1)
    }

    @Test("FetchInterval collapses same-day batch uploads and resists hiatus outliers via median")
    func fetchIntervalBatchAndHiatusOutlier() {
        let now = Self.makeDate(year: 2026, month: 6, day: 20)
        // Weekly releases on daysAgo 1, 8, 15, then a 90-day hiatus, then 105, 112.
        // Plus batch uploads on the same day (daysAgo 1 and 8).
        let chapters = [
            Self.chapter("/c/7", daysAgo: 1, from: now),
            Self.chapter("/c/6", daysAgo: 1, from: now),
            Self.chapter("/c/5", daysAgo: 8, from: now),
            Self.chapter("/c/4", daysAgo: 8, from: now),
            Self.chapter("/c/3", daysAgo: 15, from: now),
            Self.chapter("/c/2", daysAgo: 105, from: now),
            Self.chapter("/c/1", daysAgo: 112, from: now),
        ]

        let result = FetchInterval.calculate(chapters: chapters, now: now)
        #expect(result.intervalDays == 7)
    }

    @Test("FetchInterval clamps interval to configured min and max bounds")
    func fetchIntervalClamping() {
        let now = Self.makeDate(year: 2026, month: 6, day: 20)
        let bimonthly = [
            Self.chapter("/c/3", daysAgo: 5, from: now),
            Self.chapter("/c/2", daysAgo: 65, from: now),
            Self.chapter("/c/1", daysAgo: 125, from: now),
        ]
        let slow = FetchInterval.calculate(chapters: bimonthly, now: now)
        #expect(slow.intervalDays == 30)

        let daily = [
            Self.chapter("/c/3", daysAgo: 0, from: now),
            Self.chapter("/c/2", daysAgo: 1, from: now),
            Self.chapter("/c/1", daysAgo: 2, from: now),
        ]
        let fast = FetchInterval.calculate(chapters: daily, now: now)
        #expect(fast.intervalDays == 1)
    }

    @Test("FetchInterval falls back to default interval when upload dates are missing or single-day")
    func fetchIntervalFallbackWithoutDates() {
        let now = Self.makeDate(year: 2026, month: 6, day: 20)
        let undated = [
            Chapter(url: "/c/2", name: "Ch 2", dateUpload: 0),
            Chapter(url: "/c/1", name: "Ch 1", dateUpload: 0),
        ]
        let result = FetchInterval.calculate(chapters: undated, now: now)
        #expect(result.intervalDays == FetchIntervalConfig.default.defaultDays)
        #expect(abs(result.nextUpdate.timeIntervalSince(now.addingTimeInterval(7 * Self.day))) < 1)

        let singleDay = [Self.chapter("/c/1", daysAgo: 3, from: now)]
        let singleResult = FetchInterval.calculate(chapters: singleDay, now: now)
        #expect(singleResult.intervalDays == FetchIntervalConfig.default.defaultDays)
        #expect(abs(singleResult.nextUpdate.timeIntervalSince(now.addingTimeInterval(4 * Self.day))) < 1)
    }

    @Test("FetchInterval uses overdue retry window when expected release date already passed")
    func fetchIntervalOverdueSeries() {
        let now = Self.makeDate(year: 2026, month: 6, day: 20)
        // Weekly series whose latest release was 12 days ago (overdue by 5 days).
        let overdue = [
            Self.chapter("/c/3", daysAgo: 12, from: now),
            Self.chapter("/c/2", daysAgo: 19, from: now),
            Self.chapter("/c/1", daysAgo: 26, from: now),
        ]
        let result = FetchInterval.calculate(chapters: overdue, now: now)
        #expect(result.intervalDays == 7)
        let expectedRetry = now.addingTimeInterval(1 * Self.day)
        #expect(abs(result.nextUpdate.timeIntervalSince(expectedRetry)) < 1)
    }

    @Test("FetchInterval ignores bogus far-future upload dates")
    func fetchIntervalIgnoresFarFutureDates() {
        let now = Self.makeDate(year: 2026, month: 6, day: 20)
        let future = Chapter(
            url: "/c/future",
            name: "Bad Date",
            dateUpload: Int64(now.addingTimeInterval(365 * Self.day).timeIntervalSince1970 * 1000)
        )
        let valid1 = Self.chapter("/c/2", daysAgo: 2, from: now)
        let valid2 = Self.chapter("/c/1", daysAgo: 9, from: now)

        let result = FetchInterval.calculate(chapters: [future, valid1, valid2], now: now)
        #expect(result.intervalDays == 7)
        let expectedNext = now.addingTimeInterval(5 * Self.day)
        #expect(abs(result.nextUpdate.timeIntervalSince(expectedNext)) < 1)
    }

    @Test("FetchInterval preserves established cadence with short retry on transient empty chapter list and keeps unbaselined empty series due")
    func fetchIntervalPreservesCadenceOnEmpty() {
        let now = Self.makeDate(year: 2026, month: 6, day: 20)
        let established = FetchInterval.calculate(chapters: [], previousIntervalDays: 2, now: now)
        #expect(established.intervalDays == 2)
        let expectedRetry = now.addingTimeInterval(1 * Self.day)
        #expect(abs(established.nextUpdate.timeIntervalSince(expectedRetry)) < 1)

        let unbaselined = FetchInterval.calculate(chapters: [], previousIntervalDays: 0, now: now)
        #expect(unbaselined.intervalDays == 0)
        #expect(abs(unbaselined.nextUpdate.timeIntervalSince(now)) < 1)
    }

    // MARK: - SmartUpdatePlanner

    @Test("SmartUpdatePlanner evaluates all skip filters and respects showAdult")
    func plannerSkipFilters() {
        let now = Self.makeDate(year: 2026, month: 6, day: 20)
        let future = now.addingTimeInterval(3 * Self.day)
        let past = now.addingTimeInterval(-1 * Self.day)

        let strict = SmartUpdateSettings(
            skipCompleted: true,
            skipWithUnread: true,
            skipNotStarted: true,
            useFetchInterval: true
        )

        let adult = UpdateCandidate(id: UUID(), sourceID: "s1", packageName: "p1", seriesURL: "/a", title: "Adult", isAdult: true, isStarted: true)
        #expect(SmartUpdatePlanner.evaluate(adult, settings: strict, showAdult: false, now: now) == .skipped(.adultHidden))
        #expect(SmartUpdatePlanner.evaluate(adult, settings: strict, showAdult: true, now: now) == .eligible)

        let completed = UpdateCandidate(id: UUID(), sourceID: "s1", packageName: "p1", seriesURL: "/c", title: "Done", status: .completed, isStarted: true)
        let finished = UpdateCandidate(id: UUID(), sourceID: "s1", packageName: "p1", seriesURL: "/f", title: "PubDone", status: .publishingFinished, isStarted: true)
        #expect(SmartUpdatePlanner.evaluate(completed, settings: strict, showAdult: false, now: now) == .skipped(.completed))
        #expect(SmartUpdatePlanner.evaluate(finished, settings: strict, showAdult: false, now: now) == .skipped(.completed))

        let once = UpdateCandidate(id: UUID(), sourceID: "s1", packageName: "p1", seriesURL: "/o", title: "OneShot", updateStrategy: .onlyFetchOnce, hasKnownChapters: true, isStarted: true)
        #expect(SmartUpdatePlanner.evaluate(once, settings: strict, showAdult: false, now: now) == .skipped(.onlyFetchOnce))

        let notStarted = UpdateCandidate(id: UUID(), sourceID: "s1", packageName: "p1", seriesURL: "/n", title: "New", status: .ongoing, isStarted: false)
        #expect(SmartUpdatePlanner.evaluate(notStarted, settings: strict, showAdult: false, now: now) == .skipped(.notStarted))

        let unread = UpdateCandidate(id: UUID(), sourceID: "s1", packageName: "p1", seriesURL: "/u", title: "Unread", status: .ongoing, hasUnreadChapters: true, isStarted: true)
        #expect(SmartUpdatePlanner.evaluate(unread, settings: strict, showAdult: false, now: now) == .skipped(.hasUnread))

        let waiting = UpdateCandidate(id: UUID(), sourceID: "s1", packageName: "p1", seriesURL: "/w", title: "Waiting", status: .ongoing, isStarted: true, fetchIntervalDays: 7, nextUpdate: future)
        #expect(SmartUpdatePlanner.evaluate(waiting, settings: strict, showAdult: false, now: now) == .skipped(.outsideReleaseWindow))

        let due = UpdateCandidate(id: UUID(), sourceID: "s1", packageName: "p1", seriesURL: "/d", title: "Due", status: .ongoing, isStarted: true, fetchIntervalDays: 7, nextUpdate: past)
        #expect(SmartUpdatePlanner.evaluate(due, settings: strict, showAdult: false, now: now) == .eligible)

        // Never-computed fetchInterval (0) is eligible even if useFetchInterval is enabled.
        let uncomputed = UpdateCandidate(id: UUID(), sourceID: "s1", packageName: "p1", seriesURL: "/x", title: "FirstTime", status: .ongoing, isStarted: true, fetchIntervalDays: 0, nextUpdate: future)
        #expect(SmartUpdatePlanner.evaluate(uncomputed, settings: strict, showAdult: false, now: now) == .eligible)
    }

    @Test("SmartUpdatePlanner groups eligible candidates by source in stable order")
    func plannerGroupsBySource() {
        let now = Self.makeDate(year: 2026, month: 6, day: 20)
        let settings = SmartUpdateSettings(skipCompleted: true, skipWithUnread: false, skipNotStarted: false, useFetchInterval: true)
        let a = UpdateCandidate(id: UUID(), sourceID: "s1", packageName: "p1", seriesURL: "/1", title: "A", status: .ongoing)
        let b = UpdateCandidate(id: UUID(), sourceID: "s2", packageName: "p2", seriesURL: "/2", title: "B", status: .ongoing)
        let c = UpdateCandidate(id: UUID(), sourceID: "s1", packageName: "p1", seriesURL: "/3", title: "C", status: .ongoing)
        let d = UpdateCandidate(id: UUID(), sourceID: "s2", packageName: "p2", seriesURL: "/4", title: "D", status: .completed)

        let plan = SmartUpdatePlanner.plan([a, b, c, d], settings: settings, showAdult: false, now: now)
        #expect(plan.totalEligible == 3)
        #expect(plan.totalSkipped == 1)
        #expect(plan.eligibleBySource.count == 2)
        #expect(plan.eligibleBySource[0].sourceID == "s1")
        #expect(plan.eligibleBySource[0].items == [a, c])
        #expect(plan.eligibleBySource[1].sourceID == "s2")
        #expect(plan.eligibleBySource[1].items == [b])
        #expect(plan.skipped[0].candidate == d)
        #expect(plan.skipped[0].reason == .completed)
    }

    @Test("shouldAutoRefresh throttles rapid relaunches")
    func autoRefreshThrottle() {
        let now = Self.makeDate(year: 2026, month: 6, day: 20, hour: 12)
        #expect(SmartUpdatePlanner.shouldAutoRefresh(lastChecked: nil, now: now, minimumInterval: 3600))
        #expect(!SmartUpdatePlanner.shouldAutoRefresh(lastChecked: now.addingTimeInterval(-1800), now: now, minimumInterval: 3600))
        #expect(SmartUpdatePlanner.shouldAutoRefresh(lastChecked: now.addingTimeInterval(-3600), now: now, minimumInterval: 3600))
        #expect(SmartUpdatePlanner.shouldAutoRefresh(lastChecked: now.addingTimeInterval(-7200), now: now, minimumInterval: 3600))
    }

    /// The device's clock was ahead for a while, as some games invite.
    @Test("Checks made while the clock was ahead do not stop later ones")
    func clockSetBack() {
        let now = Self.makeDate(year: 2026, month: 6, day: 20, hour: 12)
        let ahead = Self.makeDate(year: 2027, month: 6, day: 20, hour: 12)
        #expect(SmartUpdatePlanner.shouldAutoRefresh(lastChecked: ahead, now: now, minimumInterval: 3600))

        func decision(_ schedule: FetchIntervalResult) -> SmartUpdateDecision {
            SmartUpdatePlanner.evaluate(
                UpdateCandidate(id: UUID(), sourceID: "1", packageName: "p", seriesURL: "/a", title: "A",
                                fetchIntervalDays: schedule.intervalDays, nextUpdate: schedule.nextUpdate),
                settings: SmartUpdateSettings(), showAdult: false, now: now)
        }
        #expect(decision(FetchInterval.calculate(chapters: [Chapter(url: "/1", name: "1")], now: ahead)) == .eligible)
        let monthly = [Chapter(url: "/2", name: "2", dateUpload: Int64(now.timeIntervalSince1970 * 1000)),
                       Chapter(url: "/1", name: "1", dateUpload: Int64((now.timeIntervalSince1970 - 40 * 86_400) * 1000))]
        #expect(decision(FetchInterval.calculate(chapters: monthly, now: now)) == .skipped(.outsideReleaseWindow))
    }

    // MARK: - ChapterDiff

    @Test("ChapterDiff establishes baseline without flooding and detects genuinely new chapters")
    func chapterDiffBaselineAndNewChapters() {
        let ch1 = Chapter(url: "/c/1", name: "Ch 1")
        let ch2 = Chapter(url: "/c/2", name: "Ch 2")
        let ch3 = Chapter(url: "/c/3", name: "Ch 3")
        let ch4 = Chapter(url: "/c/4", name: "Ch 4")

        // Empty baseline does not lock in empty list.
        let emptyBaseline = ChapterDiff.diff(previousURLs: nil, fetched: [])
        #expect(emptyBaseline.isBaseline)
        #expect(emptyBaseline.newChapters.isEmpty)
        #expect(emptyBaseline.knownChapterURLs == nil)

        // First real fetch establishes baseline with 0 new chapters (also when legacy persisted list is empty).
        let legacyEmpty = ChapterDiff.diff(previousURLs: [], fetched: [ch2, ch1])
        #expect(legacyEmpty.isBaseline)
        #expect(legacyEmpty.newChapters.isEmpty)
        #expect(legacyEmpty.knownChapterURLs == ["/c/2", "/c/1"])

        let baseline = ChapterDiff.diff(previousURLs: nil, fetched: [ch2, ch1])
        #expect(baseline.isBaseline)
        #expect(baseline.newChapters.isEmpty)
        #expect(baseline.knownChapterURLs == ["/c/2", "/c/1"])

        // Subsequent fetch with two new chapters (plus a duplicate URL from a quirky extension).
        let diff = ChapterDiff.diff(
            previousURLs: baseline.knownChapterURLs,
            seenURLs: baseline.seenChapterURLs,
            fetched: [ch4, ch3, ch3, ch2, ch1]
        )
        #expect(!diff.isBaseline)
        #expect(diff.newChapters == [ch4, ch3])
        #expect(diff.knownChapterURLs == ["/c/4", "/c/3", "/c/3", "/c/2", "/c/1"])
        #expect(diff.seenChapterURLs == ["/c/2", "/c/1", "/c/4", "/c/3"])

        // If a chapter temporarily disappears and later returns, latest list updates for unread counts
        // while cumulative history prevents rediscovering the returning chapter as new.
        let dropped = ChapterDiff.diff(
            previousURLs: diff.knownChapterURLs,
            seenURLs: diff.seenChapterURLs,
            fetched: [ch3, ch2, ch1]
        )
        #expect(dropped.newChapters.isEmpty)
        #expect(dropped.knownChapterURLs == ["/c/3", "/c/2", "/c/1"])
        #expect(dropped.seenChapterURLs == ["/c/2", "/c/1", "/c/4", "/c/3"])

        let returned = ChapterDiff.diff(
            previousURLs: dropped.knownChapterURLs,
            seenURLs: dropped.seenChapterURLs,
            fetched: [ch4, ch3, ch2, ch1]
        )
        #expect(returned.newChapters.isEmpty)
        #expect(returned.knownChapterURLs == ["/c/4", "/c/3", "/c/2", "/c/1"])

        // Transient empty fetch preserves previously known and seen URLs.
        let transientEmpty = ChapterDiff.diff(
            previousURLs: baseline.knownChapterURLs,
            seenURLs: baseline.seenChapterURLs,
            fetched: []
        )
        #expect(!transientEmpty.isBaseline)
        #expect(transientEmpty.newChapters.isEmpty)
        #expect(transientEmpty.knownChapterURLs == ["/c/2", "/c/1"])
        #expect(transientEmpty.seenChapterURLs == ["/c/2", "/c/1"])
    }

    // MARK: - SourcePoliteExecutor

    actor ConcurrencyProbe {
        private var inFlightBySource: [String: Int] = [:]
        private var totalInFlight = 0
        private(set) var maxPerSource = 0
        private(set) var maxTotal = 0
        private(set) var completedIDs: [String] = []

        func enter(sourceID: String) {
            inFlightBySource[sourceID, default: 0] += 1
            totalInFlight += 1
            maxPerSource = max(maxPerSource, inFlightBySource[sourceID, default: 0])
            maxTotal = max(maxTotal, totalInFlight)
        }

        func leave(sourceID: String, itemID: String) {
            inFlightBySource[sourceID, default: 0] -= 1
            totalInFlight -= 1
            completedIDs.append(itemID)
        }
    }

    @Test("SourcePoliteExecutor merges duplicate sourceID batches and enforces at most 1 request per source")
    func sourcePoliteConcurrencyLimits() async {
        struct WorkItem: Sendable {
            let sourceID: String
            let id: String
        }

        var batches: [SourcePoliteExecutor.SourceBatch<WorkItem>] = (1...5).map { s in
            SourcePoliteExecutor.SourceBatch(
                sourceID: "source-\(s)",
                items: (1...3).map { i in WorkItem(sourceID: "source-\(s)", id: "s\(s)-i\(i)") }
            )
        }
        // Add a second batch for source-1 to confirm duplicate sourceID batches are merged.
        batches.append(SourcePoliteExecutor.SourceBatch(
            sourceID: "source-1",
            items: [WorkItem(sourceID: "source-1", id: "s1-i4")]
        ))

        let probe = ConcurrencyProbe()
        let results = await SourcePoliteExecutor.run(batches: batches, maxConcurrentSources: 2) { item in
            await probe.enter(sourceID: item.sourceID)
            try? await Task.sleep(for: .milliseconds(15))
            await probe.leave(sourceID: item.sourceID, itemID: item.id)
            return item.id
        }

        #expect(results.count == 16)
        #expect(await probe.maxPerSource == 1)
        #expect(await probe.maxTotal <= 2)
    }

    @Test("SourcePoliteExecutor stops promptly on task cancellation during active work")
    func sourcePoliteCancellation() async {
        let batches = [
            SourcePoliteExecutor.SourceBatch(sourceID: "s1", items: [1, 2, 3])
        ]

        actor Gate {
            var startedItems: [Int] = []
            private var firstStartedWaiter: CheckedContinuation<Void, Never>?
            private var firstStarted = false

            func markStarted(_ item: Int) {
                startedItems.append(item)
                if item == 1 {
                    firstStarted = true
                    firstStartedWaiter?.resume()
                    firstStartedWaiter = nil
                }
            }

            func waitForFirstStart() async {
                if firstStarted { return }
                await withCheckedContinuation { continuation in
                    firstStartedWaiter = continuation
                }
            }
        }

        let gate = Gate()
        let task = Task {
            await SourcePoliteExecutor.run(batches: batches, maxConcurrentSources: 1) { item in
                await gate.markStarted(item)
                try? await Task.sleep(for: .seconds(5))
                return item
            }
        }

        await gate.waitForFirstStart()
        task.cancel()
        _ = await task.value
        #expect(await gate.startedItems == [1])
    }

    // MARK: - Day Grouping & Notification Summary

    @Test("UpdateDayGrouping groups items by calendar day newest first")
    func dayGrouping() {
        struct Entry: Equatable {
            let id: Int
            let date: Date
        }
        let calendar = FetchInterval.utcCalendar
        let d1 = Self.makeDate(year: 2026, month: 6, day: 18, hour: 9)
        let d2a = Self.makeDate(year: 2026, month: 6, day: 20, hour: 15)
        let d2b = Self.makeDate(year: 2026, month: 6, day: 20, hour: 8)

        let groups = UpdateDayGrouping.group(
            [Entry(id: 1, date: d2a), Entry(id: 2, date: d2b), Entry(id: 3, date: d1)],
            by: \.date,
            calendar: calendar
        )
        #expect(groups.count == 2)
        #expect(groups[0].items.map(\.id) == [1, 2])
        #expect(groups[1].items.map(\.id) == [3])
    }

    @Test("UpdateNotificationSummary formats grouped payloads and respects showAdult")
    func notificationSummaries() {
        let adultOnly = [UpdateNotificationItem(seriesTitle: "Adult Title", chapterName: "Ch 5", isAdult: true)]
        #expect(UpdateNotificationSummary.summarize(adultOnly, showAdult: false) == nil)
        #expect(UpdateNotificationSummary.summarize(adultOnly, showAdult: true) == UpdateNotificationPayload(
            title: "Adult Title",
            body: "Ch 5",
            chapterCount: 1,
            seriesCount: 1
        ))

        let multiSameSeries = [
            UpdateNotificationItem(seriesKey: "s1", seriesTitle: "Sunrise", chapterName: "Ch 12"),
            UpdateNotificationItem(seriesKey: "s1", seriesTitle: "Sunrise", chapterName: "Ch 11"),
        ]
        #expect(UpdateNotificationSummary.summarize(multiSameSeries, showAdult: false) == UpdateNotificationPayload(
            title: "Sunrise",
            body: "2 new chapters",
            chapterCount: 2,
            seriesCount: 1
        ))

        // Two distinct series sharing the same title across different sources stay distinct.
        let sameTitleDistinctSeries = [
            UpdateNotificationItem(seriesKey: "s1:/sunrise", seriesTitle: "Sunrise", chapterName: "Ch 1"),
            UpdateNotificationItem(seriesKey: "s2:/sunrise", seriesTitle: "Sunrise", chapterName: "Ch 2"),
        ]
        #expect(UpdateNotificationSummary.summarize(sameTitleDistinctSeries, showAdult: false) == UpdateNotificationPayload(
            title: "2 new chapters",
            body: "Sunrise and Sunrise",
            chapterCount: 2,
            seriesCount: 2
        ))

        let fourSeries = [
            UpdateNotificationItem(seriesTitle: "Alpha", chapterName: "Ch 1"),
            UpdateNotificationItem(seriesTitle: "Beta", chapterName: "Ch 2"),
            UpdateNotificationItem(seriesTitle: "Gamma", chapterName: "Ch 3"),
            UpdateNotificationItem(seriesTitle: "Delta", chapterName: "Ch 4"),
            UpdateNotificationItem(seriesTitle: "Hidden", chapterName: "Ch 5", isAdult: true),
        ]
        #expect(UpdateNotificationSummary.summarize(fourSeries, showAdult: false) == UpdateNotificationPayload(
            title: "4 new chapters",
            body: "Alpha, Beta, and 2 more",
            chapterCount: 4,
            seriesCount: 4
        ))
    }
}
