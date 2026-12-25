//
//  ReaderPager.swift
//  Shukan
//
//  The paged reader modes, in UIKit: a `UIPageViewController` with one or two zoomable pages per screen,
//  turning right to left (M9: the next page comes in from the left, as in a printed manga), left
//  to right, or upwards (vertical: the next page comes up from the bottom). A transition screen
//  sits past each end of the chapter; going on past it opens the chapter further on (M10).
//
//  - Swipe towards the previous page's side for the next page.
//  - Tap zones (`ReaderTapZone`): thirds across the page in the horizontal modes, L-shaped in
//    vertical paging; the middle shows or hides the controls.
//  - Pinch to zoom (up to 4×), double-tap to zoom in at that point or back out. A page turned
//    away from is shown unzoomed when it comes back.
//  - VoiceOver: each page reads "Page 3 of 24"; a three-finger swipe turns pages.
//

import ShukanBridge
import SwiftUI
import UIKit

struct ReaderPager: UIViewControllerRepresentable {
    let model: ReaderModel
    let chaptersRevision: Int
    let scaling: PageScaling
    let pairing: PagePairing
    /// Bumped when a newly fetched page turns out wide and regroups the spreads; the
    /// coordinator then rebuilds the shown spread (the pager itself is not recreated).
    let spreadsRevision: Int

    func makeCoordinator() -> Coordinator { Coordinator(model: model, pairing: pairing) }

    func makeUIViewController(context: Context) -> UIPageViewController {
        let mode = model.mode
        let pager = UIPageViewController(transitionStyle: .scroll,
                                         navigationOrientation: mode == .vertical ? .vertical : .horizontal,
                                         options: [.interPageSpacing: 12])
        pager.view.backgroundColor = model.settings.background.color
        pager.dataSource = context.coordinator
        pager.delegate = context.coordinator
        context.coordinator.pager = pager
        pager.setViewControllers([context.coordinator.controller(for: model.position)], direction: .forward,
                                 animated: false)
        model.onPageStateChange.install(owner: context.coordinator) { [weak coordinator = context.coordinator] index in
            coordinator?.refresh(index)
        }
        return pager
    }

    func updateUIViewController(_ pager: UIPageViewController, context: Context) {
        pager.view.backgroundColor = model.settings.background.color
        context.coordinator.applyScaling(scaling)
        context.coordinator.syncChaptersRevision(chaptersRevision)
        context.coordinator.syncSpreads(spreadsRevision)
        // A jump made outside the pager (the slider) moves it without animation.
        context.coordinator.show(model.position, animated: false)
    }

    static func dismantleUIViewController(_ pager: UIPageViewController, coordinator: Coordinator) {
        coordinator.dismantle()
    }

    @MainActor
    final class Coordinator: NSObject, UIPageViewControllerDataSource, UIPageViewControllerDelegate {
        let model: ReaderModel
        /// The mode this pager was made for; the reader makes a new pager when the mode changes.
        let mode: ReadingMode
        weak var pager: UIPageViewController?
        /// Every page view alive (shown or kept by the pager next to the shown one).
        private let pages = NSHashTable<ReaderPageViewController>.weakObjects()
        private var dismantled = false
        private var observedChaptersRevision: Int

        let pairing: PagePairing

        init(model: ReaderModel, pairing: PagePairing) {
            self.pairing = pairing
            self.model = model
            self.mode = model.mode
            self.observedChaptersRevision = model.chaptersRevision
            self.observedSpreadsRevision = model.spreadsRevision
        }

        func syncChaptersRevision(_ revision: Int) {
            guard revision != observedChaptersRevision else { return }
            guard !dismantled, !isTurning, !swipeInProgress, let pager,
                  let current = pager.viewControllers?.first else { return }
            observedChaptersRevision = revision
            // Recreate a displayed transition controller so its text and chapter button reflect
            // newly loaded neighbours; keep an existing page controller intact and drop cached nil neighbours.
            let replacement: UIViewController
            if let shown = (current as? ReaderItemShowing)?.item, case .transition = shown {
                replacement = controller(for: shown)
            } else {
                replacement = current
            }
            pager.setViewControllers([replacement], direction: .forward, animated: false)
        }

