// SPDX-License-Identifier: MPL-2.0

import ShukanBridge
import ShukanExtensions
import SwiftData
import SwiftUI
import UIKit

/// Reading history opened from the Library toolbar, grouped by day (newest first).
struct HistoryView: View {
    @Environment(LibraryStore.self) private var library
    @AppStorage(ExtensionSettings.showAdultKey) private var showAdult = false
    @Query(sort: \ReadingHistoryEntry.readAt, order: .reverse) private var entries: [ReadingHistoryEntry]
    @State private var confirmingClear = false

    private struct DaySection: Identifiable {
        let day: Date
        let items: [ReadingHistoryEntry]
        var id: Date { day }
    }

    private var visibleEntries: [ReadingHistoryEntry] {
        let hidden = Set(library.extensions.installed.filter { $0.contentWarning.isAdult }.map(\.packageName))
        return entries.filter { showAdult || (!$0.adult && !hidden.contains($0.package)) }
    }

    private var sections: [DaySection] {
        let calendar = Calendar.current
        let grouped = Dictionary(grouping: visibleEntries) { calendar.startOfDay(for: $0.readAt) }
        return grouped
            .map { DaySection(day: $0.key, items: $0.value) }
            .sorted { $0.day > $1.day }
    }

    var body: some View {
        let daySections = sections
        List {
            ForEach(daySections) { section in
                Section(Self.dayTitle(for: section.day)) {
                    ForEach(section.items) { entry in
                        if let route = entry.route {
                            NavigationLink(value: route) {
                                HistoryRowView(entry: entry, provider: provider(for: route))
                            }
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                Button("Remove", systemImage: "trash", role: .destructive) {
                                    library.removeHistoryEntry(entry)
                                }
                            }
                        } else {
                            HistoryRowView(entry: entry, provider: nil)
                                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                    Button("Remove", systemImage: "trash", role: .destructive) {
                                        library.removeHistoryEntry(entry)
                                    }
                                }
                        }
                    }
                }
            }
        }
        .overlay {
            if daySections.isEmpty {
                ContentUnavailableView("No reading history", systemImage: "clock.arrow.circlepath",
                                       description: Text("Chapters you read appear here."))
            }
        }
        .navigationTitle("History")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Clear", role: .destructive) {
                    confirmingClear = true
                }
                .disabled(entries.isEmpty)
            }
        }
        .confirmationDialog("Clear reading history?", isPresented: $confirmingClear) {
            Button("Clear History", role: .destructive) { library.clearHistory() }
        } message: {
            Text("Your read chapters and bookmarks will stay.")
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
}

private struct HistoryRowView: View {
    let entry: ReadingHistoryEntry
    let provider: (@Sendable () async throws -> any SourceServing)?
    @State private var cover: UIImage?

    var body: some View {
        HStack(spacing: 12) {
            CoverArtwork(image: cover, placeholderFont: .body)
                .frame(width: 44)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 3) {
                Text(entry.seriesTitle)
                    .font(.headline)
                    .lineLimit(2)
                HStack(spacing: 6) {
                    Text(entry.chapterName)
                        .lineLimit(1)
                    if entry.pageCount > 0 {
                        Text(verbatim: "·").accessibilityHidden(true)
                        Text(verbatim: PageIndicator.text(index: entry.lastPage, count: entry.pageCount))
                            .monospacedDigit()
                    }
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    Text(entry.sourceName)
                        .lineLimit(1)
                    Text(verbatim: "·").accessibilityHidden(true)
                    Text(entry.readAt, format: .dateTime.hour().minute())
                }
                .font(.caption)
                .foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
        .task(id: entry.cover) {
            guard let provider, let route = entry.route else { return }
            cover = await CoverCache.load(source: route.source.id, package: route.package,
                                          urlString: entry.cover, provider: provider)
        }
    }
}

#Preview {
    let library = try! LibraryStore(folder: URL.temporaryDirectory.appending(path: UUID().uuidString))
    return NavigationStack {
        HistoryView()
    }
    .environment(library)
    .modelContainer(library.database)
}
