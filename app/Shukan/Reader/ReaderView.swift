//
//  ReaderView.swift
//  Shukan
//

import ShukanBridge
import SwiftUI

extension ReaderBackground {
    var color: UIColor {
        switch self {
        case .black: .black
        case .darkGray: .darkGray
        case .white: .white
        }
    }
}

/// The idle timer is shared across windows. Only the last active reader restores it.
@MainActor private enum ReaderWakeLock {
    static var count = 0
    static var original = false

    static func update(_ enabled: Bool) {
        if enabled {
            if count == 0 { original = UIApplication.shared.isIdleTimerDisabled }
            count += 1
            UIApplication.shared.isIdleTimerDisabled = true
        } else {
            count -= 1
            if count == 0 { UIApplication.shared.isIdleTimerDisabled = original }
        }
    }
}

struct ReaderView: View {
    private var preferences: SeriesPreferences
    @State private var editingSettings = false
    @State private var keepingAwake = false
    @State private var model: ReaderModel
    /// The page under the slider's thumb while it is dragged; the reader jumps there on release.
    @State private var scrubIndex: Double?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase

    init(route: ReaderRoute,
         backend: @escaping @Sendable () async throws -> ReaderBackend = ReaderBackend.live,
         store: LibraryStore? = nil) {
        preferences = SeriesPreferences(route.series)
        _model = State(initialValue: ReaderModel(route: route, backend: backend, store: store))
    }

    private var showsControls: Bool { model.chromeVisible || model.phase != .reading }

    var body: some View {
        ZStack {
            Color(uiColor: model.settings.background.color).ignoresSafeArea()
            content
        }
        .overlay(alignment: .top) {
            if showsControls { topBar.transition(.move(edge: .top).combined(with: .opacity)) }
        }
        .overlay(alignment: .bottom) {
            if model.phase == .reading { bottomBar }
        }
        .animation(.easeInOut(duration: 0.2), value: model.chromeVisible)
        .onGeometryChange(for: Bool.self) { $0.size.width > $0.size.height } action: { model.setLandscape($0) }
        .statusBarHidden(!showsControls)
        .persistentSystemOverlays(showsControls ? .automatic : .hidden)
        .environment(\.colorScheme, model.settings.background == .white ? .light : .dark)
        .sheet(isPresented: $editingSettings) {
            if let series = model.route.series { SeriesReaderSettings(series) }
        }
        .onChange(of: preferences.resolved, initial: true) { _, settings in model.apply(settings) }
        .task { model.start() }
        .onChange(of: scenePhase == .active && model.phase == .reading && model.settings.keepAwake,
                  initial: true) { _, enabled in setAwake(enabled) }
        .onChange(of: scenePhase) {
            if scenePhase != .active { model.flushProgress() }
        }
        .onDisappear {
            setAwake(false)
            model.close()
        }
    }

    private func setAwake(_ enabled: Bool) {
        guard enabled != keepingAwake else { return }
        keepingAwake = enabled
        ReaderWakeLock.update(enabled)
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .loading:
            ProgressView("Loading pages…")
                .tint(.primary)
        case .failed(let message):
            ContentUnavailableView {
                Label("Couldn't open this chapter", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                Button("Try Again") { model.retry() }
                    .buttonStyle(.borderedProminent)
            }
        case .empty:
            ContentUnavailableView {
                Label("No pages", systemImage: "doc")
            } description: {
                Text("This source listed no pages for this chapter.")
            } actions: {
                if model.hasNext {
                    Button("Read Next Chapter") { model.open(.next) }
                        .buttonStyle(.borderedProminent)
                }
                if model.hasPrevious {
                    Button("Read Previous Chapter") { model.open(.previous) }
                }
            }
        case .reading:
            Group {
                if model.mode.isPaged {
                    ReaderPager(model: model, chaptersRevision: model.chaptersRevision, scaling: model.settings.scaling, pairing: model.pairing, spreadsRevision: model.spreadsRevision)
                } else {
                    ReaderWebtoon(model: model, chaptersRevision: model.chaptersRevision)
                }
            }
            // A new pager or strip for each mode and chapter.
            .id(ContentID(mode: model.mode, chapter: model.chapterGeneration, pairing: model.pairing))
            .ignoresSafeArea()
                .accessibilityAction(named: Text(model.chromeVisible ? "Hide Controls" : "Show Controls")) {
                    model.chromeVisible.toggle()
                }
        }
    }

