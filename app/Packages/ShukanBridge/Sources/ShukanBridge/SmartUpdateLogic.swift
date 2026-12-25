// SPDX-License-Identifier: MPL-2.0

import Foundation

// MARK: - M14: Smart Updates Settings & Configuration

/// User-configurable settings for automatic and global library updates.
public struct SmartUpdateSettings: Equatable, Hashable, Sendable, Codable {
    /// Skip series whose status is `.completed` or `.publishingFinished`.
    public var skipCompleted: Bool
    /// Skip series that still have unread chapters.
    public var skipWithUnread: Bool
    /// Skip series the user has not started reading yet.
    public var skipNotStarted: Bool
    /// Skip series before their calculated `nextUpdate` timestamp.
    public var useFetchInterval: Bool
    /// Automatically check for updates on app open when the throttle window has elapsed.
    public var autoRefreshOnOpen: Bool
    /// Minimum time between automatic on-open update checks, in seconds.
    public var minimumAutoRefreshInterval: TimeInterval
    /// Allow iOS background app refresh to check for library updates.
    public var backgroundRefreshEnabled: Bool
    /// Post grouped local notifications when new chapters are discovered.
    public var notificationsEnabled: Bool

    public init(
        skipCompleted: Bool = true,
        skipWithUnread: Bool = false,
        skipNotStarted: Bool = false,
        useFetchInterval: Bool = true,
        autoRefreshOnOpen: Bool = true,
        minimumAutoRefreshInterval: TimeInterval = 3600,
        backgroundRefreshEnabled: Bool = true,
        notificationsEnabled: Bool = false
    ) {
        self.skipCompleted = skipCompleted
        self.skipWithUnread = skipWithUnread
        self.skipNotStarted = skipNotStarted
        self.useFetchInterval = useFetchInterval
        self.autoRefreshOnOpen = autoRefreshOnOpen
        self.minimumAutoRefreshInterval = max(minimumAutoRefreshInterval, 0)
        self.backgroundRefreshEnabled = backgroundRefreshEnabled
        self.notificationsEnabled = notificationsEnabled
    }
}

/// Bounds and defaults for Mihon-style `FetchInterval` calculation.
public struct FetchIntervalConfig: Equatable, Hashable, Sendable {
    public let minDays: Int
    public let maxDays: Int
    public let defaultDays: Int
    public let overdueRetryDays: Int
    public let sampleWindow: Int

    public static let `default` = FetchIntervalConfig()

    public init(
        minDays: Int = 1,
        maxDays: Int = 30,
        defaultDays: Int = 7,
        overdueRetryDays: Int = 1,
        sampleWindow: Int = 10
    ) {
        let clampedMin = max(minDays, 1)
        let clampedMax = max(maxDays, clampedMin)
        self.minDays = clampedMin
        self.maxDays = clampedMax
        self.defaultDays = min(max(defaultDays, clampedMin), clampedMax)
        self.overdueRetryDays = max(overdueRetryDays, 1)
        self.sampleWindow = max(sampleWindow, 2)
    }
}

/// Result of computing a series' expected release interval and next check date.
public struct FetchIntervalResult: Equatable, Hashable, Sendable {
    public let intervalDays: Int
    public let nextUpdate: Date

    public init(intervalDays: Int, nextUpdate: Date) {
        self.intervalDays = intervalDays
        self.nextUpdate = nextUpdate
    }
}

// MARK: - FetchInterval Calculation

/// Computes a series' expected release cadence from recent chapter upload timestamps
/// (Mihon `FetchInterval` style) so global updates check active series on schedule without
/// hammering sources between releases.
public enum FetchInterval {
    private static let secondsPerDay: TimeInterval = 86_400

