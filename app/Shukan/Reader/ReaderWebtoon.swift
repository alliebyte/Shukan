//
//  ReaderWebtoon.swift
//  Shukan
//
//  The webtoon reader mode (M10): every page of the chapter one under the other, full width, in
//  one continuous vertical scroll, for long-strip comics. A card above the first page and below
//  the last names the chapter further on, with a button to open it; pulling on past either end
//  and letting go opens it too.
//
//  - Each page takes its height from its image's size, read from the file header as soon as the
//    file arrives; until then it is one screen tall. When a page above the screen changes height,
//    the strip is moved by the same amount so the page being read stays still.
//  - Only the pages on screen and the ones either side are decoded and kept in memory.
//  - The page indicator follows the page in the middle of the screen; the slider jumps to the
//    top of a page.
//  - Tap zones are L-shaped (`ReaderTapZone`): forward or back by most of a screen, middle shows
//    or hides the controls. Pinch zooms the whole strip (up to 3×); double-tap zooms in or out.
//

import ImageIO
import ShukanBridge
import SwiftUI
import UIKit

struct ReaderWebtoon: UIViewControllerRepresentable {
    let model: ReaderModel
    let chaptersRevision: Int

    func makeUIViewController(context: Context) -> WebtoonViewController {
        let controller = WebtoonViewController(model: model)
        model.onPageStateChange.install(owner: controller) { [weak controller] index in controller?.refresh(index) }
        return controller
    }

    func updateUIViewController(_ controller: WebtoonViewController, context: Context) {
        controller.applyAppearance()
        controller.syncChaptersRevision(chaptersRevision)
        // A jump made outside the strip (the slider) scrolls it to that page.
        controller.follow(model.currentIndex)
    }

    static func dismantleUIViewController(_ controller: WebtoonViewController, coordinator: ()) {
        controller.dismantle()
    }
}

final class WebtoonViewController: UIViewController, UIScrollViewDelegate {
    private let model: ReaderModel
    private let scrollView = UIScrollView()
    /// Holds every page and the two transition cards; the scroll view zooms it.
    private let strip = UIView()
    private var pageViews: [WebtoonPageView] = []
    private var topCard: UIView?
    private var bottomCard: UIView?
    /// Each page's height for its width, once its image's size is known.
    private var aspects: [CGFloat?]
    /// The width the strip is laid out for (the scroll view's width at zoom 1).
    private var stripWidth: CGFloat = 0
    /// The scroll view's size the strip was last laid out for.
    private var laidOutSize: CGSize = .zero
    /// The page last reported to the model (or jumped to for it).
    private var reportedIndex: Int
    /// Scroll to this page (bottom aligned when `true`) at the first layout.
    private var pendingJump: (index: Int, alignBottom: Bool)?
    /// Keeps this page's end at the bottom of the screen while pages change height, until the
    /// reader moves (the chapter was opened at its end, going back from the next one).
    private var pinnedToEnd: Int?
    /// True while `step(forward:animated:)` is programmatically scrolling for a tap/VoiceOver turn.
    private var isStepping = false
    private var dismantled = false
    private var observedChaptersRevision: Int
    /// Distance pulled past either end that, on letting go, opens the chapter further on.
    private let pullDistance: CGFloat = 80

    init(model: ReaderModel) {
        self.model = model
        self.observedChaptersRevision = model.chaptersRevision
        aspects = Array(repeating: nil, count: model.pageCount)
        reportedIndex = model.currentIndex
        // A chapter reached by going back opens at its last page: show that page's end.
        pendingJump = (model.currentIndex, model.startAtEnd)
        super.init(nibName: nil, bundle: nil)
    }

