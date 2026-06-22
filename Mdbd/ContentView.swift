//
//  ContentView.swift
//  Mdbd
//
//  Created by Yonsan Kim on 2026/06/19.
//

import SwiftUI
import AVKit
import AVFoundation
import Combine
import ImageIO
#if os(macOS)
import AppKit
import Darwin
import CoreServices
#endif

struct ContentView: View {
    private let minimumColumnCount = 3
    private let maximumColumnCount = 6
    private let headerExternalHorizontalPadding: CGFloat = 6
    private let headerExternalTopPadding: CGFloat = 30
    private let meshColumnCount = 5
    private let meshRowCount = 5

    @State private var columnCount = 5
    @State private var isPointerOverHeader = false
    @State private var columnTransitionOpacity: CGFloat = 0
    @State private var columnTransitionGradientOffset: CGFloat = 0
    @State private var columnChangeTask: Task<Void, Never>?
    @State private var posts: [CollectedInstagramPost] = []
    @State private var gridRevealGeneration = 0
    @State private var refreshTask: Task<Void, Never>?
    @State private var previewPost: CollectedInstagramPost?
    @State private var collectionStatus = "Loading collector folder..."
    @State private var needsCollectionPermission = false
    #if os(macOS)
    @StateObject private var collectionMonitor = CollectionDirectoryMonitor()
    #endif
    @State private var meshPoints: [SIMD2<Float>] = [
        [0.0, 0.0], [0.25, 0.0], [0.55, 0.0], [0.78, 0.0], [1.0, 0.0],
        [0.0, 0.24], [0.24, 0.22], [0.52, 0.24], [0.77, 0.22], [1.0, 0.25],
        [0.0, 0.45], [0.25, 0.48], [0.5, 0.5], [0.76, 0.52], [1.0, 0.55],
        [0.0, 0.75], [0.23, 0.77], [0.5, 0.74], [0.75, 0.78], [1.0, 0.76],
        [0.0, 1.0], [0.22, 1.0], [0.45, 1.0], [0.72, 1.0], [1.0, 1.0]
    ]
    @State private var meshColors: [Color] = [
        .pink, .orange, .yellow, .orange, .pink,
        .purple, .red, .orange, .yellow, .mint,
        .indigo, .purple, .cyan, .green, .teal,
        .blue, .indigo, .purple, .cyan, .mint,
        .indigo, .blue, .indigo, .blue, .teal
    ]
    #if DEBUG
    @State private var selectedMeshPointIndex = 12
    @State private var isDraggingMeshPoint = false
    @State private var isPointerOverMeshControls = false
    #endif

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .topLeading) {
                NativePostGrid(
                    posts: posts,
                    columnCount: columnCount,
                    hoverEnabled: !isPointerOverHeader && previewPost == nil,
                    revealGeneration: gridRevealGeneration,
                    onPostSelected: { post in
                        withAnimation(.easeOut(duration: 0.22)) {
                            previewPost = post
                        }
                    }
                )
                .zIndex(0)

                bottomFade(height: geometry.size.height / 6)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .zIndex(2)

                if posts.isEmpty {
                    EmptyCollectionView(
                        status: collectionStatus,
                        showsGrantAccessButton: needsCollectionPermission,
                        grantAccess: grantCollectionFolderAccess
                    )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(.top, 170)
                        .zIndex(2)
                }

                HeaderDock(
                    canZoomOut: columnCount < maximumColumnCount,
                    canZoomIn: columnCount > minimumColumnCount,
                    zoomOut: zoomOut,
                    zoomIn: zoomIn,
                    refresh: refreshPosts,
                    linkInstagram: linkInstagram,
                    addCollection: addCollection,
                    deleteCollection: deleteCollection,
                    onHoverChanged: { isPointerOverHeader = $0 }
                )
                    .padding(.trailing, headerExternalHorizontalPadding)
                    .padding(.top, headerExternalTopPadding)
                    .frame(maxWidth: .infinity, alignment: .topTrailing)
                    .zIndex(3)

                windowDragArea()
                    .zIndex(4)

                columnTransitionMeshGradient()
                    .mask {
                        Rectangle()
                            .fill(
                                ShaderLibrary.verticalColumnTransitionGradient(
                                    .boundingRect,
                                    .float(columnTransitionGradientOffset)
                                )
                            )
                            .luminanceToAlpha()
                    }
                    .allowsHitTesting(false)
                    .opacity(columnTransitionOpacity)
                    .zIndex(5)

                if let previewPost {
                    PostPreview(
                        post: previewPost,
                        close: {
                            withAnimation(.easeOut(duration: 0.2)) {
                                self.previewPost = nil
                            }
                        }
                    )
                    .transition(.opacity)
                    .zIndex(20)
                }

//                #if DEBUG
//                meshPointEditor(size: geometry.size)
//                    .zIndex(6)
//
//                meshColorEditor()
//                    .padding(.top, 132)
//                    .padding(.trailing, 18)
//                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
//                    .zIndex(7)
//                #endif
            }
            .clipped()
        }
        .background(Color(red: 0, green: 0, blue: 0))
        .task {
            await loadCollectedPosts()
            gridRevealGeneration &+= 1
            #if os(macOS)
            collectionMonitor.start(rootURL: CollectedInstagramPostStore.collectionRootURL())
            #endif
        }
        #if os(macOS)
        .onChange(of: collectionMonitor.batch) { _, batch in
            guard !batch.paths.isEmpty else { return }
            Task { await loadCollectedPostChanges(batch.paths) }
        }
        .onDisappear {
            collectionMonitor.stop()
        }
        #endif
    }

    @ViewBuilder
    private func windowDragArea() -> some View {
        #if os(macOS)
        WindowDragSurface()
            .frame(width: 0, height: 0)
            .allowsHitTesting(false)
        #else
        EmptyView()
        #endif
    }

    private func bottomFade(height: CGFloat) -> some View {
        LinearGradient(
            stops: [
                .init(color: Color.black.opacity(0), location: 0),
                .init(color: Color.black.opacity(0.05), location: 0.25),
                .init(color: Color.black.opacity(0.22), location: 0.55),
                .init(color: Color.black.opacity(0.58), location: 0.82),
                .init(color: Color.black, location: 1)
            ],
            startPoint: .top,
            endPoint: .bottom
        )
        .frame(height: height)
        .allowsHitTesting(false)
    }

    private func columnTransitionMeshGradient() -> some View {
        MeshGradient(
            width: meshColumnCount,
            height: meshRowCount,
            points: meshPoints,
            colors: meshColors,
            background: .clear,
            smoothsColors: true,
            colorSpace: .perceptual
        )
    }

    #if DEBUG
    private func meshPointEditor(size: CGSize) -> some View {
        ZStack(alignment: .topLeading) {
            ForEach(meshPoints.indices, id: \.self) { index in
                Circle()
                    .fill(meshColors[index])
                    .stroke(.white.opacity(index == selectedMeshPointIndex ? 1 : 0.75), lineWidth: index == selectedMeshPointIndex ? 3 : 1)
                    .frame(width: index == selectedMeshPointIndex ? 18 : 14, height: index == selectedMeshPointIndex ? 18 : 14)
                    .shadow(color: .black.opacity(0.35), radius: 8)
                    .position(meshHandlePosition(for: index, in: size))
                    .gesture(
                        DragGesture()
                            .onChanged { value in
                                selectedMeshPointIndex = index
                                isDraggingMeshPoint = true
                                meshPoints[index] = SIMD2<Float>(
                                    Float((value.location.x / size.width).clamped(to: 0...1)),
                                    Float((value.location.y / size.height).clamped(to: 0...1))
                                )
                            }
                            .onEnded { _ in
                                isDraggingMeshPoint = false
                            }
                    )
                    .simultaneousGesture(
                        TapGesture()
                            .onEnded {
                                selectedMeshPointIndex = index
                            }
                    )
            }
        }
        .frame(width: size.width, height: size.height)
    }

    private func meshColorEditor() -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Mesh Point \(selectedMeshPointIndex + 1)")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)

            ColorPicker(
                "Color",
                selection: meshColorBinding(for: selectedMeshPointIndex),
                supportsOpacity: true
            )
            .labelsHidden()

            Text(meshPointDescription(for: selectedMeshPointIndex))
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.white.opacity(0.75))
        }
        .padding(12)
        .frame(width: 150, alignment: .leading)
        .background(.black.opacity(0.62), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(.white.opacity(0.18), lineWidth: 1)
        }
        .onHover { isPointerOverMeshControls = $0 }
    }

    private func meshColorBinding(for index: Int) -> Binding<Color> {
        Binding(
            get: {
                guard meshColors.indices.contains(index) else {
                    return .clear
                }

                return meshColors[index]
            },
            set: { newColor in
                guard meshColors.indices.contains(index) else {
                    return
                }

                meshColors[index] = newColor
            }
        )
    }

    private func meshPointDescription(for index: Int) -> String {
        guard meshPoints.indices.contains(index) else {
            return "x 0.00 y 0.00"
        }

        let point = meshPoints[index]
        return String(format: "x %.2f  y %.2f", point.x, point.y)
    }

    private func meshHandlePosition(for index: Int, in size: CGSize) -> CGPoint {
        CGPoint(
            x: CGFloat(meshPoints[index].x) * size.width,
            y: CGFloat(meshPoints[index].y) * size.height
        )
    }
    #endif

    private struct HeaderDock: View {
        let canZoomOut: Bool
        let canZoomIn: Bool
        let zoomOut: () -> Void
        let zoomIn: () -> Void
        let refresh: () -> Void
        let linkInstagram: () -> Void
        let addCollection: () -> Void
        let deleteCollection: () -> Void
        let onHoverChanged: (Bool) -> Void

        var body: some View {
            GlassEffectContainer(spacing: 0) {
                HStack(spacing: 0) {
                    HeaderButton(
                        systemName: "minus.magnifyingglass",
                        isEnabled: canZoomOut,
                        action: zoomOut
                    )

                    HeaderButton(
                        systemName: "plus.magnifyingglass",
                        isEnabled: canZoomIn,
                        action: zoomIn
                    )

                    HeaderButton(
                        systemName: "arrow.clockwise",
                        isEnabled: true,
                        action: refresh
                    )

                    HeaderMenuButton(
                        linkInstagram: linkInstagram,
                        addCollection: addCollection,
                        deleteCollection: deleteCollection
                    )
                }
                .frame(width: 172, height: 38)
                .glassEffect(
                    .regular.tint(.white.opacity(0.08)).interactive(),
                    in: Capsule()
                )
                .contentShape(Capsule())
            }
            .onContinuousHover { phase in
                switch phase {
                case .active:
                    onHoverChanged(true)
                case .ended:
                    onHoverChanged(false)
                }
            }
            .allowsHitTesting(true)
        }
    }

    private struct HeaderButton: View {
        let systemName: String
        let isEnabled: Bool
        let action: () -> Void

        @State private var isHovered = false

        var body: some View {
            Button(action: action) {
                Image(systemName: systemName)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(.primary.opacity(isEnabled ? 1 : 0.35))
                    .frame(width: 43, height: 38)
                    .background {
                        Circle()
                            .fill(Color.white.opacity(isHovered && isEnabled ? 0.34 : 0))
                            .scaleEffect(isHovered && isEnabled ? 0.82 : 0.62)
                    }
                    .contentShape(Rectangle())
                    .scaleEffect(isHovered && isEnabled ? 1.08 : 1)
            }
            .buttonStyle(.plain)
            .disabled(!isEnabled)
            .onHover { isHovered = $0 }
            .animation(.easeOut(duration: 0.16), value: isHovered)
            .allowsWindowActivationEventsIfAvailable()
        }
    }

    private struct HeaderMenuButton: View {
        let linkInstagram: () -> Void
        let addCollection: () -> Void
        let deleteCollection: () -> Void

        @State private var isHovered = false

        var body: some View {
            Menu {
                Button(action: linkInstagram) {
                    Label("Link Instagram", systemImage: "link")
                }

                Button(action: addCollection) {
                    Label("Add Collection", systemImage: "plus.rectangle.on.folder")
                }

                Button(role: .destructive, action: deleteCollection) {
                    Label("Delete", systemImage: "trash")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(.primary)
                    .frame(width: 43, height: 38)
                    .background {
                        Circle()
                            .fill(Color.white.opacity(isHovered ? 0.34 : 0))
                            .scaleEffect(isHovered ? 0.82 : 0.62)
                    }
                    .contentShape(Rectangle())
                    .scaleEffect(isHovered ? 1.08 : 1)
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .onHover { isHovered = $0 }
            .animation(.easeOut(duration: 0.16), value: isHovered)
            .allowsWindowActivationEventsIfAvailable()
        }
    }

    private func zoomOut() {
        changeColumnCount(to: columnCount + 1)
    }

    private func zoomIn() {
        changeColumnCount(to: columnCount - 1)
    }

    private func changeColumnCount(to newColumnCount: Int) {
        let clampedColumnCount = min(maximumColumnCount, max(minimumColumnCount, newColumnCount))

        guard clampedColumnCount != columnCount else {
            return
        }

        columnChangeTask?.cancel()
        columnChangeTask = Task { @MainActor in
            columnTransitionGradientOffset = 0

            withAnimation(.easeInOut(duration: 0.35)) {
                columnTransitionOpacity = 1.0
            }

            withAnimation(.easeInOut(duration: 1.0)) {
                columnTransitionGradientOffset = 1
            }

            try? await Task.sleep(nanoseconds: 400_000_000)

            guard !Task.isCancelled else {
                return
            }

            columnCount = clampedColumnCount

            //try? await Task.sleep(nanoseconds:  250_000_000)

            guard !Task.isCancelled else {
                return
            }

            withAnimation(.easeInOut(duration: 1.0)) {
                columnTransitionOpacity = 0
            }
        }
    }

    private func linkInstagram() {
        #if os(macOS)
        NSWorkspace.shared.open(URL(string: "https://www.instagram.com/")!)
        #endif
    }

    private func addCollection() {
        grantCollectionFolderAccess()
    }

    private func deleteCollection() {
    }

    private func refreshPosts() {
        refreshTask?.cancel()
        refreshTask = Task { @MainActor in
            await loadCollectedPosts()
            guard !Task.isCancelled else { return }
            if let previewPost,
               !posts.contains(where: { $0.id == previewPost.id }) {
                self.previewPost = nil
            }
            gridRevealGeneration &+= 1
        }
    }

    @MainActor
    private func loadCollectedPosts() async {
        var result = await Task.detached(priority: .utility) {
            CollectedInstagramPostStore.loadPosts()
        }.value
        guard !Task.isCancelled else { return }
        if posts != result.posts {
            posts = result.posts
        }
        collectionStatus = result.status
        needsCollectionPermission = result.needsPermission
        let rootURL = CollectedInstagramPostStore.collectionRootURL()
        await ManifestMediaDownloader.shared.downloadMissingMedia(in: rootURL)
        guard !Task.isCancelled else { return }
        result = await Task.detached(priority: .utility) {
            CollectedInstagramPostStore.loadPosts()
        }.value
        if posts != result.posts {
            posts = result.posts
        }
        collectionStatus = result.status
        needsCollectionPermission = result.needsPermission
    }

    @MainActor
    private func loadCollectedPostChanges(_: [URL]) async {
        let rootURL = CollectedInstagramPostStore.collectionRootURL()
        // A collector can publish a folder atomically with only post.json present.
        // Scan all manifests on every debounced folder event so no such folder is
        // missed when FSEvents reports only a parent-directory change.
        await ManifestMediaDownloader.shared.downloadMissingMedia(in: rootURL)
        guard !Task.isCancelled else { return }
        let result = await Task.detached(priority: .utility) {
            CollectedInstagramPostStore.loadPosts()
        }.value
        guard !Task.isCancelled else { return }
        let removedPost = posts.contains { existingPost in
            !result.posts.contains { $0.id == existingPost.id }
        }
        let postsChanged = posts != result.posts
        if postsChanged {
            posts = result.posts
        }
        if postsChanged || removedPost {
            gridRevealGeneration &+= 1
        }
        if let previewPost,
           !result.posts.contains(where: { $0.id == previewPost.id }) {
            self.previewPost = nil
        }
        collectionStatus = result.status
        needsCollectionPermission = result.needsPermission
    }

    @MainActor
    private func grantCollectionFolderAccess() {
        #if os(macOS)
        let panel = NSOpenPanel()
        panel.title = "Choose Instagram Collection Folder"
        panel.message = "Choose the instagram-collection folder so Mdbd can read posts saved by the collector."
        panel.prompt = "Grant Access"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: "/Users/yonsankim/Library/Application Support/MdbdCollector/Instagram Posts", isDirectory: true)

        if panel.runModal() == .OK, let url = panel.url {
            do {
                try CollectedInstagramPostStore.saveCollectionFolder(url)
                collectionMonitor.start(rootURL: url)
                Task {
                    await loadCollectedPosts()
                }
            } catch {
                collectionStatus = "Could not save folder permission: \(error.localizedDescription)"
                needsCollectionPermission = true
            }
        }
        #endif
    }
}

