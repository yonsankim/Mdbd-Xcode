#if os(macOS)
import AppKit
import AVKit
import Combine
import ImageIO
import SwiftUI

struct PostPreview: View {
    private enum PreviewTab {
        case post
        case styleframes
    }

    let post: CollectedInstagramPost
    let close: () -> Void

    @State private var selectedIndex = 0
    @State private var navigationDirection = 1
    @State private var palette: [PaletteColor] = []
    @State private var copiedHex: String?
    @State private var copyTask: Task<Void, Never>?
    @State private var selectedTab = PreviewTab.post
    @State private var styleframes: [CapturedStyleframe] = []
    @State private var styleframeItemIndex = 0
    @State private var selectedStyleframeIDs = Set<String>()
    @State private var styleframeFrames: [String: CGRect] = [:]
    @State private var dragSelectionStart: CGPoint?
    @State private var dragSelectionCurrent: CGPoint?
    @State private var dragSelectionBase = Set<String>()
    @State private var showsStyleframeDeleteConfirmation = false
    @State private var isCapturingFrame = false
    @StateObject private var videoController = PreviewVideoController()
    @FocusState private var isFocused: Bool

    private var media: CollectedPostMedia {
        post.media[selectedIndex]
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Rectangle()
                    .fill(.black.opacity(0.62))
                    .background(.ultraThinMaterial)
                    .contentShape(Rectangle())
                    .onTapGesture(perform: dismiss)

                previewPanel
                    .frame(
                        width: min(geometry.size.width * 0.82, 1100),
                        height: min(geometry.size.height * 0.84, 860)
                    )
                    .padding(16)
                    .transition(.scale(scale: 0.975).combined(with: .opacity))
            }
        }
        .ignoresSafeArea()
        .focusable()
        .focused($isFocused)
        .onExitCommand(perform: dismiss)
        .onKeyPress(.escape) {
            dismiss()
            return .handled
        }
        .onAppear { isFocused = true }
        .onDisappear {
            copyTask?.cancel()
            videoController.clear()
        }
        .background {
            PreviewKeyboardMonitor { event in
                handleKeyEvent(event)
            }
            .frame(width: 0, height: 0)
        }
        .task(id: media.id) {
            switch media.kind {
            case .image:
                videoController.clear()
            case .video:
                videoController.configure(url: media.url)
            }
            palette = []
            palette = await MediaPaletteCache.shared.palette(for: media)
        }
        .task(id: post.id) {
            styleframes = await StyleframeStore.load(from: post.folderURL)
            styleframeItemIndex = videoItemIndexes.first ?? 0
        }
        .alert(
            selectedStyleframeIDs.count == 1 ? "Delete Styleframe?" : "Delete Styleframes?",
            isPresented: $showsStyleframeDeleteConfirmation
        ) {
            Button("Cancel", role: .cancel) {}
            Button("Delete", role: .destructive) {
                deleteSelectedStyleframes()
            }
        } message: {
            Text("This permanently deletes \(selectedStyleframeIDs.count) selected styleframe\(selectedStyleframeIDs.count == 1 ? "" : "s") from disk.")
        }
    }

    private var previewPanel: some View {
        ZStack(alignment: .topTrailing) {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color(red: 0.025, green: 0.045, blue: 0.052).opacity(0.94))
                .shadow(color: .black.opacity(0.46), radius: 40, y: 18)

            VStack(spacing: 0) {
                previewTabs

                Group {
                    switch selectedTab {
                    case .post:
                        mediaStage
                    case .styleframes:
                        styleframesPane
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }

            HStack(spacing: 8) {
                if post.permalink != nil {
                    postLinkButton
                }
                closeButton
            }
                .padding(16)
        }
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var previewTabs: some View {
        HStack(spacing: 4) {
            previewTabButton("Post", tab: .post)
            previewTabButton("Styleframes  \(styleframes.count)", tab: .styleframes)
            Spacer()
        }
        .padding(.leading, 8)
        .padding(.trailing, 64)
        .padding(.vertical, 8)
        .background(Color(red: 0.025, green: 0.045, blue: 0.052).opacity(0.96))
        .overlay(alignment: .bottom) {
            Rectangle().fill(.white.opacity(0.1)).frame(height: 1)
        }
    }

    private func previewTabButton(_ title: String, tab: PreviewTab) -> some View {
        Button {
            withAnimation(.easeOut(duration: 0.18)) {
                selectedTab = tab
            }
            if tab == .styleframes {
                videoController.pause()
                if videoItemIndexes.contains(selectedIndex) {
                    styleframeItemIndex = selectedIndex
                }
            } else {
                videoController.resumeIfNotInspecting()
            }
        } label: {
            Text(title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(selectedTab == tab ? .white : .white.opacity(0.56))
                .padding(.horizontal, 12)
                .frame(height: 34)
                .background(
                    selectedTab == tab ? .white.opacity(0.1) : .clear,
                    in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                )
                .glassEffect(
                    selectedTab == tab ? .regular.interactive() : .identity,
                    in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                )
        }
        .buttonStyle(.plain)
    }

    private var mediaStage: some View {
        ZStack {
            ZStack {
                PreviewMedia(media: media, videoController: videoController)
                    .id(media.id)
                    .transition(mediaTransition)
            }
            .animation(.easeInOut(duration: 0.28), value: selectedIndex)
            .clipped()

            if post.media.count > 1 {
                HStack {
                    navigationButton(symbol: "chevron.left", action: previous)
                        .opacity(selectedIndex == 0 ? 0.35 : 1)
                        .disabled(selectedIndex == 0)
                    Spacer()
                    navigationButton(symbol: "chevron.right", action: next)
                        .opacity(selectedIndex == post.media.count - 1 ? 0.35 : 1)
                        .disabled(selectedIndex == post.media.count - 1)
                }
                .padding(8)
            }

            VStack {
                if let copiedHex {
                    Text("Copied Hex: \(copiedHex)")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .glassEffect(
                            .regular.tint(.black.opacity(0.28)),
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                        )
                        .transition(.move(edge: .top).combined(with: .opacity))
                }

                Spacer()
            }
            .padding(8)
            .allowsHitTesting(true)

            VStack {
                Spacer()
                ZStack {
                    paletteRow

                    if media.kind == .video, videoController.showsFrameCounter {
                        HStack {
                            Spacer()
                            HStack(spacing: 8) {
                                captureButton
                                frameCounter
                            }
                        }
                    }
                }
                .padding(.horizontal, 8)
                .padding(.bottom, media.kind == .video ? 70 : 36)
            }

            VStack {
                Spacer()
                HStack {
                    Spacer()
                    Text("\(selectedIndex + 1)/\(post.media.count)")
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .glassEffect(.regular.tint(.black.opacity(0.24)), in: Capsule())
                }
                .padding(8)
            }
        }
    }

    private var frameCounter: some View {
        HStack(spacing: 2) {
            Text("\(videoController.displayFPS) FPS")
                .foregroundStyle(.white.opacity(0.68))
                .padding(.trailing, 6)
            Text("Frame")
            Text("\(videoController.currentFrame)")
                .frame(minWidth: 32, alignment: .trailing)
            Text("/")
                .frame(width: 6, alignment: .center)
            Text("\(videoController.totalFrames)")
                .frame(minWidth: 32, alignment: .leading)
        }
        .font(.system(size: 11, weight: .medium).monospacedDigit())
        .foregroundStyle(.white)
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .glassEffect(
            .regular.tint(.black.opacity(0.28)),
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
    }

    private var captureButton: some View {
        Button {
            captureCurrentFrame()
        } label: {
            ZStack {
                Image(systemName: "camera.viewfinder")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(.white.opacity(0.92))
                if isCapturingFrame {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(.white)
                }
            }
            .frame(width: 36, height: 36)
            .glassEffect(
                .regular.tint(.black.opacity(0.22)).interactive(),
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
        }
        .buttonStyle(.plain)
        .disabled(isCapturingFrame)
        .help("Capture styleframe")
    }

    private var videoItemIndexes: [Int] {
        post.media.enumerated().compactMap { index, item in
            item.kind == .video ? index : nil
        }
    }

    private var filteredStyleframes: [CapturedStyleframe] {
        styleframes.filter { $0.itemIndex == styleframeItemIndex }
    }

    private var styleframesPane: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Styleframes")
                        .font(.system(size: 20, weight: .medium))
                    Text(styleframeSummary)
                        .font(.system(size: 12))
                        .foregroundStyle(.white.opacity(0.58))
                }

                Spacer()

                HStack(spacing: 4) {
                    ForEach(Array(videoItemIndexes.enumerated()), id: \.element) { videoNumber, itemIndex in
                        Button("Video \(videoNumber + 1)") {
                            styleframeItemIndex = itemIndex
                            selectedStyleframeIDs.removeAll()
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(styleframeItemIndex == itemIndex ? .white : .white.opacity(0.58))
                        .padding(.horizontal, 12)
                        .frame(height: 32)
                        .background(
                            styleframeItemIndex == itemIndex ? .white.opacity(0.1) : .clear,
                            in: RoundedRectangle(cornerRadius: 9, style: .continuous)
                        )
                    }
                }

                if !selectedStyleframeIDs.isEmpty {
                    Button(role: .destructive) {
                        showsStyleframeDeleteConfirmation = true
                    } label: {
                        Label("Delete", systemImage: "trash")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .transition(.opacity.combined(with: .scale(scale: 0.94)))
                }
            }
            .animation(.easeOut(duration: 0.18), value: selectedStyleframeIDs.isEmpty)

            if videoItemIndexes.isEmpty {
                ContentUnavailableView("No videos in this post", systemImage: "video.slash")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .foregroundStyle(.white.opacity(0.55))
            } else if filteredStyleframes.isEmpty {
                ContentUnavailableView("No captured frames", systemImage: "photo.on.rectangle.angled")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .foregroundStyle(.white.opacity(0.55))
            } else {
                ZStack(alignment: .topLeading) {
                    ScrollView {
                        LazyVGrid(
                            columns: [GridItem(.adaptive(minimum: 220), spacing: 10)],
                            alignment: .leading,
                            spacing: 10
                        ) {
                            ForEach(Array(filteredStyleframes.enumerated()), id: \.element.id) { index, styleframe in
                                StyleframeCard(
                                    styleframe: styleframe,
                                    sequence: index + 1,
                                    isSelected: selectedStyleframeIDs.contains(styleframe.id)
                                )
                                .background {
                                    GeometryReader { proxy in
                                        Color.clear.preference(
                                            key: StyleframeFramePreferenceKey.self,
                                            value: [styleframe.id: proxy.frame(in: .named("styleframe-selection"))]
                                        )
                                    }
                                }
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    selectStyleframe(styleframe.id)
                                }
                                .contextMenu {
                                    Button("Copy") {
                                        copyStyleframes(
                                            ids: selectedStyleframeIDs.contains(styleframe.id)
                                                ? selectedStyleframeIDs
                                                : [styleframe.id]
                                        )
                                    }
                                }
                            }
                        }
                    }
                    .scrollIndicators(.hidden)

                    if let selectionRectangle {
                        Rectangle()
                            .fill(Color.accentColor.opacity(0.12))
                            .overlay {
                                Rectangle().stroke(Color.accentColor.opacity(0.9), lineWidth: 1)
                            }
                            .frame(width: selectionRectangle.width, height: selectionRectangle.height)
                            .offset(x: selectionRectangle.minX, y: selectionRectangle.minY)
                            .allowsHitTesting(false)
                    }
                }
                .coordinateSpace(name: "styleframe-selection")
                .onPreferenceChange(StyleframeFramePreferenceKey.self) { styleframeFrames = $0 }
                .highPriorityGesture(styleframeSelectionGesture)
                .contextMenu {
                    if !selectedStyleframeIDs.isEmpty {
                        Button("Copy") {
                            copyStyleframes(ids: selectedStyleframeIDs)
                        }
                    }
                }
            }
        }
        .foregroundStyle(.white)
        .padding(16)
    }

    private var styleframeSummary: String {
        let count = filteredStyleframes.count
        let videoNumber = (videoItemIndexes.firstIndex(of: styleframeItemIndex) ?? 0) + 1
        return count == 0
            ? "No captured frames for Video \(videoNumber)"
            : "\(count) captured frame\(count == 1 ? "" : "s") from Video \(videoNumber)"
    }

    private var paletteRow: some View {
        HStack(spacing: 8) {
            ForEach(Array(palette.enumerated()), id: \.offset) { _, color in
                Button {
                    copy(color)
                } label: {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color(nsColor: color.nsColor))
                        .frame(width: 44, height: 44)
                        .overlay {
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .stroke(.white.opacity(0.22), lineWidth: 1)
                        }
                        .contentShape(Rectangle().inset(by: -4))
                }
                .buttonStyle(.plain)
                .help("Copy \(color.hex)")
            }
        }
        .padding(10)
        .glassEffect(
            .regular.tint(.black.opacity(0.16)).interactive(),
            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
        )
        .opacity(palette.isEmpty ? 0 : 1)
        .animation(.easeOut(duration: 0.18), value: palette)
    }

    private var closeButton: some View {
        Button(action: dismiss) {
            Image(systemName: "xmark")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 42, height: 42)
                .glassEffect(
                    .regular.tint(.black.opacity(0.22)).interactive(),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                )
        }
        .buttonStyle(.plain)
        .keyboardShortcut(.cancelAction)
    }

    private var postLinkButton: some View {
        Button {
            guard let permalink = post.permalink else { return }
            NSWorkspace.shared.open(permalink)
        } label: {
            Image(systemName: "arrow.up.forward")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 42, height: 42)
                .glassEffect(
                    .regular.tint(.black.opacity(0.22)).interactive(),
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                )
                .contentShape(Rectangle().inset(by: -6))
        }
        .buttonStyle(.plain)
        .help("Open post on Instagram")
    }

    private func navigationButton(symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(.primary)
                .frame(width: 44, height: 44)
                .glassEffect(.regular.interactive(), in: Circle())
        }
        .buttonStyle(.plain)
    }

    private var mediaTransition: AnyTransition {
        .asymmetric(
            insertion: .move(edge: navigationDirection > 0 ? .trailing : .leading).combined(with: .opacity),
            removal: .move(edge: navigationDirection > 0 ? .leading : .trailing).combined(with: .opacity)
        )
    }

    private func previous() {
        guard selectedIndex > 0 else { return }
        navigationDirection = -1
        withAnimation(.easeInOut(duration: 0.28)) {
            selectedIndex -= 1
        }
    }

    private func next() {
        guard selectedIndex < post.media.count - 1 else { return }
        navigationDirection = 1
        withAnimation(.easeInOut(duration: 0.28)) {
            selectedIndex += 1
        }
    }

    private func copy(_ color: PaletteColor) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(color.hex, forType: .string)
        copyTask?.cancel()
        withAnimation(.easeOut(duration: 0.14)) {
            copiedHex = color.hex
        }
        copyTask = Task {
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.2)) {
                copiedHex = nil
            }
        }
    }

    private func captureCurrentFrame() {
        guard media.kind == .video, !isCapturingFrame else { return }
        isCapturingFrame = true
        Task {
            if let styleframe = await videoController.captureStyleframe(
                postFolder: post.folderURL,
                itemIndex: selectedIndex
            ) {
                styleframes.append(styleframe)
                styleframes.sort(by: CapturedStyleframe.sortOrder)
                styleframeItemIndex = selectedIndex
            }
            isCapturingFrame = false
        }
    }

    private var selectionRectangle: CGRect? {
        guard let start = dragSelectionStart, let current = dragSelectionCurrent else { return nil }
        return CGRect(
            x: min(start.x, current.x),
            y: min(start.y, current.y),
            width: abs(current.x - start.x),
            height: abs(current.y - start.y)
        )
    }

    private var styleframeSelectionGesture: some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .named("styleframe-selection"))
            .onChanged { value in
                if dragSelectionStart == nil {
                    dragSelectionStart = value.startLocation
                    dragSelectionBase = NSEvent.modifierFlags.contains(.command)
                        ? selectedStyleframeIDs
                        : []
                }
                dragSelectionCurrent = value.location
                guard let selectionRectangle else { return }
                let hits = Set(styleframeFrames.compactMap { id, frame in
                    frame.intersects(selectionRectangle) ? id : nil
                })
                selectedStyleframeIDs = dragSelectionBase.union(hits)
            }
            .onEnded { _ in
                dragSelectionStart = nil
                dragSelectionCurrent = nil
                dragSelectionBase.removeAll()
            }
    }

    private func selectStyleframe(_ id: String) {
        if NSEvent.modifierFlags.contains(.command) {
            if selectedStyleframeIDs.contains(id) {
                selectedStyleframeIDs.remove(id)
            } else {
                selectedStyleframeIDs.insert(id)
            }
        } else {
            selectedStyleframeIDs = [id]
        }
    }

    private func copyStyleframes(ids: Set<String>) {
        let selected = styleframes
            .filter { ids.contains($0.id) }
            .sorted(by: CapturedStyleframe.sortOrder)
        let pasteboardItems = selected.compactMap { styleframe -> NSPasteboardItem? in
            guard let png = try? Data(contentsOf: styleframe.url) else { return nil }
            let item = NSPasteboardItem()
            item.setData(png, forType: .png)
            item.setString(styleframe.url.absoluteString, forType: .fileURL)
            return item
        }
        guard !pasteboardItems.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects(pasteboardItems)
    }

    private func deleteSelectedStyleframes() {
        let deletingIDs = selectedStyleframeIDs
        let deletingFrames = styleframes.filter { deletingIDs.contains($0.id) }
        Task {
            let deletedIDs = await StyleframeStore.delete(deletingFrames)
            styleframes.removeAll { deletedIDs.contains($0.id) }
            selectedStyleframeIDs.subtract(deletedIDs)
        }
    }

    private func dismiss() {
        copyTask?.cancel()
        close()
    }

    private func handleKeyEvent(_ event: NSEvent) -> Bool {
        switch event.keyCode {
        case 53:
            dismiss()
            return true
        case 123:
            guard selectedTab == .post, media.kind == .video else { return false }
            videoController.step(by: -1)
            return true
        case 124:
            guard selectedTab == .post, media.kind == .video else { return false }
            videoController.step(by: 1)
            return true
        case 8 where event.modifierFlags.contains(.command):
            guard selectedTab == .styleframes, !selectedStyleframeIDs.isEmpty else { return false }
            copyStyleframes(ids: selectedStyleframeIDs)
            return true
        default:
            return false
        }
    }
}