    func syncChaptersRevision(_ revision: Int) {
        guard revision != observedChaptersRevision else { return }
        observedChaptersRevision = revision
        guard !dismantled, isViewLoaded else { return }
        let oldTop = topCard
        let oldBottom = bottomCard
        let rawAnchor = currentAnchor()
        oldTop?.removeFromSuperview()
        oldBottom?.removeFromSuperview()
        let top = ReaderTransitionView(direction: .previous, model: model)
        let bottom = ReaderTransitionView(direction: .next, model: model)
        [top, bottom].forEach(strip.addSubview)
        topCard = top
        bottomCard = bottom
        let mappedAnchor: Anchor? = rawAnchor.map { anchor in
            if anchor.view === oldTop { return Anchor(view: top, fraction: anchor.fraction) }
            if anchor.view === oldBottom { return Anchor(view: bottom, fraction: anchor.fraction) }
            return anchor
        }
        layoutStrip(keeping: mappedAnchor)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func dismantle() {
        dismantled = true
        model.onPageStateChange.remove(owner: self)
        pageViews.forEach { $0.release() }
    }

    override func loadView() {
        let root = AccessibleTurnView(mode: .webtoon)
        root.onTurn = { [weak self] forward in self?.step(forward: forward, animated: false) ?? false }
        view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        applyAppearance()
        scrollView.frame = view.bounds
        scrollView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        scrollView.delegate = self
        scrollView.minimumZoomScale = 1
        scrollView.maximumZoomScale = 3
        scrollView.alwaysBounceVertical = true
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.contentInsetAdjustmentBehavior = .never
        view.addSubview(scrollView)
        scrollView.addSubview(strip)

        let top = ReaderTransitionView(direction: .previous, model: model)
        let bottom = ReaderTransitionView(direction: .next, model: model)
        [top, bottom].forEach(strip.addSubview)
        topCard = top
        bottomCard = bottom
        for index in 0..<model.pageCount {
            let page = WebtoonPageView(index: index, model: model)
            page.onSize = { [weak self] index, aspect in self?.setAspect(aspect, of: index) }
            pageViews.append(page)
            strip.addSubview(page)
        }

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(doubleTapped(_:)))
        doubleTap.numberOfTapsRequired = 2
        scrollView.addGestureRecognizer(doubleTap)
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
        tap.require(toFail: doubleTap)
        scrollView.addGestureRecognizer(tap)

        for index in 0..<model.pageCount { refresh(index) }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let size = scrollView.bounds.size
        guard size.width > 0, size.height > 0, size != laidOutSize else { return }
        // First layout, the screen turned, or the window was resized: lay out again on the same
        // page (placeholder and card heights follow the screen's height). A new width also
        // resets the zoom, since the strip is laid out for the width at zoom 1.
        let anchor = stripWidth > 0 ? currentAnchor() : nil
        if size.width != laidOutSize.width {
            scrollView.setZoomScale(1, animated: false)
            stripWidth = size.width
        }
        laidOutSize = size
        layoutStrip(keeping: anchor)
        if let jump = pendingJump {
            pendingJump = nil
            pinnedToEnd = jump.alignBottom ? jump.index : nil
            scroll(toPage: jump.index, alignBottom: jump.alignBottom)
        } else if let pinned = pinnedToEnd {
            scroll(toPage: pinned, alignBottom: true)
        }
        updateVisible(userInitiated: false)
    }

    // MARK: Layout

    private var screenHeight: CGFloat { max(scrollView.bounds.height, 1) }

    private var cardHeight: CGFloat { max(screenHeight * 0.45, 280) }

    private var padding: CGFloat = 0
    private var pageWidth: CGFloat { max(1, stripWidth - 2 * padding) }

    func applyAppearance() {
        view.backgroundColor = model.settings.background.color
        let next = CGFloat(model.settings.padding.rawValue)
        guard next != padding else { return }
        padding = next
        relayoutPages()
    }

    private func pageHeight(_ index: Int) -> CGFloat {
        if let aspect = aspects[index] { return max(pageWidth * aspect, 1) }
        return screenHeight
    }

    /// Where a point of the strip (unzoomed) is reading: the view it falls in and how far down
    /// that view, as a fraction of its height.
    private struct Anchor {
        let view: UIView
        let fraction: CGFloat
    }

    private func currentAnchor() -> Anchor? {
        let zoom = scrollView.zoomScale
        let top = scrollView.contentOffset.y / zoom
        let views: [UIView] = [topCard].compactMap { $0 } + pageViews + [bottomCard].compactMap { $0 }
        guard let view = views.first(where: { $0.frame.maxY > top }) ?? views.last,
              view.frame.height > 0 else { return nil }
        return Anchor(view: view, fraction: (top - view.frame.minY) / view.frame.height)
    }