        func dismantle() {
            dismantled = true
            model.onPageStateChange.remove(owner: self)
        }

        /// In right-to-left reading the next page is the one "before" (to the left of) the shown
        /// one in `UIPageViewController`'s terms; in the other modes it is the one after.
        private var nextIsAfter: Bool { mode != .rightToLeft }

        /// The shown item regrouped under the pairing and the wide pages known so far; the
        /// pairing is the snapshot this pager was made for, the wide pages are the model's,
        /// read live so a page found wide while reading regroups at once.
        private func spreadStart(_ item: ReaderItem) -> ReaderItem {
            item.spreadStart(pairing, widePages: model.widePages, pageCount: model.pageCount)
        }

        func controller(for item: ReaderItem) -> UIViewController {
            let controller: UIViewController & ReaderItemShowing
            switch spreadStart(item) {
            case .page(let index):
                let page = ReaderPageViewController(index: index, model: model)
                pages.add(page)
                if pairing.range(index, count: model.pageCount, widePages: model.widePages).count == 2 {
                    let second = ReaderPageViewController(index: index + 1, model: model)
                    pages.add(second)
                    controller = SpreadController(first: page, second: second, rtl: mode == .rightToLeft)
                } else {
                    controller = page
                }
            case .transition(let direction):
                controller = ReaderTransitionViewController(direction: direction, model: model)
            case .chapter(let direction):
                controller = ReaderChapterPlaceholderController(direction: direction)
            }
            controller.onTap = { [weak self] zone in self?.handle(zone) }
            controller.onAccessibilityTurn = { [weak self] forward in
                guard let self else { return false }
                return self.turn(forward: forward)
            }
            return controller
        }

        private var shownItem: ReaderItem? {
            (pager?.viewControllers?.first as? ReaderItemShowing)?.item
        }

        /// A wide page was learned while a turn or swipe was running; the regrouping is
        /// applied when it ends (see `endTurn` and `didFinishAnimating`).
        private var spreadsSyncPending = false
        private var observedSpreadsRevision: Int

        /// A page fetched since this pager was laid out turned out wide, regrouping the
        /// spreads. While a turn or swipe runs, the request is remembered and applied
        /// when it ends.
        func syncSpreads(_ revision: Int) {
            guard revision != observedSpreadsRevision else { return }
            observedSpreadsRevision = revision
            applySpreadsSync()
        }

        private func applySpreadsSync() {
            guard !dismantled, model.phase == .reading, let pager else { return }
            guard !isTurning, !swipeInProgress else {
                spreadsSyncPending = true
                return
            }
            spreadsSyncPending = false
            guard let current = pager.viewControllers?.first else { return }
            // On a transition screen there is no spread to rebuild, but the neighbours
            // cached under the old grouping must still be dropped (`.dropNeighbours`),
            // or swiping back could show a stale spread. Do not advance
            // `observedChaptersRevision` here: neither `.dropNeighbours` nor `.rebuildShown`
            // recreates a transition controller, so any pending chapter update must remain
            // for `syncChaptersRevision` to apply.
            switch SpreadSync.action(position: model.position, shown: shownItem,
                                     shownIsSpread: current is SpreadController,
                                     pairing: pairing, pageCount: model.pageCount,
                                     widePages: model.widePages) {
            case .none:
                return
            case .dropNeighbours:
                pager.setViewControllers([current], direction: .forward, animated: false)
            case .rebuildShown:
                pager.setViewControllers([controller(for: model.position)], direction: .forward, animated: false)
            }
        }

        private func flushSpreadsSync() {
            guard spreadsSyncPending else { return }
            spreadsSyncPending = false
            applySpreadsSync()
        }

