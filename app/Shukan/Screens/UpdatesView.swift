// SPDX-License-Identifier: MPL-2.0
//
//  UpdatesView.swift
//  Shukan
//
//  The Updates tab (M14). Lists newly discovered chapters grouped by day (Today, Yesterday,
//  earlier dates), shows live update progress and "Last checked …" status, supports pull-to-refresh
//  and manual refresh, respects `showAdult`, and opens chapters directly in the reader (or the
//  series screen from the cover/menu).
//

import ShukanBridge
import ShukanExtensions
import SwiftData
import SwiftUI
import UIKit

struct UpdatesView: View {
    @Environment(LibraryStore.self) private var library
    @Environment(LibraryUpdateManager.self) private var updater
    @AppStorage(ExtensionSettings.showAdultKey) private var showAdult = false
    @Query(sort: [
        SortDescriptor(\UpdateEntry.discoveredAt, order: .reverse),
        SortDescriptor(\UpdateEntry.batchPosition, order: .forward),
    ]) private var updates: [UpdateEntry]
    @Query private var libraryEntries: [LibraryEntry]
    @Query private var chapterStates: [ChapterState]

    @State private var reading: ReaderRoute?
    @State private var selectedSeries: SeriesRoute?
    @State private var showingSettings = false
    @State private var confirmingClear = false
    @State private var openingEntryID: UUID?
    @State private var openTask: Task<Void, Never>?

    private struct DaySection: Identifiable {
        let day: Date
        let items: [UpdateEntry]
        var id: Date { day }
    }

    private var visibleLibraryEntries: [LibraryEntry] {
        let hidden = Set(library.extensions.installed.filter { $0.contentWarning.isAdult }.map(\.packageName))
        return libraryEntries.filter { showAdult || (!$0.adult && !hidden.contains($0.package)) }
    }

    private var visibleUpdates: [UpdateEntry] {
        let hidden = Set(library.extensions.installed.filter { $0.contentWarning.isAdult }.map(\.packageName))
        return updates.filter { showAdult || (!$0.adult && !hidden.contains($0.package)) }
    }

    private var sections: [DaySection] {
        UpdateDayGrouping.group(visibleUpdates, by: \.discoveredAt).map {
            DaySection(day: $0.day, items: $0.items)
        }
    }

    private struct ChapterKey: Hashable {
        let sourceID: String
        let seriesURL: String
        let chapterURL: String
    }

    private var progressByChapter: [ChapterKey: ChapterProgress] {
        var latest: [ChapterKey: ChapterState] = [:]
        for state in chapterStates {
            let key = ChapterKey(sourceID: state.sourceID, seriesURL: state.seriesURL, chapterURL: state.chapterURL)
            if let existing = latest[key], existing.updatedAt >= state.updatedAt {
                continue
            }
            latest[key] = state
        }
        return latest.mapValues(\.progress)
    }