private struct EmptyCollectionView: View {
    let status: String
    let showsGrantAccessButton: Bool
    let grantAccess: () -> Void

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "folder")
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(.white.opacity(0.7))

            Text(status)
                .font(.caption.weight(.medium))
                .foregroundStyle(.white.opacity(0.76))
                .multilineTextAlignment(.center)
                .lineLimit(3)

            if showsGrantAccessButton {
                Button(action: grantAccess) {
                    Label("Grant Folder Access", systemImage: "lock.open")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(.white.opacity(0.9), in: Capsule())
                }
                .buttonStyle(.plain)
                .allowsWindowActivationEventsIfAvailable()
            }
        }
        .padding(18)
        .frame(maxWidth: 420)
    }
}

#if os(macOS)
actor LocalImageCache {
    static let shared = LocalImageCache()

    nonisolated(unsafe) private let cache = NSCache<NSString, CGImage>()
    private var jobs: [String: Task<CGImage?, Never>] = [:]

    private init() {
        cache.countLimit = 160
        cache.totalCostLimit = 320 * 1024 * 1024
    }

    func image(for url: URL, maximumPixelSize: Int) async -> CGImage? {
        let key = Self.cacheKey(for: url, maximumPixelSize: maximumPixelSize)
        if let cached = cache.object(forKey: key as NSString) { return cached }
        if let job = jobs[key] { return await job.value }

        let job = Task.detached(priority: .userInitiated) { () -> CGImage? in
            guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: maximumPixelSize
            ]
            return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        }
        jobs[key] = job
        let decoded = await job.value
        jobs[key] = nil

        if let decoded {
            cache.setObject(decoded, forKey: key as NSString, cost: decoded.bytesPerRow * decoded.height)
        }
        return decoded
    }

    nonisolated func cachedImage(for url: URL, maximumPixelSize: Int) -> CGImage? {
        cache.object(
            forKey: Self.cacheKey(for: url, maximumPixelSize: maximumPixelSize) as NSString
        )
    }

    nonisolated private static func cacheKey(for url: URL, maximumPixelSize: Int) -> String {
        "\(url.standardizedFileURL.path)#\(maximumPixelSize)"
    }
}

