//
//  DownloadsView.swift
//  Shukan
//
//  The download queue, opened from Browse: every chapter the user or a library update queued, in
//  queue order, with its state. Waiting and running downloads can be cancelled, failed ones retried,
//  and finished or failed ones deleted. A finished chapter opens in the normal reader, which
//  keeps reading progress and history in the library as usual.
//

import ShukanBridge
import ShukanExtensions
import SwiftUI

struct DownloadsView: View {
    @Environment(LibraryStore.self) private var library
    @AppStorage(ExtensionSettings.showAdultKey) private var showAdult = false
    private var visibleItems: [DownloadItem] {
        let hidden = Set(library.extensions.installed.filter { $0.contentWarning.isAdult }.map(\.packageName))
        return manager.items.filter { showAdult || (!$0.series.adult && !hidden.contains($0.series.package)) }
    }
    @State private var reading: ReaderRoute?
    @State private var deleting: DownloadItem?

    private var manager: DownloadManager { library.downloads }

    var body: some View {
        List {
            ForEach(visibleItems) { item in
                row(item)
            }
        }
        .overlay {
            if visibleItems.isEmpty {
                ContentUnavailableView {
                    Label("No downloads", systemImage: "arrow.down.circle")
                } description: {
                    Text("Download chapters from a series' chapter list to read them offline.")
                }
            }
        }
        .navigationTitle("Downloads")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("Delete download?", isPresented: deletingBinding, presenting: deleting) { item in
            Button("Delete Download", role: .destructive) { manager.delete(item) }
        } message: { _ in
            Text("The chapter's downloaded pages are removed. Reading progress is kept.")
        }
        .fullScreenCover(item: $reading) { readerRoute in
            ReaderView(route: readerRoute, backend: { throw LibrarySourceUnavailable() }, store: library)
        }
    }

    private var deletingBinding: Binding<Bool> {
        Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })
    }

    @ViewBuilder
    private func row(_ item: DownloadItem) -> some View {
        let isComplete = Self.isComplete(item.state)
        Button {
            if isComplete { reading = item.readerRoute }
        } label: {
            DownloadRowView(item: item, waiting: waitingText(item))
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityHint(isComplete ? Text("Opens the reader") : Text(""))
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            actions(for: item, swipe: true)
        }
        .contextMenu {
            actions(for: item, swipe: false)
        }
    }

    private func waitingText(_ item: DownloadItem) -> LocalizedStringKey {
        guard manager.isHeld(item) else { return "Waiting" }
        return manager.waitsForWiFi ? "Waiting for Wi-Fi" : "Waiting for a connection"
    }

    private static func isComplete(_ state: DownloadState) -> Bool {
        if case .complete = state { return true }
        return false
    }

    /// Row actions. Swipe buttons take no destructive role, so the list never animates a row
    /// away before the manager has changed it; the manager's `items` drive what is shown.
    @ViewBuilder
    private func actions(for item: DownloadItem, swipe: Bool) -> some View {
        let role: ButtonRole? = swipe ? nil : .destructive
        switch item.state {
        case .queued, .downloading:
            Button("Cancel Download", systemImage: "xmark.circle", role: role) {
                manager.cancel(item)
            }
            .tint(.red)
            if manager.isHeld(item), manager.waitsForWiFi {
                Button("Download Now", systemImage: "arrow.down.circle") { manager.downloadNow(item) }
                    .tint(.blue)
            }
        case .failed:
            Button("Delete Download", systemImage: "trash", role: role) {
                manager.delete(item)
            }
            .tint(.red)
            Button("Try Again", systemImage: "arrow.clockwise") { manager.retry(item) }
                .tint(.blue)
        case .complete:
            if !swipe {
                Button("Read", systemImage: "book") { reading = item.readerRoute }
            }
            Button("Delete Download", systemImage: "trash", role: role) {
                deleting = item
            }
            .tint(.red)
        }
    }

}

/// One download: series title, chapter title, and its state.
private struct DownloadRowView: View {
    let item: DownloadItem
    let waiting: LocalizedStringKey

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(ReaderRoute.title(of: item.readerRoute.row))
                    .fontWeight(.medium)
                    .lineLimit(1)
                Text(item.title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                status
                    .font(.caption)
            }
            Spacer(minLength: 0)
            DownloadStateIcon(state: item.state).accessibilityHidden(true)
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var status: some View {
        switch item.state {
        case .queued:
            Text(waiting).foregroundStyle(.secondary)
        case .downloading(let completed, let total):
            if total > 0 {
                VStack(alignment: .leading, spacing: 3) {
                    ProgressView(value: Double(min(completed, total)), total: Double(total))
                    Text("Page \(min(completed, total)) of \(total)").foregroundStyle(.secondary)
                }
            } else {
                Text("Downloading…").foregroundStyle(.secondary)
            }
        case .failed(let message):
            Text(message).foregroundStyle(.orange).lineLimit(2)
        case .complete:
            Text("Downloaded").foregroundStyle(.secondary)
        }
    }
}

/// A small symbol for a download's state, shared by the queue and chapter rows.
struct DownloadStateIcon: View {
    let state: DownloadState

    var body: some View {
        switch state {
        case .queued:
            Image(systemName: "clock")
                .foregroundStyle(.secondary)
                .accessibilityLabel(Text("Waiting to download"))
        case .downloading(let completed, let total):
            if total > 0 {
                ProgressView(value: Double(min(completed, total)), total: Double(total))
                    .progressViewStyle(.circular)
                    .controlSize(.small)
                    .accessibilityLabel(Text("Downloading"))
                    .accessibilityValue(Text("Page \(min(completed, total)) of \(total)"))
            } else {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel(Text("Downloading"))
            }
        case .failed:
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
                .accessibilityLabel(Text("Download failed"))
        case .complete:
            Image(systemName: "arrow.down.circle.fill")
                .foregroundStyle(.tint)
                .accessibilityLabel(Text("Downloaded"))
        }
    }
}

/// The download control at the end of a chapter row: starts a download, or shows its state.
/// Tapping a waiting or running download cancels it, and a failed one tries again; deleting a
/// finished download is in the row's menu.
struct ChapterDownloadButton: View {
    @Environment(LibraryStore.self) private var library
    let item: DownloadItem?
    let download: () -> Void

    var body: some View {
        Group {
            if let item {
                let manager = library.downloads
                switch item.state {
                case .queued, .downloading:
                    Button { manager.cancel(item) } label: { DownloadStateIcon(state: item.state) }
                        .accessibilityHint(Text("Cancels the download"))
                case .failed:
                    Button { manager.retry(item) } label: { DownloadStateIcon(state: item.state) }
                        .accessibilityHint(Text("Tries the download again"))
                case .complete:
                    DownloadStateIcon(state: item.state)
                }
            } else {
                Button(action: download) {
                    Image(systemName: "arrow.down.circle")
                        .foregroundStyle(.secondary)
                }
                .accessibilityLabel(Text("Download"))
            }
        }
        .buttonStyle(.borderless)
        .frame(width: 28, height: 28)
        .contentShape(.rect)
    }
}