    var body: some View {
        let daySections = sections
        let progressMap = progressByChapter
        let hasLibrarySeries = !visibleLibraryEntries.isEmpty

        NavigationStack {
            List {
                if updater.isUpdating || updater.lastCheckedAt != nil || updater.lastRunSummary != nil {
                    Section {
                        statusRow
                    }
                }

                ForEach(daySections) { section in
                    Section(Self.dayTitle(for: section.day)) {
                        ForEach(section.items) { entry in
                            let key = ChapterKey(
                                sourceID: entry.sourceID,
                                seriesURL: entry.seriesURL,
                                chapterURL: entry.chapterURL
                            )
                            let progress = progressMap[key]
                            let isRead = progress?.isRead ?? false
                            let isBookmarked = progress?.isBookmarked ?? false

                            updateRow(entry: entry, progress: progress, isRead: isRead, isBookmarked: isBookmarked)
                        }
                    }
                }
            }
            .overlay {
                if daySections.isEmpty && !updater.isUpdating {
                    emptyState(hasLibrarySeries: hasLibrarySeries)
                }
            }
            .refreshable {
                await updater.refreshManually()
            }
            .mainScreen("Updates")
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if updater.isUpdating {
                        Button("Cancel Update", systemImage: "xmark.circle") {
                            updater.cancel()
                        }
                    } else {
                        Button("Check for Updates", systemImage: "arrow.clockwise") {
                            Task { await updater.refreshManually() }
                        }
                        .disabled(!hasLibrarySeries)
                    }

                    Menu {
                        Button("Updates Settings", systemImage: "slider.horizontal.3") {
                            showingSettings = true
                        }

                        if !updates.isEmpty {
                            Divider()
                            Button("Clear Updates", systemImage: "trash", role: .destructive) {
                                confirmingClear = true
                            }
                        }
                    } label: {
                        Label("Update Options", systemImage: "ellipsis.circle")
                    }
                }
                ToolbarSpacer(.fixed, placement: .topBarTrailing)
            }
            .onAppear {
                updater.isViewingUpdatesTab = true
            }
            .onDisappear {
                updater.isViewingUpdatesTab = false
                openTask?.cancel()
                openTask = nil
                openingEntryID = nil
            }
            .navigationDestination(item: $selectedSeries) { route in
                let entry = libraryEntries.first {
                    $0.sourceID == route.source.id.rawValue && $0.seriesURL == route.manga.url
                }
                SeriesView(route: route, snapshot: entry?.snapshot, fromLibrary: entry != nil, provider: provider(for: route))
            }
            .sheet(isPresented: $showingSettings) {
                NavigationStack {
                    UpdatesSettingsView()
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button("Done") { showingSettings = false }
                            }
                        }
                }
            }
            .fullScreenCover(item: $reading) { readerRoute in
                let backend: @Sendable () async throws -> ReaderBackend = if let series = readerRoute.series,
                                                                             !series.package.isEmpty {
                    { [extensions = library.extensions, package = series.package, source = series.source.id] in
                        try await extensions.libraryReaderBackend(package: package, source: source)
                    }
                } else {
                    ReaderBackend.live
                }
                ReaderView(route: readerRoute, backend: backend, store: library)
            }
            .confirmationDialog("Clear updates list?", isPresented: $confirmingClear) {
                Button("Clear Updates", role: .destructive) {
                    library.clearUpdates()
                    updater.clearDeliveredUpdateNotifications()
                }
            } message: {
                Text("Your library series and reading progress will stay.")
            }
        }
    }

    @ViewBuilder
    private var statusRow: some View {
        if updater.isUpdating {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    if updater.totalCount > 0 {
                        Text("Checking updates (\(updater.completedCount) of \(updater.totalCount))…")
                            .font(.subheadline.weight(.medium))
                            .monospacedDigit()
                    } else {
                        Text("Preparing update check…")
                            .font(.subheadline.weight(.medium))
                    }
                    Spacer(minLength: 0)
                    Button("Stop") {
                        updater.cancel()
                    }
                    .font(.subheadline.weight(.medium))
                }
                if updater.totalCount > 0 {
                    ProgressView(value: updater.progressFraction)
                } else {
                    ProgressView()
                }
                if let currentTitle = updater.currentSeriesTitle {
                    Text(currentTitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(.vertical, 2)
        } else {
            TimelineView(.periodic(from: .now, by: 60)) { context in
                VStack(alignment: .leading, spacing: 3) {
                    if let lastChecked = updater.lastCheckedAt {
                        Label {
                            Text(Self.lastCheckedText(for: lastChecked, now: context.date))
                        } icon: {
                            Image(systemName: "clock")
                        }
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    }
                    if let summary = updater.lastRunSummary,
                       let detail = Self.summaryDetail(summary) {
                        Text(detail)
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }

    @ViewBuilder
    private func emptyState(hasLibrarySeries: Bool) -> some View {
        if !hasLibrarySeries {
            ContentUnavailableView(
                "No series in library",
                systemImage: "bell",
                description: Text("Series you add from Browse will be checked here for new chapters.")
            )
        } else {
            ContentUnavailableView {
                Label("No new chapters", systemImage: "bell")
            } description: {
                Text("New chapters of series in your library appear here.")
            } actions: {
                Button("Check for Updates") {
                    Task { await updater.refreshManually() }
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }

    @ViewBuilder
    private func updateRow(
        entry: UpdateEntry,
        progress: ChapterProgress?,
        isRead: Bool,
        isBookmarked: Bool
    ) -> some View {
        let route = entry.route
        let coverProvider: (@Sendable () async throws -> any SourceServing)? = if let route {
            provider(for: route)
        } else {
            nil
        }

        HStack(spacing: 12) {
            if let route {
                Button {
                    selectedSeries = route
                } label: {
                    UpdateCoverThumbnail(
                        source: route.source.id,
                        package: route.package,
                        urlString: entry.cover,
                        provider: coverProvider
                    )
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Open \(entry.seriesTitle)"))
            } else {
                CoverArtwork(image: nil, placeholderFont: .body)
                    .frame(width: 44)
                    .accessibilityHidden(true)
            }

            Button {
                openChapterOrSeries(entry)
            } label: {
                UpdateRowDetails(
                    entry: entry,
                    progress: progress,
                    isOpening: openingEntryID == entry.uuid
                )
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .disabled(openingEntryID == entry.uuid)
            .accessibilityHint(Text("Opens the chapter in the reader"))
        }
        .padding(.vertical, 2)
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button {
                library.setRead(
                    !isRead,
                    sourceID: entry.sourceID,
                    seriesURL: entry.seriesURL,
                    chapterURLs: [entry.chapterURL]
                )
            } label: {
                Label(
                    isRead ? "Mark as Unread" : "Mark as Read",
                    systemImage: isRead ? "circle" : "checkmark.circle"
                )
            }
            .tint(isRead ? .secondary : .blue)
        }
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            Button {
                library.toggleBookmark(
                    sourceID: entry.sourceID,
                    seriesURL: entry.seriesURL,
                    chapterURL: entry.chapterURL
                )
            } label: {
                Label(
                    isBookmarked ? "Remove Bookmark" : "Bookmark",
                    systemImage: isBookmarked ? "bookmark.slash" : "bookmark.fill"
                )
            }
            .tint(.orange)
        }
        .contextMenu {
            Button {
                openChapterOrSeries(entry)
            } label: {
                Label("Read Chapter", systemImage: "book")
            }
            if let route {
                Button {
                    selectedSeries = route
                } label: {
                    Label("Open Series", systemImage: "books.vertical")
                }
            }
            Divider()
            Button {
                library.setRead(
                    !isRead,
                    sourceID: entry.sourceID,
                    seriesURL: entry.seriesURL,
                    chapterURLs: [entry.chapterURL]
                )
            } label: {
                Label(
                    isRead ? "Mark as Unread" : "Mark as Read",
                    systemImage: isRead ? "circle" : "checkmark.circle"
                )
            }
            Button {
                library.toggleBookmark(
                    sourceID: entry.sourceID,
                    seriesURL: entry.seriesURL,
                    chapterURL: entry.chapterURL
                )
            } label: {
                Label(
                    isBookmarked ? "Remove Bookmark" : "Bookmark",
                    systemImage: isBookmarked ? "bookmark.slash" : "bookmark"
                )
            }
            Divider()
            Button(role: .destructive) {
                library.removeUpdateEntry(entry)
            } label: {
                Label("Remove from Updates", systemImage: "trash")
            }
        }
    }

    private func openChapterOrSeries(_ entry: UpdateEntry) {
        guard let route = entry.route else { return }
        guard let fallbackChapter = entry.chapter else {
            selectedSeries = route
            return
        }

        openTask?.cancel()
        let targetID = entry.uuid
        let targetChapterURL = entry.chapterURL
        let seriesTitle = entry.seriesTitle
        let cover = entry.cover
        let extensions = library.extensions
        var chapterRequestManga = libraryEntries.first {
            $0.sourceID == entry.sourceID && $0.seriesURL == entry.seriesURL && $0.package == entry.package
        }?.snapshot ?? route.manga
        chapterRequestManga.url = route.manga.url
        chapterRequestManga.memo = route.manga.memo

        // Fallback chapter list built from known UpdateEntry rows for this series in case offline.
        let fallbackRows: [ChapterRow] = updates
            .filter {
                $0.sourceID == entry.sourceID
                    && $0.seriesURL == entry.seriesURL
                    && $0.package == entry.package
            }
            .compactMap(\.chapter)
            .enumerated()
            .map { ChapterRow(position: $0.offset, chapter: $0.element) }

        openingEntryID = targetID
        openTask = Task {
            defer {
                if openingEntryID == targetID {
                    openingEntryID = nil
                }
            }

            var chapters: [ChapterRow] = []
            do {
                let service = try await extensions.libraryService(package: route.package, source: route.source.id)
                try Task.checkCancellation()
                let update = try await service.mangaUpdate(
                    route.source.id,
                    manga: chapterRequestManga,
                    chapters: [],
                    fetchDetails: false,
                    fetchChapters: true
                )
                try Task.checkCancellation()
                chapters = SeriesDetails(initial: route.manga, update: update).chapters
            } catch {
                if Task.isCancelled { return }
            }

            guard !Task.isCancelled else { return }

            let resolvedChapters: [ChapterRow]
            let selectedRow: ChapterRow
            if let matched = chapters.first(where: { $0.chapter.url == targetChapterURL }) {
                resolvedChapters = chapters
                selectedRow = matched
            } else if let matchedFallback = fallbackRows.first(where: { $0.chapter.url == targetChapterURL }) {
                resolvedChapters = fallbackRows
                selectedRow = matchedFallback
            } else {
                let single = ChapterRow(position: 0, chapter: fallbackChapter)
                resolvedChapters = [single]
                selectedRow = single
            }

            reading = ReaderRoute(
                source: route.source,
                seriesTitle: seriesTitle,
                row: selectedRow,
                chapters: resolvedChapters,
                series: route,
                cover: cover
            )
        }
    }

    private func provider(for route: SeriesRoute) -> @Sendable () async throws -> any SourceServing {
        let extensions = library.extensions
        return { try await extensions.libraryService(package: route.package, source: route.source.id) }
    }

    private static func dayTitle(for day: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) { return String(localized: "Today") }
        if calendar.isDateInYesterday(day) { return String(localized: "Yesterday") }
        return day.formatted(.dateTime.year().month(.abbreviated).day())
    }

    private static func lastCheckedText(for date: Date, now: Date) -> String {
        let elapsed = now.timeIntervalSince(date)
        if elapsed < 60 {
            return String(localized: "Last checked just now")
        }
        let relative = date.formatted(.relative(presentation: .named))
        return String(localized: "Last checked \(relative)")
    }

    private static func summaryDetail(_ summary: LibraryUpdateManager.RunSummary) -> String? {
        var parts: [String] = []
        if summary.cancelled {
            parts.append(String(localized: "Cancelled"))
        }
        if summary.checked > 0 {
            parts.append(String(localized: "\(summary.checked) checked"))
        }
        if summary.newChapters > 0 {
            parts.append(String(localized: "\(summary.newChapters) new"))
        }
        if summary.skipped > 0 {
            parts.append(String(localized: "\(summary.skipped) skipped"))
        }
        if summary.failed > 0 {
            parts.append(String(localized: "\(summary.failed) failed"))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

private struct UpdateCoverThumbnail: View {
    let source: SourceID
    let package: String
    let urlString: String?
    let provider: (@Sendable () async throws -> any SourceServing)?
    @State private var cover: UIImage?

    var body: some View {
        CoverArtwork(image: cover, placeholderFont: .body)
            .frame(width: 44)
            .task(id: urlString) {
                guard let provider else { return }
                cover = await CoverCache.load(
                    source: source,
                    package: package,
                    urlString: urlString,
                    provider: provider
                )
            }
    }
}

private struct UpdateRowDetails: View {
    let entry: UpdateEntry
    let progress: ChapterProgress?
    var isOpening = false

    private var isRead: Bool { progress?.isRead ?? false }
    private var isBookmarked: Bool { progress?.isBookmarked ?? false }

    private var progressLabel: String? {
        guard let progress, progress.isInProgress else { return nil }
        if progress.pageCount > 0 {
            return String(localized: "Page \(progress.lastPage + 1) of \(progress.pageCount)")
        }
        return String(localized: "Page \(progress.lastPage + 1)")
    }

    var body: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(isRead ? Color.clear : Color.accentColor)
                .frame(width: 7, height: 7)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text(entry.seriesTitle)
                    .font(.headline)
                    .lineLimit(1)

                HStack(spacing: 5) {
                    if isBookmarked {
                        Image(systemName: "bookmark.fill")
                            .font(.caption)
                            .foregroundStyle(.tint)
                            .accessibilityLabel(Text("Bookmarked"))
                    }
                    Text(entry.displayChapterName)
                        .font(.subheadline.weight(isRead ? .regular : .medium))
                        .foregroundStyle(isRead ? .secondary : .primary)
                        .lineLimit(1)
                }

                HStack(spacing: 6) {
                    if let progressLabel {
                        Text(progressLabel)
                            .foregroundStyle(.tint)
                        Text(verbatim: "·").accessibilityHidden(true)
                    }
                    Text(entry.sourceName)
                        .lineLimit(1)
                    Text(verbatim: "·").accessibilityHidden(true)
                    Text(entry.discoveredAt, format: .dateTime.hour().minute())
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            .opacity(isRead ? 0.65 : 1)

            Spacer(minLength: 0)

            if isOpening {
                ProgressView()
                    .controlSize(.small)
            } else if isRead {
                Image(systemName: "checkmark")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(Text("Read"))
            }
        }
        .accessibilityElement(children: .combine)
    }
}

#Preview {
    let library = try! LibraryStore(folder: URL.temporaryDirectory.appending(path: UUID().uuidString))
    let updater = LibraryUpdateManager(library: library)
    UpdatesView()
        .environment(library)
        .environment(library.extensions)
        .environment(updater)
        .modelContainer(library.database)
}