    /// Places the cards and pages one under the other; with `anchor`, then scrolls so the same
    /// spot of the same view is at the top of the screen as before.
    private func layoutStrip(keeping anchor: Anchor?) {
        guard stripWidth > 0 else { return }
        var y: CGFloat = 0
        topCard?.frame = CGRect(x: 0, y: y, width: stripWidth, height: cardHeight)
        y += cardHeight
        for (index, page) in pageViews.enumerated() {
            let height = pageHeight(index)
            page.frame = CGRect(x: padding, y: y, width: pageWidth, height: height)
            y += height
        }
        bottomCard?.frame = CGRect(x: 0, y: y, width: stripWidth, height: cardHeight)
        y += cardHeight
        let zoom = scrollView.zoomScale
        strip.bounds = CGRect(x: 0, y: 0, width: stripWidth, height: y)
        strip.center = CGPoint(x: stripWidth * zoom / 2, y: y * zoom / 2)
        scrollView.contentSize = CGSize(width: stripWidth * zoom, height: y * zoom)
        if let anchor {
            let top = anchor.view.frame.minY + anchor.fraction * anchor.view.frame.height
            setOffset(y: top * zoom)
        }
    }

    private var maxOffset: CGFloat { max(scrollView.contentSize.height - scrollView.bounds.height, 0) }

    @discardableResult
    private func setOffset(y: CGFloat, animated: Bool = false) -> Bool {
        let clamped = min(max(y, 0), maxOffset)
        let moved = abs(clamped - scrollView.contentOffset.y) > 0.5
        let point = CGPoint(x: scrollView.contentOffset.x, y: clamped)
        if animated {
            scrollView.setContentOffset(point, animated: true)
        } else {
            scrollView.contentOffset = point
        }
        return moved
    }

    private func scroll(toPage index: Int, alignBottom: Bool) {
        guard pageViews.indices.contains(index) else { return }
        let frame = pageViews[index].frame
        let zoom = scrollView.zoomScale
        setOffset(y: alignBottom ? frame.maxY * zoom - scrollView.bounds.height : frame.minY * zoom)
    }

    private func setAspect(_ aspect: CGFloat, of index: Int) {
        guard aspects.indices.contains(index), aspects[index] != aspect, aspect.isFinite, aspect > 0 else { return }
        aspects[index] = aspect
        relayoutPages()
    }

    private func relayoutPages() {
        guard stripWidth > 0 else { return }
        // Keeps what is being read still while a page above it grows or shrinks. While a jump to a
        // page waits for the first layout there is nothing to keep.
        if let pinned = pinnedToEnd {
            layoutStrip(keeping: nil)
            scroll(toPage: pinned, alignBottom: true)
        } else {
            layoutStrip(keeping: currentAnchor())
        }
        updateVisible(userInitiated: false)
    }

    // MARK: Following the model

    func refresh(_ index: Int) {
        guard !dismantled, pageViews.indices.contains(index) else { return }
        pageViews[index].apply(load: isNearScreen(index))
    }

    /// Jumps to page `index` if it is not the page this strip last reported (the slider moved).
    func follow(_ index: Int) {
        guard !dismantled, index != reportedIndex, pageViews.indices.contains(index) else { return }
        reportedIndex = index
        pinnedToEnd = nil
        guard stripWidth > 0 else {
            pendingJump = (index, false)
            return
        }
        scrollView.setContentOffset(scrollView.contentOffset, animated: false) // stops a fling
        scroll(toPage: index, alignBottom: false)
        updateVisible(userInitiated: false)
    }

    /// The pages on screen, and the one in the middle of it. `intersecting` is `nil` when only
    /// a transition card is visible (no page intersects the viewport).
    private func visiblePages() -> (current: Int, visible: ClosedRange<Int>, intersecting: ClosedRange<Int>?)? {
        guard !pageViews.isEmpty, stripWidth > 0 else { return nil }
        let zoom = scrollView.zoomScale
        let top = scrollView.contentOffset.y / zoom
        let bottom = top + scrollView.bounds.height / zoom
        let middle = (top + bottom) / 2
        var first: Int?
        var last: Int?
        for (index, page) in pageViews.enumerated() where page.frame.maxY > top && page.frame.minY < bottom {
            if first == nil { first = index }
            last = index
        }
        let current: Int
        if let hit = pageViews.firstIndex(where: { $0.frame.minY <= middle && $0.frame.maxY > middle }) {
            current = hit
        } else {
            // The middle of the screen is on a card: the page next to it.
            current = middle < (pageViews.first?.frame.minY ?? 0) ? 0 : pageViews.count - 1
        }
        let intersecting: ClosedRange<Int>? = if let first, let last { first...last } else { nil }
        let visible = intersecting ?? (current...current)
        return (current, visible, intersecting)
    }

