#if os(macOS)
import AppKit
import AVFoundation
import SwiftUI

struct NativePostGrid: NSViewRepresentable {
    let posts: [CollectedInstagramPost]
    let columnCount: Int
    let hoverEnabled: Bool
    let revealGeneration: Int
    let onPostSelected: (CollectedInstagramPost) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSScrollView {
        let layout = StaggeredCollectionLayout()
        layout.columnCount = columnCount

        let collectionView = DepthCollectionView()
        collectionView.wantsLayer = true
        collectionView.autoresizingMask = [.width]
        collectionView.collectionViewLayout = layout
        collectionView.backgroundColors = [.clear]
        collectionView.isSelectable = false
        collectionView.register(
            NativePostCollectionItem.self,
            forItemWithIdentifier: NativePostCollectionItem.identifier
        )
        collectionView.dataSource = context.coordinator
        collectionView.delegate = context.coordinator

        let scrollView = MomentumScrollView()
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = false
        scrollView.hasHorizontalScroller = false
        scrollView.scrollerStyle = .overlay
        scrollView.autohidesScrollers = true
        scrollView.verticalScrollElasticity = .none
        scrollView.horizontalScrollElasticity = .none
        scrollView.contentView.postsBoundsChangedNotifications = true
        scrollView.documentView = collectionView

        context.coordinator.attach(
            collectionView: collectionView,
            scrollView: scrollView,
            layout: layout
        )
        context.coordinator.update(
            posts: posts,
            columnCount: columnCount,
            hoverEnabled: hoverEnabled,
            revealGeneration: revealGeneration
        )
        context.coordinator.onPostSelected = onPostSelected
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.onPostSelected = onPostSelected
        context.coordinator.update(
            posts: posts,
            columnCount: columnCount,
            hoverEnabled: hoverEnabled,
            revealGeneration: revealGeneration
        )
    }

    static func dismantleNSView(_ scrollView: NSScrollView, coordinator: Coordinator) {
        coordinator.detach()
    }

    @MainActor
    final class Coordinator: NSObject, NSCollectionViewDataSource, NSCollectionViewDelegate {
        private(set) var posts: [CollectedInstagramPost] = []
        private weak var collectionView: DepthCollectionView?
        private weak var scrollView: NSScrollView?
        private var layout: StaggeredCollectionLayout?
        private var boundsObserver: NSObjectProtocol?
        private var hasPositionedMiddleCycle = false
        private var isRecentering = false
        private var lastRevealGeneration = 0
        private var repeatedCycleCount = 5
        private var itemsPerCycle = 0
        private var depthResumeWorkItem: DispatchWorkItem?
        private var previousViewportSample: (originY: CGFloat, time: TimeInterval)?
        private var scrollVelocityY: CGFloat = 0
        private var isScrollingActive = false
        private let maximumSimultaneousGridVideos = 8
        var onPostSelected: ((CollectedInstagramPost) -> Void)?

        private var requiredRepeatedCycleCount: Int {
            guard itemsPerCycle > 0,
                  let scrollView,
                  let layout else { return 5 }
            let cycleHeight = layout.cycleHeight(
                itemsPerCycle: itemsPerCycle,
                viewportWidth: scrollView.contentView.bounds.width
            )
            guard cycleHeight > 0 else { return 5 }
            let visibleCycles = Int(ceil(scrollView.contentView.bounds.height / cycleHeight))
            let minimumCount = max(visibleCycles + 4, 5)
            return minimumCount.isMultiple(of: 2) ? minimumCount + 1 : minimumCount
        }

        private func requiredItemsPerCycle() -> Int {
            guard !posts.isEmpty else { return 0 }
            let columns = max(layout?.columnCount ?? 1, 1)
            let baseItemCount = leastCommonMultiple(posts.count, columns)
            guard let scrollView, let layout else { return baseItemCount }
            let baseHeight = layout.cycleHeight(
                itemsPerCycle: baseItemCount,
                viewportWidth: scrollView.contentView.bounds.width
            )
            guard baseHeight > 0 else { return baseItemCount }
            let targetHeight = max(scrollView.contentView.bounds.height * 4, baseHeight)
            let repetitions = max(Int(ceil(targetHeight / baseHeight)), 1)
            return baseItemCount * repetitions
        }

        @discardableResult
        private func updateItemsPerCycle() -> Bool {
            let requiredCount = requiredItemsPerCycle()
            guard itemsPerCycle != requiredCount else { return false }
            itemsPerCycle = requiredCount
            return true
        }

        private func leastCommonMultiple(_ lhs: Int, _ rhs: Int) -> Int {
            func greatestCommonDivisor(_ first: Int, _ second: Int) -> Int {
                var a = first
                var b = second
                while b != 0 {
                    (a, b) = (b, a % b)
                }
                return max(a, 1)
            }
            return lhs / greatestCommonDivisor(lhs, rhs) * rhs
        }

