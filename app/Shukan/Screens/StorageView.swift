// SPDX-License-Identifier: MPL-2.0
//
//  StorageView.swift
//  Shukan
//
//  Settings > Storage: what the app uses on this device, downloads by series (largest first)
//  with their chapters (largest first), and ways to free space: delete one chapter, one series,
//  read chapters or every download, and clear the cache.
//

import ImageIO
import ShukanBridge
import ShukanExtensions
import SwiftUI

/// Measured sizes, in bytes. Measuring walks folders, so it runs off the main actor.
struct StorageUsage: Sendable {
    var downloads: [UUID: Int64] = [:]
    var downloadsTotal: Int64 = 0
    var cache: Int64 = 0
    var data: Int64 = 0
    /// Local Files kept on this device, outside iCloud Drive.
    var localFiles: Int64 = 0
    var app: Int64 = 0
    var free: Int64?

    nonisolated static func measure(folders: [UUID: URL], downloadsRoot: URL) -> StorageUsage {
        var usage = StorageUsage()
        for (id, folder) in folders { usage.downloads[id] = size(of: folder) }
        usage.downloadsTotal = size(of: downloadsRoot)
        usage.cache = size(of: .cachesDirectory)
        // Everything else in the app's container: the library database, extensions, the
        // extension host's data and temporary files.
        let container = size(of: .homeDirectory)
        usage.localFiles = size(of: .documentsDirectory)
        usage.data = max(0, container - usage.cache - usage.downloadsTotal - usage.localFiles)
        usage.app = size(of: Bundle.main.bundleURL)
        let values = try? URL.homeDirectory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        usage.free = values?.volumeAvailableCapacityForImportantUsage
        return usage
    }

    nonisolated static func size(of folder: URL) -> Int64 {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey]
        guard let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: Array(keys),
                                                         options: [], errorHandler: { _, _ in true })
        else { return 0 }
        var total: Int64 = 0
        for case let file as URL in files {
            guard let values = try? file.resourceValues(forKeys: keys), values.isRegularFile == true
            else { continue }
            total += Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0)
        }
        return total
    }

    /// Removes everything in the caches folder. Each part (covers, repository indexes, reader
    /// pages, web data) is fetched again when it is next needed.
    nonisolated static func clearCache() {
        let fileManager = FileManager.default
        let items = (try? fileManager.contentsOfDirectory(at: .cachesDirectory, includingPropertiesForKeys: nil)) ?? []
        for item in items { try? fileManager.removeItem(at: item) }
    }
}

struct StorageView: View {
    @Environment(LibraryStore.self) private var library
    @AppStorage(ExtensionSettings.showAdultKey) private var showAdult = false
    @State private var usage: StorageUsage?
    @State private var readIDs: Set<UUID> = []
    @State private var expanded: Set<String> = []
    @State private var deletingSeries: SeriesGroup?
    @State private var confirmDeleteAll = false
    @State private var confirmDeleteRead = false
    @State private var clearingCache = false

    private var manager: DownloadManager { library.downloads }

    /// One series' downloads, largest chapter first.
    struct SeriesGroup: Identifiable {
        let id: String
        let series: SeriesRoute
        let title: String
        let items: [DownloadItem]
        let bytes: Int64
    }

    private var visibleItems: [DownloadItem] {
        let hidden = Set(library.extensions.installed.filter { $0.contentWarning.isAdult }.map(\.packageName))
        return manager.items.filter { showAdult || (!$0.series.adult && !hidden.contains($0.series.package)) }
    }

    private func bytes(_ item: DownloadItem) -> Int64 { usage?.downloads[item.id] ?? 0 }

    private var groups: [SeriesGroup] {
        let grouped = Dictionary(grouping: visibleItems) {
            "\($0.series.source.id.rawValue)\n\($0.series.package)\n\($0.series.manga.url)"
        }
        return grouped.map { key, items in
            let sorted = items.sorted {
                let (a, b) = (bytes($0), bytes($1))
                return a != b ? a > b : $0.chapter.url < $1.chapter.url
            }
            return SeriesGroup(id: key, series: sorted[0].series, title: sorted[0].title, items: sorted,
                               bytes: sorted.reduce(0) { $0 + bytes($1) })
        }
        .sorted {
            $0.bytes != $1.bytes ? $0.bytes > $1.bytes
                : $0.title.localizedStandardCompare($1.title) == .orderedAscending
        }
    }

    /// Re-measure when downloads are added, removed, finish or fail (a failure removes its pages).
    private var signature: [String] {
        manager.items.map { item in
            let phase = switch item.state {
            case .queued: "q"
            case .downloading: "d"
            case .failed: "f"
            case .complete: "c"
            }
            return "\(item.id)\(phase)"
        }
    }

    private var activeCount: Int {
        manager.items.count {
            switch $0.state {
            case .queued, .downloading: true
            default: false
            }
        }
    }