private struct PreviewMedia: View {
    let media: CollectedPostMedia
    @ObservedObject var videoController: PreviewVideoController

    var body: some View {
        switch media.kind {
        case .image:
            if let image = NSImage(contentsOf: media.url) {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                mediaUnavailable
            }
        case .video:
            PreviewVideo(controller: videoController)
        }
    }

    private var mediaUnavailable: some View {
        ContentUnavailableView("Media unavailable", systemImage: "photo.badge.exclamationmark")
            .foregroundStyle(.white.opacity(0.7))
    }
}

private struct PreviewVideo: View {
    @ObservedObject var controller: PreviewVideoController

    var body: some View {
        VideoPlayer(player: controller.player)
    }
}

private struct StyleframeCard: View {
    let styleframe: CapturedStyleframe
    let sequence: Int
    let isSelected: Bool

    var body: some View {
        ZStack(alignment: .bottom) {
            if let image = NSImage(contentsOf: styleframe.url) {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity)
            }

            HStack {
                Text("\(sequence)")
                Spacer()
                Text(styleframe.formattedTime)
            }
            .font(.system(size: 11, weight: .medium).monospacedDigit())
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
            .frame(height: 28)
            .background(.black.opacity(0.58))
        }
        .frame(minHeight: 130)
        .background(.white.opacity(0.06))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(isSelected ? Color.accentColor : .clear, lineWidth: 3)
        }
        .overlay(alignment: .topTrailing) {
            if isSelected {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 20, weight: .semibold))
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, Color.accentColor)
                    .padding(8)
            }
        }
    }
}