        fileprivate func attach(
            collectionView: DepthCollectionView,
            scrollView: NSScrollView,
            layout: StaggeredCollectionLayout
        ) {
            self.collectionView = collectionView
            self.scrollView = scrollView
            self.layout = layout
            collectionView.visibilityUpdateHandler = { [weak self] in
                self?.updateMediaVisibility()
            }
            collectionView.depthItemsProvider = { [weak collectionView] in
                collectionView?.visibleItems().compactMap {
                    guard let item = $0 as? NativePostCollectionItem,
                          item.cardView.isRenderActive else { return nil }
                    return item
                } ?? []
            }
            boundsObserver = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: scrollView.contentView,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.viewportDidScroll()
                }
            }
        }

        func detach() {
            depthResumeWorkItem?.cancel()
            depthResumeWorkItem = nil
            collectionView?.visibilityUpdateHandler = nil
            if let boundsObserver {
                NotificationCenter.default.removeObserver(boundsObserver)
            }
            boundsObserver = nil
            collectionView?.visibleItems().forEach {
                ($0 as? NativePostCollectionItem)?.cardView.setMounted(false)
            }
        }

        func update(
            posts: [CollectedInstagramPost],
            columnCount: Int,
            hoverEnabled: Bool,
            revealGeneration: Int
        ) {
            guard let collectionView, let layout else { return }
            collectionView.hoverEnabled = hoverEnabled

            let postsChanged = self.posts != posts
            let columnsChanged = layout.columnCount != columnCount
            let shouldReveal = lastRevealGeneration != revealGeneration
            self.posts = posts
            lastRevealGeneration = revealGeneration

            if columnsChanged {
                layout.columnCount = columnCount
                hasPositionedMiddleCycle = false
                previousViewportSample = nil
                scrollVelocityY = 0
                layout.invalidateLayout()
            }
            let itemCycleChanged = updateItemsPerCycle()
            let cycleCountChanged = updateRepeatedCycleCount()
            if postsChanged || columnsChanged || itemCycleChanged || cycleCountChanged {
                hasPositionedMiddleCycle = false
                collectionView.reloadData()
                positionMiddleCycleWhenReady()
            }
            if shouldReveal, !posts.isEmpty {
                scheduleReveal()
            }
        }

        private func scheduleReveal() {
            DispatchQueue.main.async { [weak self] in
                guard let collectionView = self?.collectionView else { return }
                collectionView.layoutSubtreeIfNeeded()
                DispatchQueue.main.async { [weak collectionView] in
                    collectionView?.playTopToBottomReveal()
                }
            }
        }

        func numberOfSections(in collectionView: NSCollectionView) -> Int { 1 }

        func collectionView(_ collectionView: NSCollectionView, numberOfItemsInSection section: Int) -> Int {
            itemsPerCycle * repeatedCycleCount
        }

        func collectionView(
            _ collectionView: NSCollectionView,
            itemForRepresentedObjectAt indexPath: IndexPath
        ) -> NSCollectionViewItem {
            let item = collectionView.makeItem(
                withIdentifier: NativePostCollectionItem.identifier,
                for: indexPath
            ) as! NativePostCollectionItem
            guard let postIndex = postIndex(for: indexPath.item) else {
                item.configure(post: nil)
                return item
            }
            let post = posts[postIndex]
            item.configure(post: post) { [weak self] in
                self?.onPostSelected?(post)
            }
            return item
        }

        func collectionView(
            _ collectionView: NSCollectionView,
            willDisplay item: NSCollectionViewItem,
            forRepresentedObjectAt indexPath: IndexPath
        ) {
            guard let item = item as? NativePostCollectionItem else { return }
            item.cardView.setMounted(true)
            scheduleMediaVisibilityUpdate()
        }

        func collectionView(
            _ collectionView: NSCollectionView,
            didEndDisplaying item: NSCollectionViewItem,
            forRepresentedObjectAt indexPath: IndexPath
        ) {
            (item as? NativePostCollectionItem)?.cardView.setMounted(false)
            scheduleMediaVisibilityUpdate()
        }

        private func postIndex(for item: Int) -> Int? {
            guard !posts.isEmpty, itemsPerCycle > 0 else { return nil }
            let withinCycle = item % itemsPerCycle
            return withinCycle % posts.count
        }

        private func positionMiddleCycleWhenReady() {
            guard !hasPositionedMiddleCycle else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, let scrollView = self.scrollView, let layout = self.layout else { return }
                layout.prepare()
                let cycleHeight = layout.cycleHeight(itemsPerCycle: self.itemsPerCycle)
                guard cycleHeight > 0 else { return }
                self.hasPositionedMiddleCycle = true
                let maximumOriginY = max(
                    layout.collectionViewContentSize.height - scrollView.contentView.bounds.height,
                    0
                )
                scrollView.contentView.setBoundsOrigin(
                    NSPoint(x: 0, y: maximumOriginY * 0.5)
                )
                scrollView.reflectScrolledClipView(scrollView.contentView)
            }
        }

        private func viewportDidScroll() {
            guard !isRecentering,
                  let scrollView,
                  let layout,
                  itemsPerCycle > 0 else { return }
            updateScrollVelocity(for: scrollView.contentView.bounds.origin.y)
            suspendDepthUntilScrollingSettles()
            let itemCycleChanged = updateItemsPerCycle()
            let cycleCountChanged = updateRepeatedCycleCount()
            if itemCycleChanged || cycleCountChanged {
                hasPositionedMiddleCycle = false
                collectionView?.reloadData()
                positionMiddleCycleWhenReady()
                return
            }
            let cycleHeight = layout.cycleHeight(itemsPerCycle: itemsPerCycle)
            guard cycleHeight > 0 else { return }

            var origin = scrollView.contentView.bounds.origin
            let maximumOriginY = max(
                layout.collectionViewContentSize.height - scrollView.contentView.bounds.height,
                0
            )
            let centeredOriginY = maximumOriginY * 0.5
            let lowerLimit = centeredOriginY - cycleHeight * 0.5
            let upperLimit = centeredOriginY + cycleHeight * 0.5
            let originalY = origin.y

            while origin.y < lowerLimit {
                origin.y += cycleHeight
            }
            while origin.y > upperLimit {
                origin.y -= cycleHeight
            }

            if abs(origin.y - originalY) < 0.5 {
                collectionView?.updateDepthFromCurrentMouse()
                scheduleMediaVisibilityUpdate()
                return
            }

            isRecentering = true
            scrollView.contentView.setBoundsOrigin(origin)
            scrollView.reflectScrolledClipView(scrollView.contentView)
            isRecentering = false
            previousViewportSample = (
                origin.y,
                ProcessInfo.processInfo.systemUptime
            )
            collectionView?.updateDepthFromCurrentMouse()
            scheduleMediaVisibilityUpdate()
        }

        private func scheduleMediaVisibilityUpdate() {
            collectionView?.scheduleVisibilityUpdate()
        }

        private func updateScrollVelocity(for originY: CGFloat) {
            let now = ProcessInfo.processInfo.systemUptime
            defer { previousViewportSample = (originY, now) }
            guard let previousViewportSample else { return }
            let elapsed = now - previousViewportSample.time
            guard elapsed > 0, elapsed < 0.2 else {
                scrollVelocityY = 0
                return
            }
            let measured = (originY - previousViewportSample.originY) / elapsed
            let clamped = min(max(measured, -12_000), 12_000)
            scrollVelocityY = scrollVelocityY * 0.25 + clamped * 0.75
        }

        private func suspendDepthUntilScrollingSettles() {
            isScrollingActive = true
            collectionView?.setScrollingActive(true)
            depthResumeWorkItem?.cancel()
            let workItem = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.depthResumeWorkItem = nil
                self.scrollVelocityY = 0
                self.isScrollingActive = false
                self.collectionView?.setScrollingActive(false)
                self.scheduleMediaVisibilityUpdate()
            }
            depthResumeWorkItem = workItem
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: workItem)
        }

        private func updateMediaVisibility() {
            guard let collectionView, let layout else { return }
            let viewport = collectionView.visibleRect
            let cardHeight = layout.itemSize.height
            let baseBuffer = cardHeight * 0.75
            let predictiveBuffer = min(abs(scrollVelocityY) * 0.14, cardHeight * 2.25)
            let topPrediction = scrollVelocityY < -40 ? predictiveBuffer : 0
            let bottomPrediction = scrollVelocityY > 40 ? predictiveBuffer : 0
            let renderRect = NSRect(
                x: viewport.minX,
                y: viewport.minY - baseBuffer - topPrediction,
                width: viewport.width,
                height: viewport.height + baseBuffer * 2 + topPrediction + bottomPrediction
            )
            let playbackKeepAliveRect = viewport.insetBy(dx: 0, dy: -layout.itemSize.height * 0.35)
            let candidates = collectionView.visibleItems().compactMap {
                value -> (item: NativePostCollectionItem, visibleFraction: CGFloat, playbackEligible: Bool)? in
                guard let item = value as? NativePostCollectionItem else { return nil }
                let isNearViewport = item.view.frame.intersects(renderRect)
                guard isNearViewport else {
                    item.cardView.setRenderActive(false)
                    return nil
                }
                item.cardView.setPlaybackSuppressed(isScrollingActive)
                item.cardView.setRenderActive(true)
                let intersection = item.view.frame.intersection(viewport)
                let visibleArea = intersection.isNull ? 0 : intersection.width * intersection.height
                let cardArea = max(item.view.frame.width * item.view.frame.height, 1)
                let playbackRect = item.cardView.isPlaybackVisible ? playbackKeepAliveRect : viewport
                return (item, visibleArea / cardArea, item.view.frame.intersects(playbackRect))
            }
            let activeVideoIDs = Set(
                candidates
                    .filter { $0.playbackEligible && $0.item.cardView.isCurrentMediaVideo }
                    .sorted { lhs, rhs in
                        if abs(lhs.visibleFraction - rhs.visibleFraction) > 0.001 {
                            return lhs.visibleFraction > rhs.visibleFraction
                        }
                        let lhsDistance = abs(lhs.item.view.frame.midY - viewport.midY)
                        let rhsDistance = abs(rhs.item.view.frame.midY - viewport.midY)
                        return lhsDistance < rhsDistance
                    }
                    .prefix(maximumSimultaneousGridVideos)
                    .map { ObjectIdentifier($0.item) }
            )

            // Release lower-priority players before assigning leases to cards that
            // are more fully visible. Images remain mounted but consume no player.
            for candidate in candidates where candidate.item.cardView.isCurrentMediaVideo &&
                !activeVideoIDs.contains(ObjectIdentifier(candidate.item)) {
                candidate.item.cardView.setPlaybackVisible(false)
            }
            for candidate in candidates {
                let item = candidate.item
                let visibleFraction = candidate.visibleFraction
                let shouldRender = visibleFraction >= 0.05
                let shouldPlay = item.cardView.isCurrentMediaVideo
                    ? activeVideoIDs.contains(ObjectIdentifier(item))
                    : shouldRender
                item.cardView.setPlaybackVisible(shouldPlay)
            }
        }

        @discardableResult
        private func updateRepeatedCycleCount() -> Bool {
            let requiredCount = requiredRepeatedCycleCount
            guard repeatedCycleCount != requiredCount else { return false }
            repeatedCycleCount = requiredCount
            return true
        }
    }
}