    var body: some View {
        List {
            overview
            cacheSection
            downloadsSection
            if !manager.items.isEmpty {
                Section {
                    Button("Delete Read Downloads", systemImage: "checkmark.circle") { confirmDeleteRead = true }
                        .disabled(readIDs.isEmpty)
                    Button(role: .destructive) {
                        confirmDeleteAll = true
                    } label: {
                        Label("Delete All Downloads", systemImage: "trash")
                            .foregroundStyle(.red)
                    }
                }
            }
        }
        .navigationTitle("Storage")
        .pushedScreen()
        .task(id: signature) { await refresh() }
        .refreshable { await refresh() }
        .confirmationDialog("Delete downloads for this series?", isPresented: deletingSeriesBinding,
                            titleVisibility: .visible, presenting: deletingSeries) { group in
            Button("Delete ^[\(group.items.count) Chapter](inflect: true)", role: .destructive) {
                manager.discardAll(series: group.series)
            }
        } message: { group in
            Text("“\(group.title)” stays in your library and reading progress is kept.")
        }
        .confirmationDialog("Delete all downloads?", isPresented: $confirmDeleteAll, titleVisibility: .visible) {
            Button("Delete All Downloads", role: .destructive) { manager.discardAll() }
        } message: {
            Text("Every downloaded chapter is removed and waiting downloads are cancelled. Reading progress is kept.")
        }
        .confirmationDialog("Delete read downloads?", isPresented: $confirmDeleteRead, titleVisibility: .visible) {
            Button("Delete ^[\(readIDs.count) Chapter](inflect: true)", role: .destructive) {
                for item in manager.items where readIDs.contains(item.id) { manager.discard(item) }
            }
        } message: {
            Text("Downloaded chapters marked as read are removed.")
        }
    }

    // MARK: Sections

    private var overview: some View {
        Section {
            UsageBar(segments: segments)
                .padding(.vertical, 6)
            ForEach(segments) { segment in
                LabeledContent {
                    Text(segment.bytes, format: .byteCount(style: .file))
                } label: {
                    Label {
                        Text(segment.name)
                    } icon: {
                        Circle().fill(segment.color).frame(width: 10, height: 10)
                    }
                }
            }
        } header: {
            Text("Used by Shūkan")
        } footer: {
            if let free = usage?.free {
                Text("\(Text(free, format: .byteCount(style: .file))) available on this device.")
            }
        }
    }

    private var segments: [StorageSegment] {
        guard let usage else { return [] }
        return [
            StorageSegment(id: "app", name: "App", bytes: usage.app, color: .gray),
            StorageSegment(id: "data", name: "Library & Data", bytes: usage.data, color: .blue),
            StorageSegment(id: "downloads", name: "Downloads", bytes: usage.downloadsTotal, color: .green),
            StorageSegment(id: "local", name: "Local Files", bytes: usage.localFiles, color: .purple),
            StorageSegment(id: "cache", name: "Cache", bytes: usage.cache, color: .orange),
        ]
    }