private struct WindowDragSurface: NSViewRepresentable {
    func makeNSView(context: Context) -> WindowDragView {
        WindowDragView()
    }

    func updateNSView(_ nsView: WindowDragView, context: Context) {}
}

private final class WindowDragView: NSView {
    private var restoredFrame: NSRect?
    private var titlebarMouseMonitor: Any?

    deinit {
        removeTitlebarMouseMonitor()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        removeTitlebarMouseMonitor()
        guard window != nil else { return }
        titlebarMouseMonitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) {
            [weak self] event in
            guard let self,
                  let window = self.window,
                  event.window === window,
                  event.clickCount == 2,
                  self.isNativeTitlebarPoint(event.locationInWindow, in: window),
                  !self.isStandardWindowButtonPoint(event.locationInWindow, in: window) else {
                return event
            }
            self.toggleVisibleScreenFill(for: window)
            return nil
        }
    }

    private func removeTitlebarMouseMonitor() {
        if let titlebarMouseMonitor {
            NSEvent.removeMonitor(titlebarMouseMonitor)
            self.titlebarMouseMonitor = nil
        }
    }

    private func isNativeTitlebarPoint(_ point: NSPoint, in window: NSWindow) -> Bool {
        point.y >= window.contentLayoutRect.maxY && point.y <= window.frame.height
    }

    private func isStandardWindowButtonPoint(_ point: NSPoint, in window: NSWindow) -> Bool {
        let buttonTypes: [NSWindow.ButtonType] = [.closeButton, .miniaturizeButton, .zoomButton]
        return buttonTypes.contains { buttonType in
            guard let button = window.standardWindowButton(buttonType),
                  let container = button.superview else { return false }
            let frameInWindow = container.convert(button.frame, to: nil)
            return frameInWindow.insetBy(dx: -5, dy: -5).contains(point)
        }
    }

    private func toggleVisibleScreenFill(for window: NSWindow) {
        guard !window.styleMask.contains(.fullScreen),
              let visibleFrame = window.screen?.visibleFrame ?? NSScreen.main?.visibleFrame else { return }
        let isFilled = approximatelyEqual(window.frame, visibleFrame)
        if isFilled, let restoredFrame {
            window.setFrame(restoredFrame, display: true, animate: true)
            self.restoredFrame = nil
        } else {
            restoredFrame = window.frame
            window.setFrame(visibleFrame, display: true, animate: true)
        }
    }

    private func approximatelyEqual(_ lhs: NSRect, _ rhs: NSRect) -> Bool {
        abs(lhs.minX - rhs.minX) < 2 &&
            abs(lhs.minY - rhs.minY) < 2 &&
            abs(lhs.width - rhs.width) < 2 &&
            abs(lhs.height - rhs.height) < 2
    }
}