@MainActor
private final class MomentumScrollView: NSScrollView {
    private var inertiaDisplayLink: CADisplayLink?
    private var velocityY: CGFloat = 0
    private var lastFrameTime: CFTimeInterval = 0

    deinit {
        inertiaDisplayLink?.invalidate()
    }

    override func scrollWheel(with event: NSEvent) {
        // Trackpads already provide high-quality momentum events through AppKit.
        // Add inertia only for stepped mouse wheels, where AppKit otherwise stops abruptly.
        if event.hasPreciseScrollingDeltas || event.momentumPhase != [] {
            stopInertia()
            super.scrollWheel(with: event)
            return
        }

        let previousY = contentView.bounds.origin.y
        super.scrollWheel(with: event)
        let travelledY = contentView.bounds.origin.y - previousY
        guard abs(travelledY) > 0.01 else { return }

        velocityY = max(min(velocityY * 0.45 + travelledY * 22, 2_400), -2_400)
        startInertia()
    }

    private func startInertia() {
        lastFrameTime = 0
        if let inertiaDisplayLink {
            inertiaDisplayLink.isPaused = false
            return
        }
        let link = displayLink(target: self, selector: #selector(advanceInertia(_:)))
        link.add(to: .main, forMode: .common)
        inertiaDisplayLink = link
    }

    private func stopInertia() {
        velocityY = 0
        lastFrameTime = 0
        inertiaDisplayLink?.isPaused = true
    }

    @objc private func advanceInertia(_ displayLink: CADisplayLink) {
        let timestamp = displayLink.timestamp
        guard lastFrameTime > 0 else {
            lastFrameTime = timestamp
            return
        }
        let elapsed = min(max(timestamp - lastFrameTime, 0), 1.0 / 30.0)
        lastFrameTime = timestamp

        let decay = exp(-6.8 * elapsed)
        velocityY *= decay
        guard abs(velocityY) >= 4 else {
            stopInertia()
            return
        }

        var origin = contentView.bounds.origin
        origin.y += velocityY * elapsed
        contentView.setBoundsOrigin(origin)
        reflectScrolledClipView(contentView)
    }
}

@MainActor
private final class StaggeredCollectionLayout: NSCollectionViewLayout {
    var columnCount = 5
    let spacing: CGFloat = 2
    let padding: CGFloat = 2
    private(set) var itemSize = NSSize(width: 100, height: 125)
    private var itemCount = 0
    private var preparedWidth: CGFloat = 0

    private var rowStride: CGFloat { itemSize.height + spacing }
    private var columnStride: CGFloat { itemSize.width + spacing }

    override func prepare() {
        super.prepare()
        guard let collectionView else { return }
        itemCount = collectionView.numberOfItems(inSection: 0)
        let width = max(collectionView.bounds.width, 1)
        preparedWidth = width
        let availableWidth = width - (padding * 2) - (spacing * CGFloat(max(columnCount - 1, 0)))
        let itemWidth = max(floor(availableWidth / CGFloat(max(columnCount, 1))), 1)
        itemSize = NSSize(width: itemWidth, height: itemWidth * 1.25)
    }

    override var collectionViewContentSize: NSSize {
        let rows = Int(ceil(Double(itemCount) / Double(max(columnCount, 1))))
        return NSSize(
            width: collectionView?.bounds.width ?? 0,
            height: max(CGFloat(rows) * rowStride + itemSize.height * 0.5 + padding, 1)
        )
    }

    func cycleHeight(itemsPerCycle: Int) -> CGFloat {
        let rows = Int(ceil(Double(itemsPerCycle) / Double(max(columnCount, 1))))
        return CGFloat(rows) * rowStride
    }

    func cycleHeight(itemsPerCycle: Int, viewportWidth: CGFloat) -> CGFloat {
        let availableWidth = max(viewportWidth, 1) - (padding * 2) -
            (spacing * CGFloat(max(columnCount - 1, 0)))
        let width = max(floor(availableWidth / CGFloat(max(columnCount, 1))), 1)
        let stride = width * 1.25 + spacing
        let rows = Int(ceil(Double(itemsPerCycle) / Double(max(columnCount, 1))))
        return CGFloat(rows) * stride
    }

    override func layoutAttributesForElements(in rect: NSRect) -> [NSCollectionViewLayoutAttributes] {
        guard itemCount > 0 else { return [] }
        // Mount lightweight views ahead of scrolling. Media decoding remains
        // restricted by the coordinator's directional render window.
        let preload = itemSize.height * 3
        let expanded = rect.insetBy(dx: 0, dy: -preload)
        let firstRow = max(Int(floor((expanded.minY - itemSize.height * 0.5) / rowStride)), 0)
        let finalRow = min(
            Int(ceil(expanded.maxY / rowStride)),
            Int(ceil(Double(itemCount) / Double(max(columnCount, 1)))) - 1
        )
        guard firstRow <= finalRow else { return [] }

        var attributes: [NSCollectionViewLayoutAttributes] = []
        attributes.reserveCapacity((finalRow - firstRow + 1) * columnCount)
        for row in firstRow...finalRow {
            for column in 0..<columnCount {
                let item = row * columnCount + column
                guard item < itemCount else { break }
                if let value = layoutAttributesForItem(at: IndexPath(item: item, section: 0)) {
                    attributes.append(value)
                }
            }
        }
        return attributes
    }

    override func layoutAttributesForItem(at indexPath: IndexPath) -> NSCollectionViewLayoutAttributes? {
        guard indexPath.item < itemCount else { return nil }
        let row = indexPath.item / max(columnCount, 1)
        let column = indexPath.item % max(columnCount, 1)
        let stagger = column.isMultiple(of: 2) ? 0 : itemSize.height * 0.5
        let attributes = NSCollectionViewLayoutAttributes(forItemWith: indexPath)
        attributes.frame = NSRect(
            x: padding + CGFloat(column) * columnStride,
            y: padding + CGFloat(row) * rowStride + stagger,
            width: itemSize.width,
            height: itemSize.height
        )
        return attributes
    }

    override func shouldInvalidateLayout(forBoundsChange newBounds: NSRect) -> Bool {
        abs(newBounds.width - preparedWidth) > 0.5
    }
}

@MainActor
private final class DepthCollectionView: NSCollectionView {
    var depthItemsProvider: (() -> [NativePostCollectionItem])?
    var visibilityUpdateHandler: (() -> Void)?
    var hoverEnabled = true {
        didSet {
            if !hoverEnabled {
                primarySwitchWorkItem?.cancel()
                primarySwitchWorkItem = nil
                pendingPrimaryItem = nil
                hoverTargetItem = nil
                pendingDepthPoint = nil
                if !visibilityUpdatePending { depthDisplayLink?.isPaused = true }
                primaryItem = nil
                depthItemsProvider?().forEach { $0.cardView.setDepth(0) }
            }
        }
    }
    private var trackingAreaReference: NSTrackingArea?
    private weak var hoverTargetItem: NativePostCollectionItem?
    private weak var primaryItem: NativePostCollectionItem?
    private weak var pendingPrimaryItem: NativePostCollectionItem?
    private var primarySwitchWorkItem: DispatchWorkItem?
    private var depthDisplayLink: CADisplayLink?
    private var pendingDepthPoint: NSPoint?
    private var visibilityUpdatePending = false
    private var isScrollingActive = false