        /// Whether an animated turn is running. `UIPageViewController` loses track of its pages if
        /// it is asked to turn again before an animated turn has finished, so further turns wait.
        private var isTurning = false
        /// Whether the reader's finger is turning the page (from `willTransitionTo` until
        /// `didFinishAnimating`). Programmatic turns wait for it too.
        private var isSwiping = false
        /// The model's position when the current swipe began, so a jump requested during
        /// the swipe can tell an external move (the slider) from the starting position
        /// being re-requested by an unrelated update, which must not discard the swipe.
        private var swipeStartPosition: ReaderItem?
        /// A jump to a changed model position (the slider) arrived during a swipe; made when it ends.
        private var jumpAfterSwipe = false

        /// A swipe in progress. If the pager never reported the end of one (it is not dragging or
        /// settling any more), it is treated as over.
        private var swipeInProgress: Bool {
            guard isSwiping else { return false }
            let scroll = pager?.view.subviews.lazy.compactMap { $0 as? UIScrollView }.first
            if let scroll, !scroll.isTracking, !scroll.isDragging, !scroll.isDecelerating {
                isSwiping = false
            }
            return isSwiping
        }

        private func navigation(to item: ReaderItem, from shown: ReaderItem?) -> UIPageViewController.NavigationDirection {
            let count = model.pageCount
            let forward = item.order(pageCount: count) > (shown?.order(pageCount: count) ?? -1)
            return forward == nextIsAfter ? .forward : .reverse
        }

        /// Shows `item` unless it is already shown; returns whether it is now on its way.
        @discardableResult
        func show(_ item: ReaderItem, animated: Bool) -> Bool {
            guard !dismantled, let pager, !isTurning, model.phase == .reading else { return false }
            if case .chapter = item { return false }
            if let index = item.page, index < 0 || index >= model.pageCount { return false }
            let shown = shownItem
            guard !swipeInProgress else {
                // Only an external change of the model's position (the slider) is deferred
                // to the swipe's end. Re-requesting the position the swipe started from —
                // as every update does, regrouping ones included — must not discard a
                // swipe that is about to complete; regrouping then applies around its
                // destination instead (see `flushSpreadsSync` in `didFinishAnimating`).
                if !animated, SpreadSync.shouldDeferJump(requested: item, swipeStart: swipeStartPosition) {
                    jumpAfterSwipe = true
                }
                return false
            }
            // A shown controller whose spread start matches but whose one-page/two-page
            // shape regrouping changed is stale too, and is rebuilt below.
            guard !SpreadSync.matchesShown(item: item, shown: shown,
                                           shownIsSpread: pager.viewControllers?.first is SpreadController,
                                           pairing: pairing, pageCount: model.pageCount,
                                           widePages: model.widePages) else { return true }
            let direction = navigation(to: item, from: shown)
            let controller = controller(for: item)
            guard animated else {
                pager.setViewControllers([controller], direction: direction, animated: false)
                observedChaptersRevision = model.chaptersRevision
                return true
            }
            isTurning = true
            turnCount += 1
            let turn = turnCount
            // A touch landing on the pager mid-animation can cut the animation short without the
            // completion ever being called, so touches wait for the turn, and a watchdog ends a
            // turn whose completion has not come after a second.
            pager.view.isUserInteractionEnabled = false
            pager.setViewControllers([controller], direction: direction, animated: true) { [weak self] _ in
                DispatchQueue.main.async { self?.endTurn(turn) }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.endTurn(turn) }
            return true
        }

        private var turnCount = 0