    private var lastVisible: ClosedRange<Int>?
    private var lastIntersecting: ClosedRange<Int>?

    private func isNearScreen(_ index: Int) -> Bool {
        guard let visible = lastVisible else { return abs(index - model.currentIndex) <= 1 }
        return index >= visible.lowerBound - 1 && index <= visible.upperBound + 1
    }

    private func updateVisible(userInitiated: Bool) {
        guard !dismantled, let (middle, visible, intersecting) = visiblePages() else { return }
        // A short page may no longer cover the midpoint once its aspect ratio or padding
        // is known. Keep the requested page until the user scrolls or it leaves the screen.
        let current = !userInitiated && visible.contains(reportedIndex) ? reportedIndex : middle
        let previous = lastVisible
        let previousIntersecting = lastIntersecting
        lastVisible = visible
        lastIntersecting = intersecting
        if current != reportedIndex || visible != previous || intersecting != previousIntersecting {
            reportedIndex = current
            model.scrolled(current: current, visible: visible, userInitiated: userInitiated,
                           onScreen: intersecting)
        }
        guard visible != previous else { return }
        // Pages near the screen show their images; ones further away let theirs go.
        for (index, page) in pageViews.enumerated() {
            if isNearScreen(index) {
                page.apply(load: true)
            } else if index < visible.lowerBound - 3 || index > visible.upperBound + 3 {
                page.release()
            }
        }
    }

    // MARK: Scrolling, zoom and taps

    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        let interactive = isStepping || scrollView.isTracking || scrollView.isDragging || scrollView.isDecelerating || scrollView.isZooming
        updateVisible(userInitiated: interactive)
    }

    func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
        pinnedToEnd = nil
        isStepping = false
    }

    func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with view: UIView?) {
        pinnedToEnd = nil
        isStepping = false
    }

    func scrollViewDidEndScrollingAnimation(_ scrollView: UIScrollView) {
        isStepping = false
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { strip }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        updateVisible(userInitiated: scrollView.isZooming || scrollView.isTracking)
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        let y = scrollView.contentOffset.y
        if y < -pullDistance, model.hasPrevious {
            model.open(.previous)
        } else if y > maxOffset + pullDistance, model.hasNext {
            model.open(.next)
        }
    }

    /// Scrolls most of a screen forward or back; at the very end, opens the chapter further on.
    @discardableResult
    private func step(forward: Bool, animated: Bool) -> Bool {
        guard !dismantled else { return false }
        pinnedToEnd = nil
        let distance = scrollView.bounds.height * 0.8
        let y = scrollView.contentOffset.y
        let targetY: CGFloat
        if forward {
            if y >= maxOffset - 1 {
                guard model.hasNext else { return false }
                isStepping = false
                model.open(.next)
                return true
            }
            targetY = y + distance
        } else {
            if y <= 1 {
                guard model.hasPrevious else { return false }
                isStepping = false
                model.open(.previous)
                return true
            }
            targetY = y - distance
        }
        isStepping = true
        let moved = setOffset(y: targetY, animated: animated)
        if !animated {
            updateVisible(userInitiated: true)
            isStepping = false
        } else if !moved {
            isStepping = false
        }
        UIAccessibility.post(notification: .pageScrolled,
                             argument: String(localized: "Page \(model.currentIndex + 1) of \(model.pageCount)"))
        return true
    }

    @objc private func tapped(_ recognizer: UITapGestureRecognizer) {
        let point = recognizer.location(in: view)
        let zone = ReaderTapZone.zone(atX: Double(point.x), y: Double(point.y), width: Double(view.bounds.width),
                                      height: Double(view.bounds.height), mode: .webtoon)
        switch model.settings.action(for: zone) {
        case .next: step(forward: true, animated: !UIAccessibility.isReduceMotionEnabled)
        case .previous: step(forward: false, animated: !UIAccessibility.isReduceMotionEnabled)
        case .menu: model.chromeVisible.toggle()
        }
    }

    @objc private func doubleTapped(_ recognizer: UITapGestureRecognizer) {
        if scrollView.zoomScale > 1 {
            scrollView.setZoomScale(1, animated: true)
            return
        }
        let point = recognizer.location(in: strip)
        let scale: CGFloat = 2
        let size = CGSize(width: scrollView.bounds.width / scale, height: scrollView.bounds.height / scale)
        scrollView.zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2,
                                   width: size.width, height: size.height), animated: true)
    }
}