actor LocalVideoPosterCache {
    static let shared = LocalVideoPosterCache()

    nonisolated(unsafe) private let cache = NSCache<NSString, CGImage>()
    private var jobs: [String: Task<CGImage?, Never>] = [:]

    private init() {
        cache.countLimit = 96
        cache.totalCostLimit = 192 * 1024 * 1024
    }

    func image(for url: URL, maximumPixelSize: Int) async -> CGImage? {
        let key = Self.cacheKey(for: url, maximumPixelSize: maximumPixelSize)
        if let cached = cache.object(forKey: key as NSString) { return cached }
        if let job = jobs[key] { return await job.value }

        let job = Task.detached(priority: .userInitiated) {
            await Self.generatePoster(for: url, maximumPixelSize: maximumPixelSize)
        }
        jobs[key] = job
        let image = await job.value
        jobs[key] = nil
        if let image {
            cache.setObject(
                image,
                forKey: key as NSString,
                cost: image.bytesPerRow * image.height
            )
        }
        return image
    }

    nonisolated func cachedImage(for url: URL, maximumPixelSize: Int) -> CGImage? {
        cache.object(
            forKey: Self.cacheKey(for: url, maximumPixelSize: maximumPixelSize) as NSString
        )
    }

    nonisolated private static func cacheKey(for url: URL, maximumPixelSize: Int) -> String {
        "\(url.standardizedFileURL.path)#\(maximumPixelSize)"
    }

    nonisolated private static func generatePoster(
        for url: URL,
        maximumPixelSize: Int
    ) async -> CGImage? {
        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maximumPixelSize, height: maximumPixelSize)
        generator.requestedTimeToleranceBefore = .positiveInfinity
        generator.requestedTimeToleranceAfter = .positiveInfinity
        return await withCheckedContinuation { continuation in
            generator.generateCGImageAsynchronously(for: .zero) { image, _, error in
                continuation.resume(returning: error == nil ? image : nil)
            }
        }
    }
}