    private var cacheSection: some View {
        Section {
            LabeledContent("Cache") {
                if let usage {
                    Text(usage.cache, format: .byteCount(style: .file))
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            Button("Clear Cache", systemImage: "trash") {
                Task { await clearCache() }
            }
            .disabled(clearingCache || usage?.cache == 0)
        } footer: {
            Text("Cover images, repository indexes and temporary reader pages. They are downloaded again when needed. Downloads and your library are not affected.")
        }
    }

    @ViewBuilder private var downloadsSection: some View {
        Section {
            if activeCount > 0 {
                NavigationLink {
                    DownloadsView()
                } label: {
                    LabeledContent("Download Queue") { Text(activeCount, format: .number) }
                }
            }
            ForEach(groups) { group in
                DisclosureGroup(isExpanded: expandedBinding(group.id)) {
                    ForEach(group.items) { item in
                        chapterRow(item)
                    }
                } label: {
                    seriesRow(group)
                }
            }
            if visibleItems.isEmpty {
                Text("No downloads")
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Downloads")
        } footer: {
            Text("Chapters can be downloaded from series in your library. Swipe left on a chapter to delete it.")
        }
    }

    private func seriesRow(_ group: SeriesGroup) -> some View {
        let entry = libraryEntry(for: group.series)
        let firstPage = group.items.first { Self.isComplete($0.state) }.map(Self.firstPage)
        return HStack(spacing: 12) {
            StorageThumbnail(entry: entry, file: firstPage)
            VStack(alignment: .leading, spacing: 2) {
                Text(group.title)
                    .fontWeight(.medium)
                    .lineLimit(2)
                Group {
                    if entry == nil {
                        Text("^[\(group.items.count) chapter](inflect: true) · Not in library")
                    } else {
                        Text("^[\(group.items.count) chapter](inflect: true)")
                    }
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Text(group.bytes, format: .byteCount(style: .file))
                .font(.callout)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button("Delete", systemImage: "trash") { deletingSeries = group }
                .tint(.red)
        }
        .contextMenu {
            Button("Delete Downloads", systemImage: "trash", role: .destructive) { deletingSeries = group }
        }
    }

    private func chapterRow(_ item: DownloadItem) -> some View {
        HStack(spacing: 12) {
            StorageThumbnail(entry: nil, file: Self.isComplete(item.state) ? Self.firstPage(item) : nil)
            VStack(alignment: .leading, spacing: 2) {
                Text(ReaderRoute.title(of: item.readerRoute.row))
                    .lineLimit(2)
                switch item.state {
                case .complete:
                    if item.record.pageCount > 0 {
                        Text("^[\(item.record.pageCount) page](inflect: true)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                case .queued:
                    Text("Waiting").font(.caption).foregroundStyle(.secondary)
                case .downloading:
                    Text("Downloading…").font(.caption).foregroundStyle(.secondary)
                case .failed:
                    Text("Download failed").font(.caption).foregroundStyle(.orange)
                }
            }
            Spacer(minLength: 8)
            Text(bytes(item), format: .byteCount(style: .file))
                .font(.callout)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
        .accessibilityElement(children: .combine)
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button("Delete", systemImage: "trash", role: .destructive) { manager.discard(item) }
        }
        .contextMenu {
            Button("Delete Download", systemImage: "trash", role: .destructive) { manager.discard(item) }
        }
    }

    // MARK: Helpers

    private func libraryEntry(for series: SeriesRoute) -> LibraryEntry? {
        let source = series.source.id.rawValue
        return library.contents.items.first {
            $0.key.sourceID == source && $0.key.seriesURL == series.manga.url
                && ($0.package == series.package || $0.package.isEmpty || series.package.isEmpty)
        }?.entry
    }

    private static func firstPage(_ item: DownloadItem) -> URL {
        item.files.folder.appending(path: "0.img")
    }

    private static func seriesKey(_ item: DownloadItem) -> LibraryStore.SeriesKey {
        .init(sourceID: item.series.source.id.rawValue, seriesURL: item.series.manga.url)
    }

    private static func isComplete(_ state: DownloadState) -> Bool {
        if case .complete = state { return true }
        return false
    }

    private var deletingSeriesBinding: Binding<Bool> {
        Binding(get: { deletingSeries != nil }, set: { if !$0 { deletingSeries = nil } })
    }

    private func expandedBinding(_ id: String) -> Binding<Bool> {
        Binding(get: { expanded.contains(id) },
                set: { if $0 { expanded.insert(id) } else { expanded.remove(id) } })
    }

    private func refresh() async {
        let folders = Dictionary(uniqueKeysWithValues: manager.items.map { ($0.id, $0.files.folder) })
        let root = manager.root
        let measured = await Task.detached(priority: .userInitiated) {
            StorageUsage.measure(folders: folders, downloadsRoot: root)
        }.value
        guard !Task.isCancelled else { return }
        usage = measured
        let complete = manager.items.filter { Self.isComplete($0.state) }
        library.progress.load(complete.map(Self.seriesKey))
        readIDs = Set(complete.filter { item in
            library.progress.series(Self.seriesKey(item)).chapters[item.chapter.url]?.isRead == true
        }.map(\.id))
    }

    private func clearCache() async {
        clearingCache = true
        CoverCache.cache.removeAllObjects()
        URLCache.shared.removeAllCachedResponses()
        await Task.detached(priority: .userInitiated) { StorageUsage.clearCache() }.value
        await refresh()
        clearingCache = false
    }
}

private struct StorageSegment: Identifiable {
    let id: String
    let name: LocalizedStringKey
    let bytes: Int64
    let color: Color
}

/// A stacked bar of the storage parts, each at least a sliver wide so small parts stay visible.
private struct UsageBar: View {
    let segments: [StorageSegment]

    var body: some View {
        let total = max(segments.reduce(0) { $0 + $1.bytes }, 1)
        GeometryReader { proxy in
            let spacing = 2.0
            let usable = max(proxy.size.width - spacing * Double(max(segments.count - 1, 0)), 0)
            HStack(spacing: spacing) {
                ForEach(segments) { segment in
                    segment.color
                        .frame(width: max(usable * Double(segment.bytes) / Double(total), segment.bytes > 0 ? 3 : 0))
                }
                Spacer(minLength: 0)
            }
        }
        .frame(height: 14)
        .background(.quaternary)
        .clipShape(.capsule)
        .accessibilityHidden(true)
    }
}

/// A small image filling its box without cropping: the series cover or a chapter's first page.
private struct StorageThumbnail: View {
    let entry: LibraryEntry?
    let file: URL?
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 4).fill(.quaternary)
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
            } else {
                Image(systemName: "book.closed")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 36, height: 50)
        .clipShape(.rect(cornerRadius: 4))
        .accessibilityHidden(true)
        .task(id: TaskKey(cover: entry?.cachedCoverURL, file: file)) {
            if let entry, let saved = await LibraryCovers.image(of: entry) {
                image = saved.image
            } else if let file, !Task.isCancelled {
                image = await Task.detached(priority: .utility) { Self.thumbnail(file) }.value
            }
        }
    }

    private struct TaskKey: Hashable {
        let cover: String?
        let file: URL?
    }

    nonisolated private static func thumbnail(_ file: URL) -> UIImage? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 150,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return UIImage(cgImage: image)
    }
}