    public static var utcCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        return calendar
    }

    public static func calculate(
        chapters: [Chapter],
        previousIntervalDays: Int = 0,
        now: Date,
        config: FetchIntervalConfig = .default,
        calendar: Calendar = FetchInterval.utcCalendar
    ) -> FetchIntervalResult {
        if chapters.isEmpty {
            if previousIntervalDays > 0 {
                let preserved = min(max(previousIntervalDays, config.minDays), config.maxDays)
                return FetchIntervalResult(
                    intervalDays: preserved,
                    nextUpdate: addDays(config.overdueRetryDays, to: now, calendar: calendar)
                )
            }
            // No baseline yet: keep interval unset (0) so the series stays due instead of
            // deferring by the normal fallback interval.
            return FetchIntervalResult(intervalDays: 0, nextUpdate: now)
        }

        // Ignore missing (<= 0) and far-future (> now + 1 day) upload timestamps.
        let futureCutoff = now.addingTimeInterval(secondsPerDay)
        let validDates = chapters.compactMap { chapter -> Date? in
            guard chapter.dateUpload > 0 else { return nil }
            let date = Date(timeIntervalSince1970: Double(chapter.dateUpload) / 1000.0)
            guard date <= futureCutoff else { return nil }
            return date
        }

        // Collapse same-day batch uploads into distinct release days, newest first.
        let distinctDays = Set(validDates.map { calendar.startOfDay(for: $0) })
            .sorted(by: >)
            .prefix(config.sampleWindow)

        let intervalDays: Int
        if distinctDays.count >= 2 {
            let daysArray = Array(distinctDays)
            var gaps: [Int] = []
            gaps.reserveCapacity(daysArray.count - 1)
            for idx in 0..<(daysArray.count - 1) {
                let rawGap = calendar.dateComponents([.day], from: daysArray[idx + 1], to: daysArray[idx]).day ?? 1
                gaps.append(max(rawGap, 1))
            }
            gaps.sort()
            let medianGap: Int
            let mid = gaps.count / 2
            if gaps.count.isMultiple(of: 2) {
                medianGap = Int((Double(gaps[mid - 1] + gaps[mid]) / 2.0).rounded())
            } else {
                medianGap = gaps[mid]
            }
            intervalDays = min(max(medianGap, config.minDays), config.maxDays)
        } else {
            intervalDays = config.defaultDays
        }

        let nextUpdate: Date
        if let latestRaw = validDates.max() {
            let latest = min(latestRaw, now)
            let projected = addDays(intervalDays, to: latest, calendar: calendar)
            if projected > now {
                nextUpdate = projected
            } else {
                // Series is overdue relative to its typical cadence: retry sooner without spamming.
                nextUpdate = addDays(config.overdueRetryDays, to: now, calendar: calendar)
            }
        } else {
            nextUpdate = addDays(intervalDays, to: now, calendar: calendar)
        }

        return FetchIntervalResult(intervalDays: intervalDays, nextUpdate: nextUpdate)
    }

    private static func addDays(_ days: Int, to date: Date, calendar: Calendar) -> Date {
        calendar.date(byAdding: .day, value: days, to: date)
            ?? date.addingTimeInterval(Double(days) * secondsPerDay)
    }
}

// MARK: - Smart Update Eligibility & Planning

/// Pure snapshot of a library series evaluated by the smart update scheduler.
public struct UpdateCandidate: Identifiable, Equatable, Hashable, Sendable {
    public let id: UUID
    public let sourceID: String
    public let packageName: String
    public let seriesURL: String
    public let title: String
    public let status: MangaStatus
    public let updateStrategy: UpdateStrategy
    public let isAdult: Bool
    public let hasKnownChapters: Bool
    public let hasUnreadChapters: Bool
    public let isStarted: Bool
    /// Persisted fetch interval in days (`0` means not yet computed).
    public let fetchIntervalDays: Int
    public let nextUpdate: Date?

    public init(
        id: UUID,
        sourceID: String,
        packageName: String,
        seriesURL: String,
        title: String,
        status: MangaStatus = .unknown,
        updateStrategy: UpdateStrategy = .alwaysUpdate,
        isAdult: Bool = false,
        hasKnownChapters: Bool = false,
        hasUnreadChapters: Bool = false,
        isStarted: Bool = false,
        fetchIntervalDays: Int = 0,
        nextUpdate: Date? = nil
    ) {
        self.id = id
        self.sourceID = sourceID
        self.packageName = packageName
        self.seriesURL = seriesURL
        self.title = title
        self.status = status
        self.updateStrategy = updateStrategy
        self.isAdult = isAdult
        self.hasKnownChapters = hasKnownChapters
        self.hasUnreadChapters = hasUnreadChapters
        self.isStarted = isStarted
        self.fetchIntervalDays = max(fetchIntervalDays, 0)
        self.nextUpdate = nextUpdate
    }
}

/// Why a candidate was skipped during a smart update pass.
public enum SmartUpdateSkipReason: String, CaseIterable, Equatable, Hashable, Sendable {
    case adultHidden
    case onlyFetchOnce
    case completed
    case notStarted
    case hasUnread
    case outsideReleaseWindow
}

/// Evaluation outcome for one library series.
public enum SmartUpdateDecision: Equatable, Hashable, Sendable {
    case eligible
    case skipped(SmartUpdateSkipReason)
}