    deinit {
        depthDisplayLink?.invalidate()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        depthDisplayLink?.invalidate()
        depthDisplayLink = nil
        guard window != nil else { return }
        let link = displayLink(target: self, selector: #selector(updateDepthOnDisplayLink(_:)))
        link.add(to: .main, forMode: .common)
        link.isPaused = true
        depthDisplayLink = link
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingAreaReference { removeTrackingArea(trackingAreaReference) }
        let trackingArea = NSTrackingArea(
            rect: bounds,
            options: [.activeInKeyWindow, .mouseMoved, .mouseEnteredAndExited, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(trackingArea)
        trackingAreaReference = trackingArea
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        guard !isScrollingActive else { return }
        scheduleDepthUpdate(at: convert(event.locationInWindow, from: nil))
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        primarySwitchWorkItem?.cancel()
        primarySwitchWorkItem = nil
        pendingPrimaryItem = nil
        hoverTargetItem = nil
        pendingDepthPoint = nil
        if !visibilityUpdatePending { depthDisplayLink?.isPaused = true }
        primaryItem = nil
        depthItemsProvider?().forEach { $0.cardView.setDepth(0) }
    }

    func updateDepthFromCurrentMouse() {
        guard !isScrollingActive, let window else { return }
        scheduleDepthUpdate(at: convert(window.mouseLocationOutsideOfEventStream, from: nil))
    }

    func setScrollingActive(_ active: Bool) {
        guard active != isScrollingActive else { return }
        isScrollingActive = active
        if active {
            primarySwitchWorkItem?.cancel()
            primarySwitchWorkItem = nil
            pendingPrimaryItem = nil
            hoverTargetItem = nil
            pendingDepthPoint = nil
            if !visibilityUpdatePending { depthDisplayLink?.isPaused = true }
            primaryItem = nil
            depthItemsProvider?().forEach { $0.cardView.setDepth(0) }
        } else {
            updateDepthFromCurrentMouse()
        }
    }

    func playTopToBottomReveal() {
        layoutSubtreeIfNeeded()
        let viewport = visibleRect
        let height = max(viewport.height, 1)
        let items = visibleItems().compactMap { $0 as? NativePostCollectionItem }
        for item in items {
            let frame = item.view.frame
            let progress = min(max((frame.midY - viewport.minY) / height, 0), 1)
            item.cardView.playReveal(delay: progress * 0.46)
        }
    }

    func scheduleVisibilityUpdate() {
        visibilityUpdatePending = true
        if let depthDisplayLink {
            depthDisplayLink.isPaused = false
        } else {
            visibilityUpdatePending = false
            visibilityUpdateHandler?()
        }
    }

    private func scheduleDepthUpdate(at point: NSPoint) {
        pendingDepthPoint = point
        if let depthDisplayLink {
            depthDisplayLink.isPaused = false
        } else {
            pendingDepthPoint = nil
            updateDepth(at: point)
        }
    }

    @objc private func updateDepthOnDisplayLink(_ displayLink: CADisplayLink) {
        let shouldUpdateVisibility = visibilityUpdatePending
        visibilityUpdatePending = false
        if shouldUpdateVisibility {
            visibilityUpdateHandler?()
        }

        if let point = pendingDepthPoint {
            pendingDepthPoint = nil
            updateDepth(at: point)
        }
        if pendingDepthPoint == nil && !visibilityUpdatePending {
            displayLink.isPaused = true
        }
    }

    private func updateDepth(at point: NSPoint) {
        guard hoverEnabled, !isScrollingActive else { return }
        let items = depthItemsProvider?() ?? []
        let hoverTarget: NativePostCollectionItem?
        if let current = hoverTargetItem,
           items.contains(where: { $0 === current }),
           current.view.frame.insetBy(dx: -1, dy: -1).contains(point) {
            hoverTarget = current
        } else {
            hoverTarget = items.first { $0.view.frame.contains(point) }
            hoverTargetItem = hoverTarget
        }
        updatePrimaryItem(toward: hoverTarget)

        for item in items {
            let frame = item.view.frame
            let distance = hypot(frame.midX - point.x, frame.midY - point.y)
            let maximumDistance = max(frame.width, frame.height) * 1.15
            let progress = max(1 - min(distance / maximumDistance, 1), 0)
            let isHoverTarget = item === hoverTarget
            let depth = isHoverTarget ? 1 : 0.45 * progress * progress
            item.cardView.setDepth(depth, isPrimary: item === primaryItem)
        }
    }

    private func updatePrimaryItem(toward candidate: NativePostCollectionItem?) {
        if candidate === primaryItem {
            primarySwitchWorkItem?.cancel()
            primarySwitchWorkItem = nil
            pendingPrimaryItem = nil
            return
        }

        if primaryItem == nil {
            primaryItem = candidate
            pendingPrimaryItem = nil
            return
        }

        guard let candidate else { return }
        guard candidate !== pendingPrimaryItem else { return }

        primarySwitchWorkItem?.cancel()
        pendingPrimaryItem = candidate
        let workItem = DispatchWorkItem { [weak self, weak candidate] in
            guard let self,
                  self.hoverEnabled,
                  let candidate,
                  candidate === self.pendingPrimaryItem else { return }
            self.primaryItem = candidate
            self.pendingPrimaryItem = nil
            self.primarySwitchWorkItem = nil
            self.updateDepthFromCurrentMouse()
        }
        primarySwitchWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: workItem)
    }
}

@MainActor
private final class NativePostCollectionItem: NSCollectionViewItem {
    static let identifier = NSUserInterfaceItemIdentifier("NativePostCollectionItem")

    var cardView: NativePostCardView { view as! NativePostCardView }

    override func loadView() {
        view = NativePostCardView()
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        cardView.prepareForReuse()
    }

    func configure(
        post: CollectedInstagramPost?,
        onOpen: (() -> Void)? = nil
    ) {
        cardView.onOpen = onOpen
        cardView.configure(post: post)
    }
}

@MainActor
private final class PaletteSwatchButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled, let action else { return }
        NSApp.sendAction(action, to: target, from: self)
    }
}

@MainActor
private final class CardOverlayButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }

    override func mouseDown(with event: NSEvent) {
        guard isEnabled, let action else { return }
        NSApp.sendAction(action, to: target, from: self)
    }
}

private enum GridVideoPlaybackClock {
    private static let epoch = ProcessInfo.processInfo.systemUptime

    static func targetTime(for duration: CMTime) -> CMTime? {
        let seconds = duration.seconds
        guard seconds.isFinite, seconds > 0 else { return nil }
        let elapsed = max(ProcessInfo.processInfo.systemUptime - epoch, 0)
        return CMTime(seconds: elapsed.truncatingRemainder(dividingBy: seconds), preferredTimescale: 60_000)
    }
}

@MainActor
private final class NativePostCardView: NSView {
    private let depthView = NSView()
    private let mediaView = NSView()
    private let imageLayer = CALayer()
    private var countLabel: NSTextField?
    private var postLinkButton: CardOverlayButton?
    private var previousButton: CardOverlayButton?
    private var nextButton: CardOverlayButton?
    private var paletteView: NSGlassEffectView?
    private var paletteContentView: NSView?
    private var paletteButtons: [PaletteSwatchButton] = []
    private var paletteToast: NSGlassEffectView?
    private var paletteToastLabel: NSTextField?