final class VideoPlayerPool {
    static let shared = VideoPlayerPool(maximumPlayerCount: 16)

    final class Lease {
        let player: AVQueuePlayer
        let layer: AVPlayerLayer

        init() {
            player = AVQueuePlayer()
            player.isMuted = true
            player.automaticallyWaitsToMinimizeStalling = false
            player.actionAtItemEnd = .none
            player.preventsDisplaySleepDuringVideoPlayback = false

            layer = AVPlayerLayer(player: player)
            // Portrait media fills horizontally; landscape media fills vertically.
            layer.videoGravity = .resizeAspectFill
            layer.backgroundColor = NSColor.clear.cgColor
            layer.masksToBounds = true
            layer.needsDisplayOnBoundsChange = true
        }
    }

    private let maximumPlayerCount: Int
    private var createdPlayerCount = 0
    private var available: [Lease] = []

    private init(maximumPlayerCount: Int) {
        self.maximumPlayerCount = maximumPlayerCount
    }

    func acquire() -> Lease? {
        if let lease = available.popLast() {
            return lease
        }
        guard createdPlayerCount < maximumPlayerCount else {
            return nil
        }
        createdPlayerCount += 1
        return Lease()
    }

    func release(_ lease: Lease) {
        lease.player.pause()
        lease.player.removeAllItems()
        lease.layer.removeFromSuperlayer()
        available.append(lease)
    }
}