    private var topBar: some View {
        HStack(spacing: 12) {
            Button {
                dismiss()
            } label: {
                Label("Close", systemImage: "xmark")
                    .labelStyle(.iconOnly)
                    .font(.title3)
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)

            VStack(alignment: .leading, spacing: 1) {
                Text(model.route.seriesTitle)
                    .font(.headline)
                    .lineLimit(1)
                Text(model.chapterTitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)

            if model.canPersist {
                Button {
                    model.toggleBookmark()
                } label: {
                    Label(model.isBookmarked ? "Remove Bookmark" : "Bookmark Chapter",
                          systemImage: model.isBookmarked ? "bookmark.fill" : "bookmark")
                        .labelStyle(.iconOnly)
                        .font(.title3)
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
            }

            Button {
                editingSettings = true
            } label: {
                Label("Reader Settings", systemImage: "slider.horizontal.3")
                    .labelStyle(.iconOnly)
                    .font(.title3)
                    .frame(width: 44, height: 44)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .disabled(model.route.series == nil)
            .accessibilityValue(Text(Self.title(of: model.mode)))
        }
        // Beside the window's own buttons on iPad, which would otherwise cover Close.
        .containerCornerOffset(.leading, sizeToFit: true)
        .padding(.horizontal)
        .padding(.vertical, 8)
        .foregroundStyle(.primary)
        .background(.regularMaterial, ignoresSafeAreaEdges: .top)
    }

    private var bottomBar: some View {
        VStack(spacing: 10) {
            if model.chromeVisible, model.pageCount > 1 {
                Slider(value: Binding(
                    get: { scrubIndex ?? Double(model.currentIndex) },
                    set: { scrubIndex = $0 }
                ), in: 0...Double(model.pageCount - 1), step: 1) {
                    Text("Page")
                } onEditingChanged: { editing in
                    if !editing, let scrubIndex {
                        model.show(Int(scrubIndex.rounded()))
                        self.scrubIndex = nil
                    }
                }
                // In right-to-left reading page 1 is at the right end, as the pages run.
                .environment(\.layoutDirection, model.mode.sliderIsRightToLeft ? .rightToLeft : .leftToRight)
                .accessibilityValue(Text(indicator))
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .glassEffect(in: .capsule)
                .padding(.horizontal)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if model.settings.pageNumber || model.chromeVisible {
                Text(verbatim: indicator)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(.black.opacity(0.55), in: .capsule)
                    .accessibilityLabel(Text("Page \(shownIndex + 1) of \(model.pageCount)"))
            }
        }
        .padding(.bottom, 6)
    }

    private struct ContentID: Hashable {
        let mode: ReadingMode
        let chapter: Int
        let pairing: PagePairing
    }

    nonisolated static func title(of mode: ReadingMode) -> LocalizedStringKey {
        switch mode {
        case .rightToLeft: "Right to Left"
        case .leftToRight: "Left to Right"
        case .vertical: "Vertical"
        case .webtoon: "Webtoon"
        }
    }

    private var shownIndex: Int { scrubIndex.map { Int($0.rounded()) } ?? model.currentIndex }

    private var indicator: String {
        let pages = model.spread(at: shownIndex)
        if pages.count == 2 { return "\(pages.lowerBound + 1)–\(pages.upperBound + 1) / \(model.pageCount)" }
        return PageIndicator.text(index: shownIndex, count: model.pageCount)
    }
}

#Preview {
    struct PreviewImages: PageImageProvider {
        func image(for page: PageRef, saveTo destination: URL) async throws -> PageImage {
            try await Task.sleep(for: .milliseconds(300))
            let renderer = UIGraphicsImageRenderer(size: CGSize(width: 600, height: 900))
            let data = renderer.pngData { context in
                UIColor(hue: CGFloat(page.page.index) / 8, saturation: 0.5, brightness: 0.8, alpha: 1).setFill()
                context.fill(CGRect(x: 0, y: 0, width: 600, height: 900))
                ("\(page.page.index + 1)" as NSString).draw(at: CGPoint(x: 260, y: 400),
                    withAttributes: [.font: UIFont.boldSystemFont(ofSize: 96)])
            }
            try data.write(to: destination)
            return PageImage(file: destination, contentType: "image/png", cacheKey: page.cacheKey)
        }
    }
    let source = SourceInfo(id: "1", name: "Example Source", lang: "en", supportsLatest: true,
                            baseUrl: nil, isConfigurable: false)
    let row = ChapterRow(position: 1, chapter: Chapter(url: "/c/1", name: "Chapter 1", chapterNumber: 1))
    let rows = [ChapterRow(position: 0, chapter: Chapter(url: "/c/2", name: "Chapter 2", chapterNumber: 2)), row]
    return ReaderView(route: ReaderRoute(source: source, seriesTitle: "Example Series", row: rows[1], chapters: rows)) {
        ReaderBackend(pages: { _, _ in (0..<8).map { Page(index: $0, url: "/p/\($0)") } }, images: PreviewImages())
    }
}