private struct StyleframeFramePreferenceKey: PreferenceKey {
    static var defaultValue: [String: CGRect] = [:]

    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

private struct CapturedStyleframe: Identifiable, Sendable {
    let url: URL
    let itemIndex: Int
    let currentTime: Double
    let frame: Int

    nonisolated var id: String { url.path }

    var formattedTime: String {
        let seconds = max(Int(currentTime.rounded(.down)), 0)
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }

    nonisolated static func sortOrder(_ lhs: Self, _ rhs: Self) -> Bool {
        lhs.url.lastPathComponent.localizedStandardCompare(rhs.url.lastPathComponent) == .orderedAscending
    }
}

private enum StyleframeStore {
    nonisolated static func load(from postFolder: URL) async -> [CapturedStyleframe] {
        await Task.detached(priority: .utility) {
            let folder = postFolder.appendingPathComponent("Styleframes", isDirectory: true)
            guard let files = try? FileManager.default.contentsOfDirectory(
                at: folder,
                includingPropertiesForKeys: nil,
                options: [.skipsHiddenFiles]
            ) else { return [] }
            return files.compactMap(styleframe(from:)).sorted(by: CapturedStyleframe.sortOrder)
        }.value
    }

    nonisolated static func capture(
        videoURL: URL,
        postFolder: URL,
        itemIndex: Int,
        currentTime: Double,
        frame: Int
    ) async -> CapturedStyleframe? {
        await Task.detached(priority: .userInitiated) {
            let asset = AVURLAsset(url: videoURL)
            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            let time = CMTime(seconds: currentTime, preferredTimescale: 60_000)
            guard let result = try? await generator.image(at: time) else { return nil }
            let image = result.image
            let bitmap = NSBitmapImageRep(cgImage: image)
            guard let png = bitmap.representation(using: .png, properties: [:]) else { return nil }

            let folder = postFolder.appendingPathComponent("Styleframes", isDirectory: true)
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let timeMilliseconds = max(Int((currentTime * 1000).rounded()), 0)
                let timestamp = Int((Date().timeIntervalSince1970 * 1000).rounded())
                let fileName = String(
                    format: "item-%02d-time-%09d-frame-%08d-%lld.png",
                    itemIndex + 1,
                    timeMilliseconds,
                    max(frame, 1),
                    Int64(timestamp)
                )
                let destination = folder.appendingPathComponent(fileName)
                try png.write(to: destination, options: .atomic)
                return CapturedStyleframe(
                    url: destination,
                    itemIndex: itemIndex,
                    currentTime: currentTime,
                    frame: max(frame, 1)
                )
            } catch {
                return nil
            }
        }.value
    }