#endif

struct CollectedInstagramPost: Identifiable, Equatable, Sendable {
    let id: String
    let folderURL: URL
    let permalink: URL?
    let media: [CollectedPostMedia]
}

struct CollectedPostMedia: Identifiable, Equatable, Sendable {
    let id: String
    let url: URL
    let kind: MediaKind
}

enum MediaKind: Equatable, Sendable {
    case image
    case video
}

private struct CollectedInstagramPostLoadResult: Sendable {
    let posts: [CollectedInstagramPost]
    let status: String
    let needsPermission: Bool
}

#if os(macOS)
private struct CollectionChangeBatch: Equatable, Sendable {
    let sequence: Int
    let paths: [URL]

    static let empty = CollectionChangeBatch(sequence: 0, paths: [])
}

private final class CollectionDirectoryMonitor: ObservableObject {
    @Published private(set) var batch = CollectionChangeBatch.empty

    private var rootURL: URL?
    private var stream: FSEventStreamRef?
    private var pendingPaths = Set<URL>()
    private var refreshTask: Task<Void, Never>?

    nonisolated(unsafe) private static let callback: FSEventStreamCallback = {
        _, clientInfo, _, eventPaths, _, _ in
        guard let clientInfo else { return }
        let monitor = Unmanaged<CollectionDirectoryMonitor>
            .fromOpaque(clientInfo)
            .takeUnretainedValue()
        let paths = unsafeBitCast(eventPaths, to: NSArray.self)
            .compactMap { $0 as? String }
            .map { URL(fileURLWithPath: $0) }
        Task { @MainActor in
            monitor.receive(paths)
        }
    }