/// Partitioned plan ready for source-polite execution.
public struct SmartUpdatePlan: Equatable, Sendable {
    public let eligibleBySource: [SourcePoliteExecutor.SourceBatch<UpdateCandidate>]
    public let skipped: [(candidate: UpdateCandidate, reason: SmartUpdateSkipReason)]

    public var totalEligible: Int {
        eligibleBySource.reduce(0) { $0 + $1.items.count }
    }

    public var totalSkipped: Int {
        skipped.count
    }

    public init(
        eligibleBySource: [SourcePoliteExecutor.SourceBatch<UpdateCandidate>],
        skipped: [(candidate: UpdateCandidate, reason: SmartUpdateSkipReason)]
    ) {
        self.eligibleBySource = eligibleBySource
        self.skipped = skipped
    }

    public static func == (lhs: SmartUpdatePlan, rhs: SmartUpdatePlan) -> Bool {
        lhs.eligibleBySource == rhs.eligibleBySource
            && lhs.skipped.count == rhs.skipped.count
            && zip(lhs.skipped, rhs.skipped).allSatisfy { $0.candidate == $1.candidate && $0.reason == $1.reason }
    }
}

/// Evaluates smart skip filters and groups eligible series by source.
public enum SmartUpdatePlanner {
    public static func evaluate(
        _ candidate: UpdateCandidate,
        settings: SmartUpdateSettings,
        showAdult: Bool,
        now: Date
    ) -> SmartUpdateDecision {
        if candidate.isAdult && !showAdult {
            return .skipped(.adultHidden)
        }

        if candidate.updateStrategy == .onlyFetchOnce && candidate.hasKnownChapters {
            return .skipped(.onlyFetchOnce)
        }

        if settings.skipCompleted && (candidate.status == .completed || candidate.status == .publishingFinished) {
            return .skipped(.completed)
        }

        if settings.skipNotStarted && !candidate.isStarted {
            return .skipped(.notStarted)
        }

        if settings.skipWithUnread && candidate.hasUnreadChapters {
            return .skipped(.hasUnread)
        }

        if settings.useFetchInterval,
           candidate.fetchIntervalDays > 0,
           let nextUpdate = candidate.nextUpdate,
           nextUpdate > now,
           // Later than any schedule reaches: set while the device's clock was ahead.
           nextUpdate.timeIntervalSince(now) <= Double(FetchIntervalConfig.default.maxDays + 1) * 86_400 {
            return .skipped(.outsideReleaseWindow)
        }

        return .eligible
    }

    public static func plan(
        _ candidates: [UpdateCandidate],
        settings: SmartUpdateSettings,
        showAdult: Bool,
        now: Date
    ) -> SmartUpdatePlan {
        var sourceOrder: [String] = []
        var grouped: [String: [UpdateCandidate]] = [:]
        var skipped: [(candidate: UpdateCandidate, reason: SmartUpdateSkipReason)] = []

        for candidate in candidates {
            switch evaluate(candidate, settings: settings, showAdult: showAdult, now: now) {
            case .eligible:
                if grouped[candidate.sourceID] == nil {
                    sourceOrder.append(candidate.sourceID)
                }
                grouped[candidate.sourceID, default: []].append(candidate)
            case .skipped(let reason):
                skipped.append((candidate, reason))
            }
        }

        let batches = sourceOrder.compactMap { sourceID -> SourcePoliteExecutor.SourceBatch<UpdateCandidate>? in
            guard let items = grouped[sourceID], !items.isEmpty else { return nil }
            return SourcePoliteExecutor.SourceBatch(sourceID: sourceID, items: items)
        }

        return SmartUpdatePlan(eligibleBySource: batches, skipped: skipped)
    }

    /// Whether an automatic on-open update check should run given the last check timestamp.
    public static func shouldAutoRefresh(
        lastChecked: Date?,
        now: Date,
        minimumInterval: TimeInterval
    ) -> Bool {
        guard let lastChecked else { return true }
        let elapsed = now.timeIntervalSince(lastChecked)
        // A check in the future was made while the device's clock was ahead.
        return elapsed < 0 || elapsed >= max(minimumInterval, 0)
    }
}

// MARK: - New Chapter Diffing

/// Diffs a fetched chapter list against cumulative discovery history without flooding Updates
/// on a series' first baseline fetch, while keeping the latest chapter list separate for unread counts.
public enum ChapterDiff {
    public struct Result: Equatable, Sendable {
        /// True when no prior baseline existed and this fetch establishes it.
        public let isBaseline: Bool
        /// Newly discovered chapters in extension order, deduplicated by URL.
        public let newChapters: [Chapter]
        /// Latest fetched chapter URL list to persist on `LibraryEntry.chapterURLsData` (for unread counts).
        public let knownChapterURLs: [String]?
        /// Cumulative history of all seen chapter URLs to persist on `LibraryEntry.seenChapterURLsData`.
        public let seenChapterURLs: [String]?