        private func endTurn(_ turn: Int) {
            guard isTurning, turn == turnCount, let pager else { return }
            isTurning = false
            pager.view.isUserInteractionEnabled = true
            guard !dismantled, model.phase == .reading else { return }
            // Setting the page again without animation drops the neighbours the scroll-style pager
            // cached during the animation (a known way it shows stale pages otherwise), and brings
            // it to the model's position if a jump (the slider) came in while the turn ran.
            let item = spreadStart(model.position)
            if case .chapter = item { return }
            if let index = item.page, index < 0 || index >= model.pageCount { return }
            let shown = shownItem
            let hasPendingChapters = observedChaptersRevision != model.chaptersRevision
            let isTransition: Bool
            if case .transition = item { isTransition = true } else { isTransition = false }
            // Keep the shown controller only if it still displays the model's position
            // under the current grouping, shape included, not merely at the same start.
            let matches = SpreadSync.matchesShown(item: model.position, shown: shown,
                                                  shownIsSpread: pager.viewControllers?.first is SpreadController,
                                                  pairing: pairing, pageCount: model.pageCount,
                                                  widePages: model.widePages)
            let current = (matches && !(hasPendingChapters && isTransition)) ? pager.viewControllers?.first : nil
            pager.setViewControllers([current ?? controller(for: item)], direction: navigation(to: item, from: shown),
                                     animated: false)
            observedChaptersRevision = model.chaptersRevision
            flushSpreadsSync()
        }

        /// Turns one step in reading order; returns whether it turned (not past either end, nor
        /// while another turn is still animating). Going on past a transition opens that chapter.
        @discardableResult
        func turn(forward: Bool) -> Bool {
            guard !dismantled, model.phase == .reading, !isTurning, !swipeInProgress else { return false }
            let position = model.position
            let target = position.turn(forward: forward, pairing: pairing, pageCount: model.pageCount,
                                       hasNext: model.hasNext, hasPrevious: model.hasPrevious,
                                       widePages: model.widePages)
            guard let target else { return false }
            if case .chapter = target {
                // The chapter opens at once; this pager is replaced by the new chapter's.
                model.arrive(at: target)
                return true
            }
            guard show(target, animated: !UIAccessibility.isReduceMotionEnabled) else { return false }
            model.arrive(at: target)
            if let index = target.page {
                UIAccessibility.post(notification: .pageScrolled,
                                     argument: String(localized: "Page \(index + 1) of \(model.pageCount)"))
            }
            return true
        }

        private func handle(_ zone: ReaderTapZone) {
            switch model.settings.action(for: zone) {
            case .next: turn(forward: true)
            case .previous: turn(forward: false)
            case .menu: model.chromeVisible.toggle()
            }
        }

        func applyScaling(_ scaling: PageScaling) {
            for page in pages.allObjects { page.applyScaling(scaling) }
        }

        func refresh(_ index: Int) {
            for page in pages.allObjects where page.index == index {
                page.apply()
            }
        }

        private func neighbour(of controller: UIViewController, after: Bool) -> UIViewController? {
            guard !dismantled, let item = (controller as? ReaderItemShowing)?.item else { return nil }
            let forward = after == nextIsAfter
            let target = item.turn(forward: forward, pairing: pairing, pageCount: model.pageCount,
                                   hasNext: model.hasNext, hasPrevious: model.hasPrevious,
                                   widePages: model.widePages)
            return target.map(self.controller(for:))
        }

        func pageViewController(_ pageViewController: UIPageViewController,
                                viewControllerBefore viewController: UIViewController) -> UIViewController? {
            neighbour(of: viewController, after: false)
        }

        func pageViewController(_ pageViewController: UIPageViewController,
                                viewControllerAfter viewController: UIViewController) -> UIViewController? {
            neighbour(of: viewController, after: true)
        }

        func pageViewController(_ pageViewController: UIPageViewController,
                                willTransitionTo pendingViewControllers: [UIViewController]) {
            isSwiping = true
            swipeStartPosition = model.position
        }