    nonisolated static func delete(_ styleframes: [CapturedStyleframe]) async -> Set<String> {
        await Task.detached(priority: .utility) {
            var deletedIDs = Set<String>()
            for styleframe in styleframes {
                do {
                    try FileManager.default.removeItem(at: styleframe.url)
                    deletedIDs.insert(styleframe.id)
                } catch {
                    continue
                }
            }
            return deletedIDs
        }.value
    }

    nonisolated private static func styleframe(from url: URL) -> CapturedStyleframe? {
        guard url.pathExtension.lowercased() == "png" else { return nil }
        let components = url.deletingPathExtension().lastPathComponent.split(separator: "-")
        guard components.count >= 7,
              components[0] == "item",
              components[2] == "time",
              components[4] == "frame",
              let item = Int(components[1]),
              let milliseconds = Int(components[3]),
              let frame = Int(components[5]) else { return nil }
        return CapturedStyleframe(
            url: url,
            itemIndex: max(item - 1, 0),
            currentTime: Double(milliseconds) / 1000,
            frame: max(frame, 1)
        )
    }
}

@MainActor
private final class PreviewVideoController: ObservableObject {
    let player = AVPlayer()

    @Published private(set) var currentFrame = 1
    @Published private(set) var totalFrames = 1
    @Published private(set) var showsFrameCounter = false
    @Published private(set) var displayFPS = 30