        public init(
            isBaseline: Bool,
            newChapters: [Chapter],
            knownChapterURLs: [String]?,
            seenChapterURLs: [String]? = nil
        ) {
            self.isBaseline = isBaseline
            self.newChapters = newChapters
            self.knownChapterURLs = knownChapterURLs
            self.seenChapterURLs = seenChapterURLs
        }
    }

    public static func diff(
        previousURLs: [String]?,
        seenURLs: [String]? = nil,
        fetched: [Chapter]
    ) -> Result {
        let latestBaseline = previousURLs.flatMap { $0.isEmpty ? nil : $0 }
        let historyBaseline = seenURLs.flatMap { $0.isEmpty ? nil : $0 } ?? latestBaseline

        // Treat nil or legacy empty persisted lists as not yet baselined.
        guard let historyBaseline else {
            // Do not lock in an empty baseline if a source returns an empty chapter list.
            guard !fetched.isEmpty else {
                return Result(isBaseline: true, newChapters: [], knownChapterURLs: nil, seenChapterURLs: nil)
            }
            let fetchedURLs = fetched.map(\.url)
            return Result(
                isBaseline: true,
                newChapters: [],
                knownChapterURLs: fetchedURLs,
                seenChapterURLs: uniquePreservingOrder(fetchedURLs)
            )
        }

        // Preserve existing latest and seen URLs if a transient quirk returns an empty list.
        guard !fetched.isEmpty else {
            return Result(
                isBaseline: false,
                newChapters: [],
                knownChapterURLs: latestBaseline,
                seenChapterURLs: historyBaseline
            )
        }

        var seenSet = Set(historyBaseline)
        var newChapters: [Chapter] = []
        var updatedHistory = historyBaseline
        for chapter in fetched {
            if seenSet.insert(chapter.url).inserted {
                newChapters.append(chapter)
                updatedHistory.append(chapter.url)
            }
        }

        return Result(
            isBaseline: false,
            newChapters: newChapters,
            knownChapterURLs: fetched.map(\.url),
            seenChapterURLs: updatedHistory
        )
    }

    private static func uniquePreservingOrder(_ urls: [String]) -> [String] {
        var seen = Set<String>()
        seen.reserveCapacity(urls.count)
        return urls.filter { seen.insert($0).inserted }
    }
}

// MARK: - Source-Polite Concurrency

/// Runs per-source update batches with strictly one request at a time per source and bounded
/// concurrency across distinct sources, supporting cooperative cancellation.
public enum SourcePoliteExecutor {
    public struct SourceBatch<Item: Sendable>: Sendable {
        public let sourceID: String
        public let items: [Item]

        public init(sourceID: String, items: [Item]) {
            self.sourceID = sourceID
            self.items = items
        }
    }

    public static func run<Item: Sendable, Output: Sendable>(
        batches: [SourceBatch<Item>],
        maxConcurrentSources: Int = 3,
        operation: @escaping @Sendable (Item) async -> Output,
        onItemCompleted: (@Sendable (Item, Output) async -> Void)? = nil
    ) async -> [(Item, Output)] {
        // Merge duplicate sourceID batches before dispatch so the 1-per-source guarantee holds
        // regardless of how the caller constructed the input batches.
        var sourceOrder: [String] = []
        var itemsBySource: [String: [Item]] = [:]
        for batch in batches where !batch.items.isEmpty {
            if itemsBySource[batch.sourceID] == nil {
                sourceOrder.append(batch.sourceID)
            }
            itemsBySource[batch.sourceID, default: []].append(contentsOf: batch.items)
        }
        let nonEmpty = sourceOrder.compactMap { sourceID -> SourceBatch<Item>? in
            guard let items = itemsBySource[sourceID], !items.isEmpty else { return nil }
            return SourceBatch(sourceID: sourceID, items: items)
        }
        guard !nonEmpty.isEmpty else { return [] }

        let concurrencyLimit = max(maxConcurrentSources, 1)
        var collected: [(Item, Output)] = []

        await withTaskGroup(of: [(Item, Output)].self) { group in
            var nextBatchIndex = 0

            func enqueueNext() {
                guard nextBatchIndex < nonEmpty.count, !Task.isCancelled else { return }
                let batch = nonEmpty[nextBatchIndex]
                nextBatchIndex += 1
                group.addTask {
                    var results: [(Item, Output)] = []
                    results.reserveCapacity(batch.items.count)
                    for item in batch.items {
                        if Task.isCancelled { break }
                        let output = await operation(item)
                        results.append((item, output))
                        if let onItemCompleted {
                            await onItemCompleted(item, output)
                        }
                    }
                    return results
                }
            }

            for _ in 0..<min(concurrencyLimit, nonEmpty.count) {
                enqueueNext()
            }

            for await batchResults in group {
                collected.append(contentsOf: batchResults)
                enqueueNext()
            }
        }

        return collected
    }
}