        func pageViewController(_ pageViewController: UIPageViewController, didFinishAnimating finished: Bool,
                                previousViewControllers: [UIViewController], transitionCompleted completed: Bool) {
            isSwiping = false
            swipeStartPosition = nil
            guard !dismantled else { return }
            if jumpAfterSwipe {
                // The slider moved the model on during the swipe; that newer choice wins.
                jumpAfterSwipe = false
                show(model.position, animated: false)
                flushSpreadsSync()
                syncChaptersRevision(model.chaptersRevision)
                return
            }
            guard completed, let item = shownItem else {
                flushSpreadsSync()
                syncChaptersRevision(model.chaptersRevision)
                return
            }
            // Swiping onto the next or previous chapter opens it. If the model refuses the
            // transition (e.g., saving outgoing progress failed), snap back to the model's item.
            let previousGeneration = model.chapterGeneration
            model.arrive(at: item)
            // A neighbour's outer page may have been outside the previous decode window.
            if pairing != .single, let index = item.page, model.chapterGeneration == previousGeneration {
                for page in model.spread(at: index) { refresh(page) }
            }
            if model.chapterGeneration == previousGeneration, shownItem != model.position {
                show(model.position, animated: true)
            } else if model.chapterGeneration == previousGeneration {
                syncChaptersRevision(model.chaptersRevision)
            }
            flushSpreadsSync()
        }
    }
}

/// A screen of the pager, and what it shows.
@MainActor
protocol ReaderItemShowing: AnyObject {
    var item: ReaderItem { get }
    var onTap: ((ReaderTapZone) -> Void)? { get set }
    var onAccessibilityTurn: ((Bool) -> Bool)? { get set }
}

/// Both children use the same tap zones across the spread and zoom independently.
private final class SpreadController: UIViewController, ReaderItemShowing {
    let item: ReaderItem
    var onTap: ((ReaderTapZone) -> Void)?
    var onAccessibilityTurn: ((Bool) -> Bool)?

    init(first: ReaderPageViewController, second: ReaderPageViewController, rtl: Bool) {
        item = first.item
        super.init(nibName: nil, bundle: nil)
        let stack = UIStackView()
        stack.distribution = .fillEqually
        stack.semanticContentAttribute = .forceLeftToRight
        view = stack
        for page in rtl ? [second, first] : [first, second] {
            addChild(page)
            page.onTap = { [weak self] in self?.onTap?($0) }
            page.onAccessibilityTurn = { [weak self] in self?.onAccessibilityTurn?($0) ?? false }
            stack.addArrangedSubview(page.view)
            page.didMove(toParent: self)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
}

/// One page: a zoomable image, or a spinner while it is fetched, or the error with Try Again.
final class ReaderPageViewController: UIViewController, UIScrollViewDelegate, ReaderItemShowing {
    let index: Int
    var item: ReaderItem { .page(index) }
    var onTap: ((ReaderTapZone) -> Void)?
    var onAccessibilityTurn: ((Bool) -> Bool)?

    private let model: ReaderModel
    private let mode: ReadingMode
    private var scaling: PageScaling
    private let scrollView = UIScrollView()
    private let imageView = UIImageView()
    private let spinner = UIActivityIndicatorView(style: .large)
    private let errorStack = UIStackView()
    private let errorLabel = UILabel()
    private var shownFile: URL?
    private var decodeTask: Task<Void, Never>?
    /// The room the image was last fitted to.
    private var fittedSize = CGSize.zero

    init(index: Int, model: ReaderModel) {
        self.index = index
        self.scaling = model.settings.scaling
        self.model = model
        self.mode = model.mode
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func loadView() {
        let root = AccessibleTurnView(mode: mode)
        root.onTurn = { [weak self] forward in self?.onAccessibilityTurn?(forward) ?? false }
        view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear

        scrollView.frame = view.bounds
        scrollView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        scrollView.delegate = self
        scrollView.minimumZoomScale = 1
        scrollView.maximumZoomScale = 4
        scrollView.showsVerticalScrollIndicator = false
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.decelerationRate = .fast
        view.addSubview(scrollView)

        imageView.contentMode = .scaleAspectFit
        imageView.isAccessibilityElement = true
        imageView.accessibilityTraits = .image
        scrollView.addSubview(imageView)

        spinner.color = .secondaryLabel
        spinner.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(spinner)

        let retry = ReaderPageError.makeStack(label: errorLabel) { [weak self] in
            guard let self else { return }
            self.model.retryPage(self.index)
        }
        errorStack.axis = retry.axis
        errorStack.alignment = retry.alignment
        errorStack.spacing = retry.spacing
        retry.arrangedSubviews.forEach(errorStack.addArrangedSubview)
        errorStack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(errorStack)

        NSLayoutConstraint.activate([
            spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            errorStack.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            errorStack.leadingAnchor.constraint(equalTo: view.readableContentGuide.leadingAnchor),
            errorStack.trailingAnchor.constraint(equalTo: view.readableContentGuide.trailingAnchor),
        ])

        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(doubleTapped(_:)))
        doubleTap.numberOfTapsRequired = 2
        scrollView.addGestureRecognizer(doubleTap)
        let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
        tap.require(toFail: doubleTap)
        scrollView.addGestureRecognizer(tap)

        apply()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        layoutImage()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        if imageView.image == nil { apply() }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        scrollView.setZoomScale(1, animated: false)
    }

    /// Shows this page's current state from the model.
    func apply() {
        guard isViewLoaded else { return }
        imageView.accessibilityLabel = String(localized: "Page \(index + 1) of \(model.pageCount)")
        switch model.state(of: index) {
        case .waiting, .loading:
            show(spinner: true, error: nil)
        case .failed(let message):
            decodeTask?.cancel()
            show(spinner: false, error: message)
        case .ready(let file):
            guard file != shownFile else { return }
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
                    // Try Again deletes the file and fetches the page again.
                    self.show(spinner: false, error: ReaderPageError.unreadable)
                case .skipped:
                    // No longer next to the shown page; `viewWillAppear` asks again if it comes back.
                    break
                }
            }
        }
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
        scrollView.setZoomScale(1, animated: false)
        layoutImage()
        model.pageDisplayed(index, width: Double(image.size.width), height: Double(image.size.height))
    }