    func start(rootURL: URL) {
        guard self.rootURL != rootURL || stream == nil else { return }
        stop()
        self.rootURL = rootURL

        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )
        let flags = FSEventStreamCreateFlags(
            kFSEventStreamCreateFlagFileEvents |
            kFSEventStreamCreateFlagNoDefer |
            kFSEventStreamCreateFlagUseCFTypes
        )
        guard let stream = FSEventStreamCreate(
            kCFAllocatorDefault,
            Self.callback,
            &context,
            [rootURL.path] as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            0.25,
            flags
        ) else { return }

        self.stream = stream
        FSEventStreamSetDispatchQueue(stream, .global(qos: .utility))
        FSEventStreamStart(stream)
    }

    func stop() {
        refreshTask?.cancel()
        refreshTask = nil
        pendingPaths.removeAll()
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
        stream = nil
    }

    private func receive(_ paths: [URL]) {
        pendingPaths.formUnion(paths)
        refreshTask?.cancel()
        refreshTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled, let self else { return }
            let paths = pendingPaths.sorted { $0.path < $1.path }
            pendingPaths.removeAll()
            batch = CollectionChangeBatch(sequence: batch.sequence &+ 1, paths: paths)
        }
    }
}
#endif

private enum CollectedInstagramPostStore {
    nonisolated private static let collectionURL = URL(fileURLWithPath: "/Users/yonsankim/Library/Application Support/MdbdCollector/Instagram Posts/instagram-collection", isDirectory: true)
    nonisolated private static let bookmarkKey = "MdbdCollectorCollectionFolderBookmark"

    nonisolated static func collectionRootURL() -> URL {
        resolvedCollectionURL()
    }

    nonisolated static func loadPosts() -> CollectedInstagramPostLoadResult {
        let rootURL = resolvedCollectionURL()
        _ = rootURL.startAccessingSecurityScopedResource()

        do {
            let posts = try loadPostsRecursively(from: rootURL)

            if posts.isEmpty {
                return CollectedInstagramPostLoadResult(
                    posts: [],
                    status: "No media files found in \(rootURL.path)",
                    needsPermission: false
                )
            }

            return CollectedInstagramPostLoadResult(
                posts: posts,
                status: "Loaded \(posts.count) posts",
                needsPermission: false
            )
        } catch {
            return CollectedInstagramPostLoadResult(
                posts: [],
                status: "Mdbd needs permission to read \(rootURL.path)",
                needsPermission: true
            )
        }
    }

    nonisolated static func loadChanges(
        to existingPosts: [CollectedInstagramPost],
        changedURLs: [URL]
    ) -> CollectedInstagramPostLoadResult {
        let rootURL = resolvedCollectionURL().standardizedFileURL
        _ = rootURL.startAccessingSecurityScopedResource()
        let rootPath = rootURL.path
        var affectedFolders = Set<URL>()

        for changedURL in changedURLs {
            let path = changedURL.standardizedFileURL.path
            guard path == rootPath || path.hasPrefix(rootPath + "/") else { continue }
            let relativePath = path == rootPath ? "" : String(path.dropFirst(rootPath.count + 1))
            let components = relativePath.split(separator: "/", omittingEmptySubsequences: true)

            // Root and collection-level changes can add or remove multiple post folders.
            guard components.count >= 2 else {
                return loadPosts()
            }

            affectedFolders.insert(
                rootURL
                    .appendingPathComponent(String(components[0]), isDirectory: true)
                    .appendingPathComponent(String(components[1]), isDirectory: true)
            )
        }

        var postsByFolder = Dictionary(
            uniqueKeysWithValues: existingPosts.map { ($0.folderURL.standardizedFileURL.path, $0) }
        )
        for folderURL in affectedFolders {
            let key = folderURL.standardizedFileURL.path
            if let post = loadPost(from: folderURL) {
                postsByFolder[key] = post
            } else {
                postsByFolder.removeValue(forKey: key)
            }
        }

        let posts = postsByFolder.values.sorted {
            $0.folderURL.path.localizedStandardCompare($1.folderURL.path) == .orderedAscending
        }
        return CollectedInstagramPostLoadResult(
            posts: posts,
            status: posts.isEmpty ? "No media files found in \(rootURL.path)" : "Loaded \(posts.count) posts",
            needsPermission: false
        )
    }