extension SourcePoliteExecutor.SourceBatch: Equatable where Item: Equatable {}
extension SourcePoliteExecutor.SourceBatch: Hashable where Item: Hashable {}

// MARK: - Day Grouping & Notification Summary

/// Groups update records by calendar day (newest day first).
public enum UpdateDayGrouping {
    public struct DayGroup<Item> {
        public let day: Date
        public let items: [Item]

        public init(day: Date, items: [Item]) {
            self.day = day
            self.items = items
        }
    }

    public static func group<Item>(
        _ items: [Item],
        by date: (Item) -> Date,
        calendar: Calendar = .current
    ) -> [DayGroup<Item>] {
        let grouped = Dictionary(grouping: items) { calendar.startOfDay(for: date($0)) }
        return grouped
            .map { DayGroup(day: $0.key, items: $0.value) }
            .sorted { $0.day > $1.day }
    }
}

extension UpdateDayGrouping.DayGroup: Equatable where Item: Equatable {}
extension UpdateDayGrouping.DayGroup: Sendable where Item: Sendable {}

/// Input item for summarizing newly discovered chapters into a local notification.
public struct UpdateNotificationItem: Equatable, Hashable, Sendable {
    /// Stable series identity (e.g., saved entry UUID or source+URL key) used for grouping.
    public let seriesKey: String
    public let seriesTitle: String
    public let chapterURL: String
    public let chapterName: String
    public let isAdult: Bool

    public init(
        seriesKey: String? = nil,
        seriesTitle: String,
        chapterURL: String = "",
        chapterName: String,
        isAdult: Bool = false
    ) {
        self.seriesKey = seriesKey ?? seriesTitle
        self.seriesTitle = seriesTitle
        self.chapterURL = chapterURL
        self.chapterName = chapterName
        self.isAdult = isAdult
    }
}

/// Content for a grouped local update notification.
public struct UpdateNotificationPayload: Equatable, Hashable, Sendable {
    public let title: String
    public let body: String
    public let chapterCount: Int
    public let seriesCount: Int

    public init(title: String, body: String, chapterCount: Int, seriesCount: Int) {
        self.title = title
        self.body = body
        self.chapterCount = chapterCount
        self.seriesCount = seriesCount
    }
}

/// Builds a grouped local notification summary, respecting the `showAdult` setting.
public enum UpdateNotificationSummary {
    public static func summarize(
        _ items: [UpdateNotificationItem],
        showAdult: Bool
    ) -> UpdateNotificationPayload? {
        let visible = items.filter { showAdult || !$0.isAdult }
        guard !visible.isEmpty else { return nil }

        var seriesTitles: [String] = []
        var seenSeriesKeys = Set<String>()
        for item in visible {
            if seenSeriesKeys.insert(item.seriesKey).inserted {
                seriesTitles.append(item.seriesTitle)
            }
        }

        let chapterCount = visible.count
        let seriesCount = seriesTitles.count

        if seriesCount == 1 {
            let seriesTitle = seriesTitles[0]
            if chapterCount == 1 {
                let name = visible[0].chapterName.trimmingCharacters(in: .whitespacesAndNewlines)
                return UpdateNotificationPayload(
                    title: seriesTitle,
                    body: name.isEmpty ? "1 new chapter" : name,
                    chapterCount: 1,
                    seriesCount: 1
                )
            } else {
                return UpdateNotificationPayload(
                    title: seriesTitle,
                    body: "\(chapterCount) new chapters",
                    chapterCount: chapterCount,
                    seriesCount: 1
                )
            }
        }

        let body: String
        switch seriesCount {
        case 2:
            body = "\(seriesTitles[0]) and \(seriesTitles[1])"
        case 3:
            body = "\(seriesTitles[0]), \(seriesTitles[1]), and \(seriesTitles[2])"
        default:
            let remaining = seriesCount - 2
            body = "\(seriesTitles[0]), \(seriesTitles[1]), and \(remaining) more"
        }

        return UpdateNotificationPayload(
            title: "\(chapterCount) new chapters",
            body: body,
            chapterCount: chapterCount,
            seriesCount: seriesCount
        )
    }
}