    func applyScaling(_ scaling: PageScaling) {
        guard self.scaling != scaling else { return }
        self.scaling = scaling
        layoutImage(refitting: true)
    }

    private func layoutImage(refitting: Bool = false) {
        guard let image = imageView.image, image.size.width > 0, image.size.height > 0 else { return }
        let bounds = scrollView.bounds
        guard bounds.width > 0, bounds.height > 0 else { return }
        // A zoomed page is fitted again when the screen turned or the window was resized.
        let zoomed = scrollView.zoomScale != 1
        guard !zoomed || refitting || bounds.size != fittedSize else { return centre() }
        fittedSize = bounds.size
        let width = bounds.width / image.size.width
        let height = bounds.height / image.size.height
        let scale = switch scaling {
        case .screen: min(width, height)
        case .width: width
        case .height: height
        }
        let fitted = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        guard imageView.bounds.size != fitted else { return centre() }

        // Capture the viewport centre in image coordinates before replacing the base fit.
        let old = imageView.frame
        let zoom = scrollView.zoomScale
        scrollView.setZoomScale(1, animated: false)
        imageView.frame = CGRect(origin: .zero, size: fitted)
        scrollView.contentSize = fitted
        scrollView.setZoomScale(zoom, animated: false)
        centre()
        let size = scrollView.contentSize
        let maxX = max(0, size.width - bounds.width)
        let maxY = max(0, size.height - bounds.height)
        if refitting || zoomed, old.width > 0, old.height > 0 {
            let x = (bounds.midX - old.minX) / old.width * size.width - bounds.width / 2
            let y = (bounds.midY - old.minY) / old.height * size.height - bounds.height / 2
            scrollView.contentOffset = CGPoint(x: min(maxX, max(0, x)), y: min(maxY, max(0, y)))
        } else {
            scrollView.contentOffset = CGPoint(x: mode == .rightToLeft ? maxX : 0, y: 0)
        }
    }