    nonisolated static func saveCollectionFolder(_ url: URL) throws {
        _ = url.startAccessingSecurityScopedResource()
        let bookmark = try url.bookmarkData(
            options: [.withSecurityScope],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        UserDefaults.standard.set(bookmark, forKey: bookmarkKey)
    }

    nonisolated private static func resolvedCollectionURL() -> URL {
        guard let bookmark = UserDefaults.standard.data(forKey: bookmarkKey) else {
            return normalizedCollectionRoot(collectionURL)
        }

        do {
            var isStale = false
            let url = try URL(
                resolvingBookmarkData: bookmark,
                options: [.withSecurityScope],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            )

            if isStale {
                try saveCollectionFolder(url)
            }

            return normalizedCollectionRoot(url)
        } catch {
            UserDefaults.standard.removeObject(forKey: bookmarkKey)
            return normalizedCollectionRoot(collectionURL)
        }
    }

    nonisolated private static func normalizedCollectionRoot(_ selectedURL: URL) -> URL {
        // Keep the security-scoped URL intact. Resolving a bookmarked symlink creates a
        // different URL that no longer carries the user's read/write permission.
        let selected = selectedURL.standardizedFileURL
        if selected.lastPathComponent == "instagram-collection" {
            return selected
        }
        let child = selected.appendingPathComponent("instagram-collection", isDirectory: true)
        return child.isDirectory ? child.standardizedFileURL : selected
    }

    nonisolated private static func loadPostsRecursively(from folderURL: URL) throws -> [CollectedInstagramPost] {
        if let post = loadPost(from: folderURL) {
            return [post]
        }

        let childFolders = try FileManager.default.contentsOfDirectory(
            at: folderURL,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        )

        return try childFolders
            .filter(\.isDirectory)
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            .flatMap(loadPostsRecursively)
    }

    nonisolated private static func loadPost(from folderURL: URL) -> CollectedInstagramPost? {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: folderURL,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }

        let media = files
            .compactMap(CollectedPostMedia.init(fileURL:))
            .sorted { $0.url.lastPathComponent.localizedStandardCompare($1.url.lastPathComponent) == .orderedAscending }

        guard !media.isEmpty else {
            return nil
        }

        return CollectedInstagramPost(
            id: folderURL.path,
            folderURL: folderURL,
            permalink: loadPermalink(from: folderURL),
            media: media
        )
    }

    nonisolated private static func loadPermalink(from folderURL: URL) -> URL? {
        struct Manifest: Decodable {
            let permalink: String?
        }

        let manifestURL = folderURL.appendingPathComponent("post.json")
        guard let data = try? Data(contentsOf: manifestURL),
              let value = try? JSONDecoder().decode(Manifest.self, from: data).permalink,
              let url = URL(string: value),
              url.scheme == "https",
                let host = url.host?.lowercased(),
              host == "instagram.com" || host.hasSuffix(".instagram.com") else {
            return nil
        }
        let components = url.pathComponents.filter { $0 != "/" }
        guard components.count >= 2, components[0] == "p" || components[0] == "reel" else {
            return nil
        }
        return url
    }
}


private extension CollectedPostMedia {
    nonisolated init?(fileURL: URL) {
        let fileExtension = fileURL.pathExtension.lowercased()

        if ["avif", "heic", "jpeg", "jpg", "png", "webp"].contains(fileExtension) {
            self.init(id: fileURL.path, url: fileURL, kind: .image)
        } else if ["m4v", "mov", "mp4"].contains(fileExtension) {
            self.init(id: fileURL.path, url: fileURL, kind: .video)
        } else {
            return nil
        }
    }
}

private extension URL {
    nonisolated var isDirectory: Bool {
        (try? resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }
}

#Preview {
    ContentView()
}

private extension Comparable {
    func clamped(to range: ClosedRange<Self>) -> Self {
        min(max(self, range.lowerBound), range.upperBound)
    }
}

#if os(macOS)
private extension View {
    func allowsWindowActivationEventsIfAvailable() -> some View {
        allowsWindowActivationEvents()
    }
}
#else
private extension View {
    func allowsWindowActivationEventsIfAvailable() -> some View {
        self
    }
}
#endif