    private var post: CollectedInstagramPost?
    private var selectedMediaIndex = 0
    private var isMounted = false
    private(set) var isRenderActive = false
    private(set) var isPlaybackVisible = false
    private var isPlaybackSuppressed = false
    private var imageTask: Task<Void, Never>?
    private var videoSetupTask: Task<Void, Never>?
    private var videoLease: VideoPlayerPool.Lease?
    private var activeVideoMediaID: String?
    private var displayedMediaID: String?
    private var videoEndObserver: NSObjectProtocol?
    private var trackingAreaReference: NSTrackingArea?
    private var currentDepth: CGFloat = 0
    private var paletteTask: Task<Void, Never>?
    private var paletteToastTask: DispatchWorkItem?
    private var paletteMediaID: String?
    private var paletteColors: [PaletteColor] = []
    private var isOverlayVisible = false
    var onOpen: (() -> Void)?

    var isCurrentMediaVideo: Bool {
        post?.media[safe: selectedMediaIndex]?.kind == .video
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer = CALayer()
        layer?.masksToBounds = false

        depthView.wantsLayer = true
        depthView.layer = CALayer()
        depthView.layer?.backgroundColor = NSColor(white: 0.08, alpha: 1).cgColor
        depthView.layer?.cornerRadius = 8
        depthView.layer?.cornerCurve = .continuous
        depthView.layer?.masksToBounds = true
        depthView.layer?.allowsEdgeAntialiasing = true
        depthView.layer?.edgeAntialiasingMask = [.layerLeftEdge, .layerRightEdge, .layerTopEdge, .layerBottomEdge]
        addSubview(depthView)

        mediaView.wantsLayer = true
        mediaView.layer = CALayer()
        mediaView.layer?.masksToBounds = true
        imageLayer.contentsGravity = .resizeAspectFill
        mediaView.layer?.addSublayer(imageLayer)
        depthView.addSubview(mediaView)
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        if depthView.bounds.size != bounds.size {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let transform = depthView.layer?.transform ?? CATransform3DIdentity
            depthView.layer?.transform = CATransform3DIdentity
            depthView.frame = bounds
            depthView.layer?.transform = transform
            CATransaction.commit()
        }
        pinDepthLayerToCenter()

        mediaView.frame = depthView.bounds
        imageLayer.frame = mediaView.bounds
        videoLease?.layer.frame = mediaView.bounds

        let cardBounds = depthView.bounds
        if let countLabel, let postLinkButton, let previousButton, let nextButton {
            countLabel.sizeToFit()
            countLabel.frame.origin = NSPoint(x: 8, y: cardBounds.height - countLabel.frame.height - 8)
            postLinkButton.frame = NSRect(x: cardBounds.width - 38, y: cardBounds.height - 38, width: 30, height: 30)
            previousButton.frame = NSRect(x: 8, y: (cardBounds.height - 30) / 2, width: 30, height: 30)
            nextButton.frame = NSRect(x: cardBounds.width - 38, y: (cardBounds.height - 30) / 2, width: 30, height: 30)
        }

        let swatchSize = min(36, max(18, floor(cardBounds.width * 0.105)))
        let swatchGap = max(4, floor(swatchSize * 0.22))
        let palettePadding = max(6, floor(swatchSize * 0.28))
        let paletteWidth = swatchSize * 6 + swatchGap * 5 + palettePadding * 2
        let paletteHeight = swatchSize + palettePadding * 2
        let paletteY: CGFloat = isOverlayVisible ? 8 : -12
        guard let paletteView,
              let paletteContentView,
              let paletteToast,
              let paletteToastLabel else { return }
        paletteView.frame = NSRect(
            x: floor((cardBounds.width - paletteWidth) / 2),
            y: paletteY,
            width: paletteWidth,
            height: paletteHeight
        )
        paletteView.cornerRadius = min(10, paletteHeight * 0.24)
        paletteContentView.frame = paletteView.bounds
        for (index, button) in paletteButtons.enumerated() {
            button.frame = NSRect(
                x: palettePadding + CGFloat(index) * (swatchSize + swatchGap),
                y: palettePadding,
                width: swatchSize,
                height: swatchSize
            )
            button.layer?.cornerRadius = min(8, swatchSize * 0.22)
            button.layer?.cornerCurve = .continuous
        }

        paletteToastLabel.sizeToFit()
        let toastHorizontalPadding: CGFloat = 12
        let toastVerticalPadding: CGFloat = 8
        let toastSize = NSSize(
            width: paletteToastLabel.frame.width + toastHorizontalPadding * 2,
            height: paletteToastLabel.frame.height + toastVerticalPadding * 2
        )
        paletteToast.frame = NSRect(
            x: floor((cardBounds.width - toastSize.width) / 2),
            y: paletteView.frame.maxY + 6,
            width: toastSize.width,
            height: toastSize.height
        )
        paletteToastLabel.frame.origin = NSPoint(
            x: floor((toastSize.width - paletteToastLabel.frame.width) / 2),
            y: floor((toastSize.height - paletteToastLabel.frame.height) / 2)
        )
    }

    private func ensureOverlayUI() {
        guard countLabel == nil else { return }

        let count = NativePostCardView.makeLabel()
        count.alphaValue = 0

        let link = NativePostCardView.makeButton(symbol: "arrow.up.forward")
        link.target = self
        link.action = #selector(openInstagramPost)
        link.toolTip = "Open post on Instagram"
        link.alphaValue = 0

        let previous = NativePostCardView.makeButton(symbol: "chevron.left")
        previous.target = self
        previous.action = #selector(showPrevious)
        previous.alphaValue = 0

        let next = NativePostCardView.makeButton(symbol: "chevron.right")
        next.target = self
        next.action = #selector(showNext)
        next.alphaValue = 0

        if let post {
            count.stringValue = "\(selectedMediaIndex + 1)/\(post.media.count)"
            link.isHidden = post.permalink == nil
            let showsNavigation = post.media.count > 1
            previous.isHidden = !showsNavigation
            next.isHidden = !showsNavigation
        }

        countLabel = count
        postLinkButton = link
        previousButton = previous
        nextButton = next
        depthView.addSubview(count)
        depthView.addSubview(link)
        depthView.addSubview(previous)
        depthView.addSubview(next)
        needsLayout = true
    }

    private func ensurePaletteUI() {
        guard paletteView == nil else { return }

        let contentView = NSView()
        let buttons = (0..<6).map { index -> PaletteSwatchButton in
            let button = PaletteSwatchButton()
            button.tag = index
            button.title = ""
            button.image = nil
            button.isBordered = false
            button.focusRingType = .none
            button.wantsLayer = true
            button.layer?.borderWidth = 1
            button.layer?.borderColor = NSColor.white.withAlphaComponent(0.22).cgColor
            button.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.14).cgColor
            button.target = self
            button.action = #selector(copyPaletteColor(_:))
            contentView.addSubview(button)
            return button
        }

        let palette = NSGlassEffectView()
        palette.style = .regular
        palette.tintColor = NSColor(calibratedWhite: 0.04, alpha: 0.18)
        palette.wantsLayer = true
        palette.layer?.masksToBounds = true
        palette.alphaValue = 0
        palette.isHidden = true
        palette.contentView = contentView

        let toastLabel = NativePostCardView.makePaletteToastLabel()
        let toast = NSGlassEffectView()
        toast.style = .regular
        toast.tintColor = NSColor(calibratedWhite: 0.02, alpha: 0.34)
        toast.wantsLayer = true
        toast.cornerRadius = 8
        toast.alphaValue = 1
        toast.layer?.opacity = 0
        toast.contentView = toastLabel