    private func centre() {
        // As in Apple's PhotoScroller sample: while the image is smaller than the page along an
        // axis, its frame is moved to the middle along that axis (only a scale transform is set,
        // so the frame stays meaningful).
        let bounds = scrollView.bounds.size
        var frame = imageView.frame
        let extra = max(0, bounds.width - frame.width)
        if let spread = parent as? SpreadController {
            frame.origin.x = spread.children.first === self ? extra : 0
        } else {
            frame.origin.x = extra / 2
        }
        frame.origin.y = frame.height < bounds.height ? (bounds.height - frame.height) / 2 : 0
        imageView.frame = frame
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

    func scrollViewDidZoom(_ scrollView: UIScrollView) { centre() }

    @objc private func tapped(_ recognizer: UITapGestureRecognizer) {
        let surface = (parent as? SpreadController)?.view ?? view!
        let point = recognizer.location(in: surface)
        onTap?(ReaderTapZone.zone(atX: Double(point.x), y: Double(point.y), width: Double(surface.bounds.width),
                                  height: Double(surface.bounds.height), mode: mode))
    }

    @objc private func doubleTapped(_ recognizer: UITapGestureRecognizer) {
        guard imageView.image != nil else { return }
        if scrollView.zoomScale > 1 {
            scrollView.setZoomScale(1, animated: true)
            return
        }
        let point = recognizer.location(in: imageView)
        let scale: CGFloat = 2.5
        let size = CGSize(width: scrollView.bounds.width / scale, height: scrollView.bounds.height / scale)
        scrollView.zoom(to: CGRect(x: point.x - size.width / 2, y: point.y - size.height / 2,
                                   width: size.width, height: size.height), animated: true)
    }
}

/// The screen past either end of a chapter: which chapter was finished (or is starting) and
/// which one is further on, with a button to open it, or a note that there is none.
final class ReaderTransitionViewController: UIViewController, ReaderItemShowing {
    let direction: ChapterDirection
    var item: ReaderItem { .transition(direction) }
    var onTap: ((ReaderTapZone) -> Void)?
    var onAccessibilityTurn: ((Bool) -> Bool)?

    private let model: ReaderModel
    private let mode: ReadingMode

    init(direction: ChapterDirection, model: ReaderModel) {
        self.direction = direction
        self.model = model
        self.mode = model.mode
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func loadView() {
        let root = AccessibleTurnView(mode: mode)
        root.onTurn = { [weak self] forward in self?.onAccessibilityTurn?(forward) ?? false }
        view = root
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        let card = ReaderTransitionView(direction: direction, model: model)
        card.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(card)
        NSLayoutConstraint.activate([
            card.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            card.leadingAnchor.constraint(equalTo: view.readableContentGuide.leadingAnchor),
            card.trailingAnchor.constraint(equalTo: view.readableContentGuide.trailingAnchor),
        ])
        view.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped(_:))))
    }

    @objc private func tapped(_ recognizer: UITapGestureRecognizer) {
        let point = recognizer.location(in: view)
        onTap?(ReaderTapZone.zone(atX: Double(point.x), y: Double(point.y), width: Double(view.bounds.width),
                                  height: Double(view.bounds.height), mode: mode))
    }
}

/// Stands for the next or previous chapter in the pager for the moment it takes to swipe onto
/// it; arriving there opens that chapter and replaces the pager.
final class ReaderChapterPlaceholderController: UIViewController, ReaderItemShowing {
    let direction: ChapterDirection
    var item: ReaderItem { .chapter(direction) }
    var onTap: ((ReaderTapZone) -> Void)?
    var onAccessibilityTurn: ((Bool) -> Bool)?

    init(direction: ChapterDirection) {
        self.direction = direction
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        let spinner = UIActivityIndicatorView(style: .large)
        spinner.color = .secondaryLabel
        spinner.translatesAutoresizingMaskIntoConstraints = false
        spinner.startAnimating()
        view.addSubview(spinner)
        NSLayoutConstraint.activate([
            spinner.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            spinner.centerYAnchor.constraint(equalTo: view.centerYAnchor),
        ])
    }
}