/// One page of the strip: its image across the full width, or a spinner while it is fetched, or
/// the error with Try Again.
final class WebtoonPageView: UIView {
    let index: Int
    /// Told the page's height for its width once the image's size is known.
    var onSize: ((Int, CGFloat) -> Void)?

    private let model: ReaderModel
    private let imageView = UIImageView()
    private let spinner = UIActivityIndicatorView(style: .large)
    private let errorStack: UIStackView
    private let errorLabel = UILabel()
    private var shownFile: URL?
    private var sizedFile: URL?
    private var decodeTask: Task<Void, Never>?

    init(index: Int, model: ReaderModel) {
        self.index = index
        self.model = model
        let label = errorLabel
        var retry: () -> Void = {}
        errorStack = ReaderPageError.makeStack(label: label) { retry() }
        super.init(frame: .zero)
        retry = { [weak self] in
            guard let self else { return }
            self.model.retryPage(self.index)
        }
        clipsToBounds = true
        imageView.contentMode = .scaleAspectFit
        imageView.isAccessibilityElement = true
        imageView.accessibilityTraits = .image
        imageView.frame = bounds
        imageView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(imageView)
        spinner.color = .lightGray
        spinner.translatesAutoresizingMaskIntoConstraints = false
        addSubview(spinner)
        errorStack.translatesAutoresizingMaskIntoConstraints = false
        errorStack.isHidden = true
        addSubview(errorStack)
        NSLayoutConstraint.activate([
            spinner.centerXAnchor.constraint(equalTo: centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: centerYAnchor),
            errorStack.centerYAnchor.constraint(equalTo: centerYAnchor),
            errorStack.leadingAnchor.constraint(equalTo: readableContentGuide.leadingAnchor),
            errorStack.trailingAnchor.constraint(equalTo: readableContentGuide.trailingAnchor),
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    /// Shows this page's current state; decodes its image only when `load` (it is near the screen).
    func apply(load: Bool) {
        imageView.accessibilityLabel = String(localized: "Page \(index + 1) of \(model.pageCount)")
        switch model.state(of: index) {
        case .waiting, .loading:
            show(spinner: true, error: nil)
        case .failed(let message):
            decodeTask?.cancel()
            show(spinner: false, error: message)
        case .ready(let file):
            if sizedFile != file {
                sizedFile = file
                if let aspect = Self.aspect(of: file) { onSize?(index, aspect) }
            }
            guard load, file != shownFile else { return }
            if let image = model.decoder.cached(file) {
                display(image, from: file)
                return
            }
            show(spinner: true, error: nil)
            decodeTask?.cancel()
            decodeTask = Task { [weak self] in
                guard let self else { return }
                let outcome = await self.model.decoder.image(for: file)
                guard !Task.isCancelled else { return }
                switch outcome {
                case .image(let image):
                    self.display(image, from: file)
                case .unreadable:
                    self.show(spinner: false, error: ReaderPageError.unreadable)
                case .skipped:
                    // Scrolled away before its turn; it is asked again when it comes near.
                    self.shownFile = nil
                }
            }
        }
    }

    /// Lets the decoded image go (the page is far from the screen).
    func release() {
        decodeTask?.cancel()
        decodeTask = nil
        guard shownFile != nil else { return }
        imageView.image = nil
        shownFile = nil
        model.pageCleared(index)
    }

    private func show(spinner visible: Bool, error: String?) {
        if visible { spinner.startAnimating() } else { spinner.stopAnimating() }
        errorLabel.text = error
        errorStack.isHidden = error == nil
        if error != nil || visible {
            imageView.image = nil
            shownFile = nil
            model.pageCleared(index)
        }
    }

    private func display(_ image: UIImage, from file: URL) {
        show(spinner: false, error: nil)
        shownFile = file
        imageView.image = image
        if image.size.width > 0 { onSize?(index, image.size.height / image.size.width) }
        model.pageDisplayed(index, width: Double(image.size.width), height: Double(image.size.height))
    }

    /// The image's height for its width, from the file's header (no decoding), turned upright.
    nonisolated static func aspect(of file: URL) -> CGFloat? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0 else { return nil }
        let orientation = properties[kCGImagePropertyOrientation] as? UInt32 ?? 1
        // Orientations 5 to 8 turn the image a quarter, swapping its sides.
        return orientation >= 5 ? CGFloat(width) / CGFloat(height) : CGFloat(height) / CGFloat(width)
    }
}