        paletteView = palette
        paletteContentView = contentView
        paletteButtons = buttons
        paletteToast = toast
        paletteToastLabel = toastLabel
        depthView.addSubview(palette)
        depthView.addSubview(toast)
        needsLayout = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingAreaReference { removeTrackingArea(trackingAreaReference) }
        let trackingArea = NSTrackingArea(
            rect: bounds,
            options: [.activeInKeyWindow, .mouseEnteredAndExited, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(trackingArea)
        trackingAreaReference = trackingArea
    }

    override func mouseEntered(with event: NSEvent) {
        super.mouseEntered(with: event)
        setOverlayVisible(true)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        setOverlayVisible(false)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        if let swatch = paletteSwatch(at: point) {
            return swatch
        }
        if let button = overlayButton(at: point) {
            return button
        }
        guard let hit = super.hitTest(point) else { return nil }
        let overlayButtons = [postLinkButton, previousButton, nextButton].compactMap { $0 }
        if overlayButtons.contains(where: { $0 === hit }) || hit is PaletteSwatchButton {
            return hit
        }
        return self
    }

    private func overlayButton(at cardPoint: NSPoint) -> CardOverlayButton? {
        guard isOverlayVisible else { return nil }
        let visualDepthFrame = depthView.layer?.presentation()?.frame
            ?? depthView.layer?.frame
            ?? depthView.frame
        guard visualDepthFrame.width > 0, visualDepthFrame.height > 0,
              visualDepthFrame.contains(cardPoint) else { return nil }

        let depthPoint = NSPoint(
            x: (cardPoint.x - visualDepthFrame.minX) / visualDepthFrame.width * depthView.bounds.width,
            y: (cardPoint.y - visualDepthFrame.minY) / visualDepthFrame.height * depthView.bounds.height
        )
        for button in [postLinkButton, previousButton, nextButton].compactMap({ $0 })
        where !button.isHidden && button.alphaValue > 0.05 && button.isEnabled {
            if button.frame.insetBy(dx: -8, dy: -8).contains(depthPoint) {
                return button
            }
        }
        return nil
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let swatch = paletteSwatch(at: point) {
            copyPaletteColor(swatch)
            return
        }
        onOpen?()
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard post != nil else { return nil }
        let menu = NSMenu()
        let revealItem = NSMenuItem(
            title: "Reveal Post Folder in Finder",
            action: #selector(revealPostFolderInFinder),
            keyEquivalent: ""
        )
        revealItem.target = self
        menu.addItem(revealItem)
        return menu
    }

    @objc private func revealPostFolderInFinder() {
        guard let folderURL = post?.folderURL else { return }
        NSWorkspace.shared.activateFileViewerSelecting([folderURL])
    }

    private func paletteSwatch(at cardPoint: NSPoint) -> PaletteSwatchButton? {
        guard isOverlayVisible,
              let paletteView,
              !paletteView.isHidden,
              paletteView.alphaValue > 0.01 else { return nil }

        let visualDepthFrame = depthView.layer?.presentation()?.frame
            ?? depthView.layer?.frame
            ?? depthView.frame
        guard visualDepthFrame.width > 0, visualDepthFrame.height > 0,
              visualDepthFrame.contains(cardPoint) else { return nil }

        // AppKit hit-tests untransformed view frames. Map the displayed card back into
        // depthView coordinates so swatches remain clickable during hover scaling.
        let depthPoint = NSPoint(
            x: (cardPoint.x - visualDepthFrame.minX) / visualDepthFrame.width * depthView.bounds.width,
            y: (cardPoint.y - visualDepthFrame.minY) / visualDepthFrame.height * depthView.bounds.height
        )
        let visualPaletteFrame = paletteView.layer?.presentation()?.frame ?? paletteView.frame
        let palettePoint = NSPoint(
            x: depthPoint.x - visualPaletteFrame.minX,
            y: depthPoint.y - visualPaletteFrame.minY
        )

        for button in paletteButtons where button.isEnabled {
            let horizontalInset = max(4, (paletteView.bounds.width - paletteButtons.reduce(0) { $0 + $1.frame.width }) / 14)
            let hitFrame = button.frame.insetBy(dx: -horizontalInset, dy: -6)
            if hitFrame.contains(palettePoint) {
                return button
            }
        }
        return nil
    }

    func configure(post: CollectedInstagramPost?) {
        let identityChanged = self.post?.id != post?.id
        let contentChanged = self.post != post
        self.post = post
        isHidden = post == nil || !isRenderActive
        guard let post else {
            prepareForReuse()
            return
        }
        if identityChanged { selectedMediaIndex = 0 }
        countLabel?.stringValue = "\(selectedMediaIndex + 1)/\(post.media.count)"
        postLinkButton?.isHidden = post.permalink == nil
        let showsNavigation = post.media.count > 1
        previousButton?.isHidden = !showsNavigation
        nextButton?.isHidden = !showsNavigation
        if contentChanged, isRenderActive {
            configureCurrentMedia(animatedFrom: nil)
        }
        needsLayout = true
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        imageTask?.cancel()
        imageTask = nil
        videoSetupTask?.cancel()
        videoSetupTask = nil
        setDisplayedImage(nil, mediaID: nil)
        stopVideo()
        paletteTask?.cancel()
        paletteTask = nil
        paletteToastTask?.cancel()
        paletteToastTask = nil
        paletteMediaID = nil
        paletteColors = []
        activeVideoMediaID = nil
        displayedMediaID = nil
        showPaletteLoadingState()
        paletteToast?.layer?.removeAnimation(forKey: "palette-toast-opacity")
        paletteToast?.layer?.opacity = 0
        setOverlayVisible(false, animated: false)
        post = nil
        onOpen = nil
        selectedMediaIndex = 0
        isMounted = false
        isRenderActive = false
        isPlaybackVisible = false
        isPlaybackSuppressed = false
        isHidden = true
        resetDepth()
    }

    func setMounted(_ mounted: Bool) {
        guard mounted != isMounted else { return }
        isMounted = mounted
        if !mounted { setRenderActive(false) }
    }

    func setRenderActive(_ active: Bool) {
        let shouldRender = active && isMounted && post != nil
        guard shouldRender != isRenderActive else { return }
        isRenderActive = shouldRender
        isHidden = !shouldRender

        if shouldRender {
            configureCurrentMedia(animatedFrom: nil)
            return
        }

        isPlaybackVisible = false
        isPlaybackSuppressed = false
        imageTask?.cancel()
        imageTask = nil
        paletteTask?.cancel()
        paletteTask = nil
        stopVideo()
        if !isMounted {
            setDisplayedImage(nil, mediaID: nil)
        }
        setOverlayVisible(false, animated: false)
        resetDepth()
    }

    func setPlaybackSuppressed(_ suppressed: Bool) {
        guard suppressed != isPlaybackSuppressed else { return }
        isPlaybackSuppressed = suppressed
        if suppressed {
            videoLease?.player.pause()
        } else if isPlaybackVisible {
            configureCurrentMedia(animatedFrom: nil)
        }
    }

    func setPlaybackVisible(_ visible: Bool) {
        let shouldPlay = visible && isMounted && isRenderActive
        if shouldPlay == isPlaybackVisible {
            if shouldPlay, videoLease == nil {
                configureCurrentMedia(animatedFrom: nil)
            }
            return
        }
        isPlaybackVisible = shouldPlay
        if shouldPlay {
            configureCurrentMedia(animatedFrom: nil)
        } else {
            stopVideo()
        }
    }

    func playReveal(delay: TimeInterval) {
        guard let layer else { return }
        layer.removeAnimation(forKey: "grid-reveal-opacity")
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer.opacity = 1
        CATransaction.commit()

        let animation = CABasicAnimation(keyPath: "opacity")
        animation.fromValue = 0
        animation.toValue = 1
        animation.duration = 0.42
        animation.beginTime = layer.convertTime(CACurrentMediaTime(), from: nil) + delay
        animation.fillMode = .backwards
        animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        layer.add(animation, forKey: "grid-reveal-opacity")
    }

    func containsVisualPoint(_ point: NSPoint, from sourceView: NSView) -> Bool {
        let localPoint = convert(point, from: sourceView)
        let visualFrame = depthView.layer?.presentation()?.frame ?? depthView.layer?.frame ?? bounds
        return visualFrame.contains(localPoint)
    }

    func setDepth(_ amount: CGFloat, isPrimary: Bool = false) {
        let scale = 1 + amount * 0.12
        pinDepthLayerToCenter()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.zPosition = isPrimary ? 10_000 : 0
        CATransaction.commit()

        guard abs(amount - currentDepth) > 0.001, let depthLayer = depthView.layer else { return }
        let targetTransform = CATransform3DMakeScale(scale, scale, 1)
        let visibleTransform = depthLayer.presentation()?.transform ?? depthLayer.transform

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        depthLayer.transform = targetTransform
        CATransaction.commit()

        let animation = CABasicAnimation(keyPath: "transform")
        animation.fromValue = NSValue(caTransform3D: visibleTransform)
        animation.toValue = NSValue(caTransform3D: targetTransform)
        animation.duration = 0.16
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        depthLayer.add(animation, forKey: "depth-transform")
        currentDepth = amount
    }

    private func pinDepthLayerToCenter() {
        guard let depthLayer = depthView.layer else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        depthLayer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        depthLayer.position = CGPoint(x: bounds.midX, y: bounds.midY)
        CATransaction.commit()
    }

    private func resetDepth() {
        currentDepth = 0
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layer?.zPosition = 0
        depthView.layer?.removeAnimation(forKey: "depth-transform")
        depthView.layer?.transform = CATransform3DIdentity
        CATransaction.commit()
    }

    @objc private func showPrevious() {
        guard let post else { return }
        selectedMediaIndex = selectedMediaIndex == 0 ? post.media.count - 1 : selectedMediaIndex - 1
        configureCurrentMedia(animatedFrom: .fromLeft)
    }

    @objc private func showNext() {
        guard let post else { return }
        selectedMediaIndex = (selectedMediaIndex + 1) % post.media.count
        configureCurrentMedia(animatedFrom: .fromRight)
    }

    @objc private func openInstagramPost() {
        guard let permalink = post?.permalink else { return }
        NSWorkspace.shared.open(permalink)
    }

    private func configureCurrentMedia(animatedFrom subtype: CATransitionSubtype?) {
        guard isRenderActive,
              let post,
              post.media.indices.contains(selectedMediaIndex) else { return }
        let media = post.media[selectedMediaIndex]
        let countText = "\(selectedMediaIndex + 1)/\(post.media.count)"
        if let countLabel, countLabel.stringValue != countText {
            countLabel.stringValue = countText
            countLabel.sizeToFit()
            needsLayout = true
        }

        if media.kind == .image,
           displayedMediaID == media.id,
           imageLayer.contents != nil {
            return
        }

        if media.kind == .video,
           activeVideoMediaID == media.id,
           let player = videoLease?.player,
           player.currentItem != nil {
            if videoSetupTask == nil, isMounted, !isPlaybackSuppressed, player.rate == 0 {
                player.playImmediately(atRate: 1)
            }
            return
        }

        imageTask?.cancel()
        imageTask = nil
        if subtype == nil {
            if displayedMediaID != media.id {
                setDisplayedImage(nil, mediaID: nil)
            }
            stopVideo()
        }
        preparePalette(for: media)
        let maximumPixelSize = targetMediaPixelSize()

        switch media.kind {
        case .image:
            let mediaID = media.id
            if let cachedImage = LocalImageCache.shared.cachedImage(
                for: media.url,
                maximumPixelSize: maximumPixelSize
            ) {
                addMediaSlideTransition(subtype)
                stopVideo()
                setDisplayedImage(cachedImage, mediaID: mediaID)
            } else {
                imageTask = Task { [weak self] in
                    let image = await LocalImageCache.shared.image(
                        for: media.url,
                        maximumPixelSize: maximumPixelSize
                    )
                    guard !Task.isCancelled,
                          let self,
                          self.isRenderActive,
                          self.post?.media[safe: self.selectedMediaIndex]?.id == mediaID else { return }
                    self.addMediaSlideTransition(subtype)
                    self.stopVideo()
                    self.setDisplayedImage(image, mediaID: mediaID)
                }
            }
        case .video:
            let mediaID = media.id
            if let cachedPoster = LocalVideoPosterCache.shared.cachedImage(
                for: media.url,
                maximumPixelSize: maximumPixelSize
            ) {
                setDisplayedImage(cachedPoster, mediaID: mediaID)
            } else {
                imageTask = Task { [weak self] in
                    let image = await LocalVideoPosterCache.shared.image(
                        for: media.url,
                        maximumPixelSize: maximumPixelSize
                    )
                    guard !Task.isCancelled,
                          let self,
                          self.isRenderActive,
                          self.post?.media[safe: self.selectedMediaIndex]?.id == mediaID else { return }
                    self.setDisplayedImage(image, mediaID: mediaID)
                }
            }
            guard isPlaybackVisible, !isPlaybackSuppressed else { return }
            videoSetupTask?.cancel()
            videoSetupTask = nil
            let lease: VideoPlayerPool.Lease
            if let currentLease = videoLease {
                addMediaSlideTransition(subtype)
                removeVideoEndObserver()
                currentLease.player.pause()
                currentLease.player.removeAllItems()
                lease = currentLease
            } else {
                guard let newLease = VideoPlayerPool.shared.acquire() else { return }
                addMediaSlideTransition(subtype)
                lease = newLease
                videoLease = newLease
            }
            lease.layer.frame = mediaView.bounds
            if lease.layer.superlayer == nil {
                mediaView.layer?.addSublayer(lease.layer)
            }
            let item = AVPlayerItem(url: media.url)
            activeVideoMediaID = media.id
            item.preferredForwardBufferDuration = 0.2
            lease.player.insert(item, after: nil)
            videoEndObserver = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime,
                object: item,
                queue: .main
            ) { [weak self, weak player = lease.player, weak item] _ in
                MainActor.assumeIsolated {
                    guard let self,
                          let player,
                          let item,
                          self.videoLease?.player === player,
                          player.currentItem === item,
                          self.isPlaybackVisible else { return }
                    player.seek(
                        to: .zero,
                        toleranceBefore: .zero,
                        toleranceAfter: .zero
                    ) { [weak self, weak player, weak item] finished in
                        MainActor.assumeIsolated {
                            guard finished,
                                  let self,
                                  let player,
                                  let item,
                                  self.videoLease?.player === player,
                                  player.currentItem === item,
                                  self.isPlaybackVisible else { return }
                            player.playImmediately(atRate: 1)
                        }
                    }
                }
            }
            videoSetupTask = Task { [weak self, weak item, weak player = lease.player] in
                let duration = try? await item?.asset.load(.duration)
                guard !Task.isCancelled,
                      let self,
                      self.isRenderActive,
                      let item,
                      let player,
                      self.post?.media[safe: self.selectedMediaIndex]?.id == mediaID,
                      self.videoLease?.player === player,
                      player.currentItem === item else { return }

                if let duration,
                   let target = GridVideoPlaybackClock.targetTime(for: duration) {
                    await player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
                }
                guard !Task.isCancelled,
                      self.isMounted,
                      self.isRenderActive,
                      !self.isPlaybackSuppressed,
                      self.videoLease?.player === player,
                      player.currentItem === item else { return }
                player.playImmediately(atRate: 1)
                self.videoSetupTask = nil
            }
        }
    }