    private var activeURL: URL?
    private var framesPerSecond = 30.0
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var metadataTask: Task<Void, Never>?

    init() {
        player.actionAtItemEnd = .none
    }

    deinit {
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
        }
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
        }
    }

    func configure(url: URL) {
        guard activeURL != url else {
            player.play()
            return
        }
        clear()
        activeURL = url
        let asset = AVURLAsset(url: url)
        let item = AVPlayerItem(asset: asset)
        player.replaceCurrentItem(with: item)
        installObservers(for: item)
        player.play()

        metadataTask = Task { [weak self] in
            guard let self else { return }
            let duration = try? await asset.load(.duration)
            let tracks = try? await asset.loadTracks(withMediaType: .video)
            let nominalRate = try? await tracks?.first?.load(.nominalFrameRate)
            guard !Task.isCancelled, self.activeURL == url else { return }
            let durationSeconds = duration.map(CMTimeGetSeconds) ?? 0
            let detectedRate = Double(nominalRate ?? 0)
            self.framesPerSecond = detectedRate > 0 ? detectedRate : 30
            self.displayFPS = max(Int(self.framesPerSecond.rounded()), 1)
            self.totalFrames = max(Int((durationSeconds * self.framesPerSecond).rounded()), 1)
            self.updateFrame(at: self.player.currentTime())
        }
    }

    func clear() {
        metadataTask?.cancel()
        metadataTask = nil
        if let timeObserver {
            player.removeTimeObserver(timeObserver)
            self.timeObserver = nil
        }
        if let endObserver {
            NotificationCenter.default.removeObserver(endObserver)
            self.endObserver = nil
        }
        player.pause()
        player.replaceCurrentItem(with: nil)
        activeURL = nil
        framesPerSecond = 30
        currentFrame = 1
        totalFrames = 1
        showsFrameCounter = false
        displayFPS = 30
    }

    func pause() {
        player.pause()
    }

    func resumeIfNotInspecting() {
        guard activeURL != nil, !showsFrameCounter else { return }
        player.play()
    }

    func captureStyleframe(postFolder: URL, itemIndex: Int) async -> CapturedStyleframe? {
        guard let activeURL else { return nil }
        player.pause()
        let seconds = player.currentTime().seconds
        guard seconds.isFinite else { return nil }
        return await StyleframeStore.capture(
            videoURL: activeURL,
            postFolder: postFolder,
            itemIndex: itemIndex,
            currentTime: seconds,
            frame: currentFrame
        )
    }

    func step(by direction: Int) {
        guard activeURL != nil, direction != 0 else { return }
        player.pause()
        showsFrameCounter = true

        let fps = max(framesPerSecond, 1)
        let duration = player.currentItem?.duration.seconds ?? 0
        let resolvedTotal = duration.isFinite && duration > 0
            ? max(Int((duration * fps).rounded()), 1)
            : totalFrames
        totalFrames = max(resolvedTotal, 1)

        let currentSeconds = player.currentTime().seconds
        let currentIndex = min(
            max(currentSeconds.isFinite ? Int(floor(currentSeconds * fps + 0.0001)) : 0, 0),
            totalFrames - 1
        )
        let nextIndex: Int
        if direction > 0 {
            nextIndex = currentIndex >= totalFrames - 1 ? 0 : currentIndex + 1
        } else {
            nextIndex = currentIndex <= 0 ? totalFrames - 1 : currentIndex - 1
        }
        let target = CMTime(seconds: Double(nextIndex) / fps, preferredTimescale: 60_000)
        currentFrame = nextIndex + 1
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    private func installObservers(for item: AVPlayerItem) {
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(seconds: 1.0 / 30.0, preferredTimescale: 600),
            queue: .main
        ) { [weak self] time in
            MainActor.assumeIsolated {
                self?.updateFrame(at: time)
            }
        }
        endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: item,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.player.seek(to: .zero)
                self.player.play()
            }
        }
    }

    private func updateFrame(at time: CMTime) {
        let seconds = time.seconds
        guard seconds.isFinite else { return }
        currentFrame = min(max(Int(floor(seconds * framesPerSecond)) + 1, 1), totalFrames)
    }
}

private struct PreviewKeyboardMonitor: NSViewRepresentable {
    let handler: (NSEvent) -> Bool

    func makeCoordinator() -> Coordinator {
        Coordinator(handler: handler)
    }

    func makeNSView(context: Context) -> NSView {
        context.coordinator.install()
        return NSView(frame: .zero)
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.handler = handler
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.remove()
    }

    final class Coordinator {
        var handler: (NSEvent) -> Bool
        private var monitor: Any?

        init(handler: @escaping (NSEvent) -> Bool) {
            self.handler = handler
        }

        func install() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                self?.handler(event) == true ? nil : event
            }
        }

        func remove() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
                self.monitor = nil
            }
        }

        deinit {
            remove()
        }
    }
}
#endif