/// The text and button of a chapter transition, shared by the pager and the webtoon strip.
final class ReaderTransitionView: UIView {
    init(direction: ChapterDirection, model: ReaderModel) {
        super.init(frame: .zero)
        let stack = UIStackView()
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor),
        ])

        func label(_ text: String, style: UIFont.TextStyle, color: UIColor) -> UILabel {
            let label = UILabel()
            label.text = text
            label.font = .preferredFont(forTextStyle: style)
            label.adjustsFontForContentSizeCategory = true
            label.textColor = color
            label.numberOfLines = 0
            label.textAlignment = .center
            return label
        }

        let current = model.chapterTitle
        let other = model.neighbour(direction)
        switch direction {
        case .next:
            stack.addArrangedSubview(label(String(localized: "Finished"), style: .subheadline, color: .secondaryLabel))
            stack.addArrangedSubview(label(current, style: .title3, color: .label))
        case .previous:
            stack.addArrangedSubview(label(String(localized: "Start of"), style: .subheadline, color: .secondaryLabel))
            stack.addArrangedSubview(label(current, style: .title3, color: .label))
        }
        stack.setCustomSpacing(28, after: stack.arrangedSubviews.last!)
        if let other {
            let title = ReaderRoute.title(of: other)
            let heading = direction == .next ? String(localized: "Next") : String(localized: "Previous")
            stack.addArrangedSubview(label(heading, style: .subheadline, color: .secondaryLabel))
            stack.addArrangedSubview(label(title, style: .title3, color: .label))
            var configuration = UIButton.Configuration.borderedProminent()
            configuration.title = direction == .next
                ? String(localized: "Read Next Chapter") : String(localized: "Read Previous Chapter")
            let button = UIButton(configuration: configuration, primaryAction: UIAction { [weak model] _ in
                model?.open(direction)
            })
            stack.setCustomSpacing(20, after: stack.arrangedSubviews.last!)
            stack.addArrangedSubview(button)
        } else {
            let text = direction == .next
                ? String(localized: "There's no next chapter.") : String(localized: "There's no previous chapter.")
            stack.addArrangedSubview(label(text, style: .body, color: .secondaryLabel))
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
}

/// The error shown on a page that could not be fetched or read, with Try Again.
enum ReaderPageError {
    static var unreadable: String { String(localized: "This page's image could not be read.") }

    @MainActor
    static func makeStack(label: UILabel, retry: @escaping () -> Void) -> UIStackView {
        label.textColor = .secondaryLabel
        label.font = .preferredFont(forTextStyle: .body)
        label.adjustsFontForContentSizeCategory = true
        label.numberOfLines = 0
        label.textAlignment = .center
        var configuration = UIButton.Configuration.borderedProminent()
        configuration.title = String(localized: "Try Again")
        let button = UIButton(configuration: configuration, primaryAction: UIAction { _ in retry() })
        let icon = UIImageView(image: UIImage(systemName: "exclamationmark.triangle"))
        icon.tintColor = .secondaryLabel
        icon.preferredSymbolConfiguration = .init(textStyle: .title1)
        let stack = UIStackView(arrangedSubviews: [icon, label, button])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 12
        return stack
    }
}

/// A screen's root view: VoiceOver's three-finger swipe turns pages the way they move on screen
/// (right to left: swiping right goes forward; left to right: swiping left; vertical: swiping up).
final class AccessibleTurnView: UIView {
    var onTurn: ((Bool) -> Bool)?
    private let mode: ReadingMode

    init(mode: ReadingMode) {
        self.mode = mode
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func accessibilityScroll(_ direction: UIAccessibilityScrollDirection) -> Bool {
        let forward: Bool
        switch (mode, direction) {
        case (_, .next): forward = true
        case (_, .previous): forward = false
        case (.rightToLeft, .right), (.leftToRight, .left), (.vertical, .up), (.webtoon, .up): forward = true
        case (.rightToLeft, .left), (.leftToRight, .right), (.vertical, .down), (.webtoon, .down): forward = false
        default: return false
        }
        return onTurn?(forward) ?? false
    }
}