    private func targetMediaPixelSize() -> Int {
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let longestSide = max(mediaView.bounds.width, mediaView.bounds.height, 160)
        let requested = Int(ceil(longestSide * scale * 1.12))
        let bucket = Int(ceil(Double(requested) / 128.0)) * 128
        return min(max(bucket, 384), 1_600)
    }

    private func setDisplayedImage(_ image: CGImage?, mediaID: String?) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        imageLayer.contents = image
        CATransaction.commit()
        displayedMediaID = image == nil ? nil : mediaID
    }

    private func addMediaSlideTransition(_ subtype: CATransitionSubtype?) {
        guard let subtype else { return }
        let transition = CATransition()
        transition.type = .push
        transition.subtype = subtype
        transition.duration = 0.32
        transition.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        mediaView.layer?.add(transition, forKey: "media-slide")
    }

    private func stopVideo() {
        videoSetupTask?.cancel()
        videoSetupTask = nil
        removeVideoEndObserver()
        if let videoLease {
            VideoPlayerPool.shared.release(videoLease)
        }
        videoLease = nil
        activeVideoMediaID = nil
    }

    private func removeVideoEndObserver() {
        if let videoEndObserver {
            NotificationCenter.default.removeObserver(videoEndObserver)
            self.videoEndObserver = nil
        }
    }

    private func setOverlayVisible(_ visible: Bool, animated: Bool = true) {
        if visible == isOverlayVisible {
            if !visible, !animated {
                previousButton?.layer?.removeAllAnimations()
                nextButton?.layer?.removeAllAnimations()
                postLinkButton?.layer?.removeAllAnimations()
                countLabel?.layer?.removeAllAnimations()
                paletteView?.layer?.removeAllAnimations()
                previousButton?.alphaValue = 0
                nextButton?.alphaValue = 0
                postLinkButton?.alphaValue = 0
                countLabel?.alphaValue = 0
                paletteView?.alphaValue = 0
                paletteView?.isHidden = true
            }
            return
        }
        isOverlayVisible = visible
        if visible {
            ensureOverlayUI()
            ensurePaletteUI()
            paletteView?.isHidden = false
            layoutSubtreeIfNeeded()
        }
        if visible,
           let media = post?.media[safe: selectedMediaIndex] {
            preparePalette(for: media)
        }
        guard animated else {
            previousButton?.alphaValue = visible ? 1 : 0
            nextButton?.alphaValue = visible ? 1 : 0
            postLinkButton?.alphaValue = visible ? 1 : 0
            countLabel?.alphaValue = visible ? 1 : 0
            paletteView?.alphaValue = visible ? 1 : 0
            if !visible { paletteView?.isHidden = true }
            needsLayout = true
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.18
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            previousButton?.animator().alphaValue = visible ? 1 : 0
            nextButton?.animator().alphaValue = visible ? 1 : 0
            postLinkButton?.animator().alphaValue = visible ? 1 : 0
            countLabel?.animator().alphaValue = visible ? 1 : 0
            paletteView?.animator().alphaValue = visible ? 1 : 0
            if var paletteFrame = paletteView?.frame {
                paletteFrame.origin.y = visible ? 8 : -12
                paletteView?.animator().frame = paletteFrame
            }
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, !visible, !self.isOverlayVisible else { return }
                self.paletteView?.isHidden = true
            }
        }
    }

    private func preparePalette(for media: CollectedPostMedia) {
        if paletteMediaID != media.id {
            paletteTask?.cancel()
            paletteTask = nil
            paletteMediaID = media.id
            paletteColors = []
            showPaletteLoadingState()
        }
        guard isOverlayVisible else { return }
        guard !paletteButtons.isEmpty,
              paletteColors.count != paletteButtons.count,
              paletteTask == nil else { return }

        let mediaID = media.id
        paletteTask = Task { [weak self] in
            let colors = await MediaPaletteCache.shared.palette(for: media)
            guard !Task.isCancelled,
                  let self,
                  self.paletteMediaID == mediaID else { return }
            self.paletteTask = nil
            self.paletteColors = colors
            self.paintPalette(colors)
        }
    }

    private func showPaletteLoadingState() {
        paletteButtons.forEach { button in
            button.isEnabled = false
            button.toolTip = "Analyzing post colors"
            button.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.14).cgColor
            button.layer?.borderColor = NSColor.white.withAlphaComponent(0.12).cgColor
        }
    }

    private func paintPalette(_ colors: [PaletteColor]) {
        for (index, button) in paletteButtons.enumerated() {
            guard colors.indices.contains(index) else {
                button.isEnabled = false
                continue
            }
            let color = colors[index]
            button.isEnabled = true
            button.toolTip = "Copy \(color.hex)"
            button.layer?.backgroundColor = color.nsColor.cgColor
            button.layer?.borderColor = NSColor.white.withAlphaComponent(0.22).cgColor
        }
    }

    @objc private func copyPaletteColor(_ sender: NSButton) {
        guard paletteColors.indices.contains(sender.tag) else { return }
        let hex = paletteColors[sender.tag].hex
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(hex, forType: .string)
        showPaletteToast("Copied Hex: \(hex)")
    }

    private func showPaletteToast(_ message: String) {
        paletteToastTask?.cancel()
        guard let paletteToast,
              let paletteToastLabel,
              let toastLayer = paletteToast.layer else { return }
        toastLayer.removeAnimation(forKey: "palette-toast-opacity")
        paletteToastLabel.stringValue = message
        paletteToastLabel.needsDisplay = true
        needsLayout = true
        layoutSubtreeIfNeeded()

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        toastLayer.opacity = 1
        CATransaction.commit()
        let entrance = CABasicAnimation(keyPath: "opacity")
        entrance.fromValue = 0
        entrance.toValue = 1
        entrance.duration = 0.16
        entrance.timingFunction = CAMediaTimingFunction(name: .easeOut)
        toastLayer.add(entrance, forKey: "palette-toast-opacity")

        let task = DispatchWorkItem { [weak self] in
            guard let self, let layer = self.paletteToast?.layer else { return }
            let visibleOpacity = layer.presentation()?.opacity ?? layer.opacity
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.opacity = 0
            CATransaction.commit()
            let exit = CABasicAnimation(keyPath: "opacity")
            exit.fromValue = visibleOpacity
            exit.toValue = 0
            exit.duration = 0.28
            exit.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            layer.add(exit, forKey: "palette-toast-opacity")
        }
        paletteToastTask = task
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1, execute: task)
    }

    private static func makeLabel() -> NSTextField {
        let label = NSTextField(labelWithString: "")
        label.textColor = .white
        label.font = .systemFont(ofSize: 10, weight: .semibold)
        label.alignment = .center
        label.wantsLayer = true
        label.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.45).cgColor
        label.layer?.cornerRadius = 5
        return label
    }

    private static func makeButton(symbol: String) -> CardOverlayButton {
        let button = CardOverlayButton()
        button.isBordered = false
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        button.contentTintColor = .white
        button.wantsLayer = true
        button.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.46).cgColor
        button.layer?.cornerRadius = 15
        return button
    }

    private static func makePaletteToastLabel() -> NSTextField {
        let label = NSTextField(labelWithString: "")
        label.textColor = .white
        label.font = .systemFont(ofSize: 11, weight: .medium)
        label.alignment = .center
        return label
    }
}

private extension Collection {
    subscript(safe index: Index) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
#endif
