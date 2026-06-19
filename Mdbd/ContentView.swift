//
//  ContentView.swift
//  Mdbd
//
//  Created by Yonsan Kim on 2026/06/19.
//

import SwiftUI
#if os(macOS)
import AppKit
#endif

struct ContentView: View {
    private let minimumColumnCount = 3
    private let maximumColumnCount = 7
    private let cardTemplateCount = 15
    private let gridSpacing: CGFloat = 2
    private let gridPadding: CGFloat = 2
    private let headerMaxWidth: CGFloat = 1066
    private let headerExternalHorizontalPadding: CGFloat = 6
    private let headerExternalTopPadding: CGFloat = 30
    private let meshColumnCount = 5
    private let meshRowCount = 5

    @State private var scrollOffset: CGFloat = 0
    @State private var dragStartOffset: CGFloat = 0
    @State private var mouseLocation: CGPoint?
    @State private var columnCount = 5
    @State private var title = "Instagram References"
    @State private var isPointerOverHeader = false
    @State private var columnTransitionOpacity: CGFloat = 0
    @State private var columnTransitionGradientOffset: CGFloat = 0
    @State private var columnChangeTask: Task<Void, Never>?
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
            let cardWidth = cardWidth(for: geometry.size.width)
            let cardHeight = cardWidth * 5.0 / 4.0
            let columnOffset = cardHeight * 0.5
            let rowCount = ceil(CGFloat(cardTemplateCount) / CGFloat(columnCount))
            let visibleCardCount = columnCount * Int(rowCount)
            let cycleHeight = cardHeight * rowCount
            let cycleOffsets = visibleCycleOffsets(
                containerHeight: geometry.size.height,
                cycleHeight: cycleHeight
            )

            ZStack(alignment: .topLeading) {
                ZStack(alignment: .topLeading) {
                    ForEach(0..<visibleCardCount, id: \.self) { card in
                        let column = card % columnCount
                        let row = card / columnCount
                        let templateIndex = card % cardTemplateCount
                        let x = gridPadding + (CGFloat(column) * (cardWidth + gridSpacing))
                        let baseY = CGFloat(row) * (cardHeight + gridSpacing)
                        let staggerY = isEvenColumn(column: column) ? columnOffset : 0

                        ForEach(cycleOffsets, id: \.self) { cycleOffset in
                            let y = baseY + staggerY - scrollOffset + cycleOffset

                            if isVisible(
                                y: y,
                                cardHeight: cardHeight,
                                containerHeight: geometry.size.height
                            ) {
                                let cardCenter = CGPoint(
                                    x: x + (cardWidth / 2),
                                    y: y + (cardHeight / 2)
                                )
                                let proximity = hoverProximity(
                                    cardCenter: cardCenter,
                                    cardWidth: cardWidth,
                                    cardHeight: cardHeight
                                )

                                PhotoCard(
                                    templateIndex: templateIndex,
                                    displayNumber: templateIndex + 1
                                )
                                .frame(width: cardWidth, height: cardHeight)
                                .scaleEffect(1 + (proximity * 0.12))
                                .shadow(
                                    color: .black.opacity(proximity * 0.45),
                                    radius: proximity * 50,
                                    x: proximity * 50,
                                    y: proximity * 50
                                )
                                .zIndex(proximity)
                                .position(
                                    x: cardCenter.x,
                                    y: cardCenter.y
                                )
                            }
                        }
                    }

                    bottomFade(height: geometry.size.height / 6)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                        .zIndex(2)
                }

                HeaderDock(
                    title: $title,
                    canZoomOut: columnCount < maximumColumnCount,
                    canZoomIn: columnCount > minimumColumnCount,
                    zoomOut: zoomOut,
                    zoomIn: zoomIn,
                    linkInstagram: linkInstagram,
                    addCollection: addCollection,
                    deleteCollection: deleteCollection,
                    onHoverChanged: { isPointerOverHeader = $0 }
                )
                    .frame(maxWidth: headerMaxWidth)
                    .padding(.horizontal, headerExternalHorizontalPadding)
                    .padding(.top, headerExternalTopPadding)
                    .frame(maxWidth: .infinity, alignment: .top)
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
            .contentShape(Rectangle())
            .clipped()
            .gesture(
                DragGesture()
                    .onChanged { value in
                        guard !isPointerOverHeader else {
                            return
                        }
                        #if DEBUG
                        guard !isDraggingMeshPoint else {
                            return
                        }
                        guard !isPointerOverMeshControls else {
                            return
                        }
                        #endif

                        scrollOffset = dragStartOffset - value.translation.height
                    }
                    .onEnded { _ in
                        guard !isPointerOverHeader else {
                            return
                        }
                        #if DEBUG
                        guard !isDraggingMeshPoint else {
                            return
                        }
                        guard !isPointerOverMeshControls else {
                            return
                        }
                        #endif

                        dragStartOffset = scrollOffset
                    }
            )
            .scrollWheel { deltaY in
                guard !isPointerOverHeader else {
                    return
                }
                #if DEBUG
                guard !isPointerOverMeshControls else {
                    return
                }
                #endif

                scrollOffset -= deltaY
                dragStartOffset = scrollOffset
            }
            .onContinuousHover(coordinateSpace: .local) { phase in
                switch phase {
                case .active(let location):
                    mouseLocation = location
                case .ended:
                    mouseLocation = nil
                }
            }
        }
        .background(Color(red: 0, green: 0, blue: 0))
    }

    @ViewBuilder
    private func windowDragArea() -> some View {
        #if os(macOS)
        Color.clear
            .frame(height: 28)
            .frame(maxWidth: .infinity, alignment: .top)
            .contentShape(Rectangle())
            .gesture(WindowDragGesture())
            .allowsWindowActivationEvents()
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
        @Binding var title: String

        let canZoomOut: Bool
        let canZoomIn: Bool
        let zoomOut: () -> Void
        let zoomIn: () -> Void
        let linkInstagram: () -> Void
        let addCollection: () -> Void
        let deleteCollection: () -> Void
        let onHoverChanged: (Bool) -> Void

        private let roundedRectangleRadius: CGFloat = 40

        var body: some View {
            HStack(spacing: 16) {
                TextField("", text: $title)
                    .font(.system(size: 29, weight: .regular))
                    .textFieldStyle(.plain)
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .allowsWindowActivationEventsIfAvailable()

                Spacer(minLength: 24)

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
                        action: {}
                    )

                    HeaderMenuButton(
                        linkInstagram: linkInstagram,
                        addCollection: addCollection,
                        deleteCollection: deleteCollection
                    )

                    
                }
                .frame(width: 172, height: 38)
                .background {
                    Capsule()
                        .fill(Color.black.opacity(0.08))
                }
            }
            .frame(height: 93)
            .padding(.horizontal, 50)
            .background {
                RoundedRectangle(cornerRadius: roundedRectangleRadius, style: .continuous)
                    .fill(Color.white.opacity(0.4))
            }
            .contentShape(RoundedRectangle(cornerRadius: roundedRectangleRadius, style: .continuous))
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
                    .foregroundStyle(.black.opacity(isEnabled ? 1 : 0.35))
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
                    .foregroundStyle(.black)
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
    }

    private func addCollection() {
    }

    private func deleteCollection() {
    }

    private func isEvenColumn(column: Int) -> Bool {
        let oneBasedColumn = column + 1
        return oneBasedColumn.isMultiple(of: 2)
    }

    private func cardWidth(for containerWidth: CGFloat) -> CGFloat {
        let totalSpacing = gridSpacing * CGFloat(columnCount - 1)
        let availableWidth = containerWidth - (gridPadding * 2) - totalSpacing

        return availableWidth / CGFloat(columnCount)
    }

    private func visibleCycleOffsets(
        containerHeight: CGFloat,
        cycleHeight: CGFloat
    ) -> [CGFloat] {
        guard cycleHeight > 0 else {
            return [0]
        }

        let firstCycle = floor((scrollOffset - cycleHeight) / cycleHeight)
        let lastCycle = ceil((scrollOffset + containerHeight + cycleHeight) / cycleHeight)

        return stride(
            from: Int(firstCycle),
            through: Int(lastCycle),
            by: 1
        ).map { CGFloat($0) * cycleHeight }
    }

    private func isVisible(
        y: CGFloat,
        cardHeight: CGFloat,
        containerHeight: CGFloat
    ) -> Bool {
        y < containerHeight && y + cardHeight > 0
    }

    private func hoverProximity(
        cardCenter: CGPoint,
        cardWidth: CGFloat,
        cardHeight: CGFloat
    ) -> Double {
        guard let mouseLocation, !isPointerOverHeader else {
            return 0
        }

        let distanceX = cardCenter.x - mouseLocation.x
        let distanceY = cardCenter.y - mouseLocation.y
        let distance = sqrt((distanceX * distanceX) + (distanceY * distanceY))
        let maxDistance = max(cardWidth, cardHeight) * 1.15
        let progress = 1 - min(distance / maxDistance, 1)

        return Double(progress * progress)
    }
}

private struct PhotoCard: View {
    let templateIndex: Int
    let displayNumber: Int

    private var colors: [Color] {
        let palettes: [[Color]] = [
            [.teal, .blue],
            [.orange, .pink],
            [.green, .mint],
            [.indigo, .cyan],
            [.red, .purple]
        ]

        return palettes[templateIndex % palettes.count]
    }

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: "photo")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(.white.opacity(0.85))

            Text("\(displayNumber)")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.white)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            LinearGradient(
                colors: colors,
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        )
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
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
    func scrollWheel(onScroll: @escaping (CGFloat) -> Void) -> some View {
        background(ScrollWheelView(onScroll: onScroll))
    }

    func allowsWindowActivationEventsIfAvailable() -> some View {
        allowsWindowActivationEvents()
    }
}

private struct ScrollWheelView: NSViewRepresentable {
    let onScroll: (CGFloat) -> Void

    func makeNSView(context: Context) -> ScrollWheelNSView {
        let view = ScrollWheelNSView()
        view.onScroll = onScroll

        return view
    }

    func updateNSView(_ nsView: ScrollWheelNSView, context: Context) {
        nsView.onScroll = onScroll
    }
}

private final class ScrollWheelNSView: NSView {
    var onScroll: ((CGFloat) -> Void)?
    private var scrollWheelMonitor: Any?

    override var acceptsFirstResponder: Bool {
        true
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.makeFirstResponder(self)

        if window == nil {
            removeScrollWheelMonitor()
        } else if scrollWheelMonitor == nil {
            scrollWheelMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self, self.contains(event: event) else {
                    return event
                }

                self.onScroll?(event.scrollingDeltaY)
                return nil
            }
        }
    }

    override func scrollWheel(with event: NSEvent) {
        onScroll?(event.scrollingDeltaY)
    }

    deinit {
        removeScrollWheelMonitor()
    }

    private func contains(event: NSEvent) -> Bool {
        guard let window, event.window === window else {
            return false
        }

        let location = convert(event.locationInWindow, from: nil)
        return bounds.contains(location)
    }

    private func removeScrollWheelMonitor() {
        guard let scrollWheelMonitor else {
            return
        }

        NSEvent.removeMonitor(scrollWheelMonitor)
        self.scrollWheelMonitor = nil
    }
}
#else
private extension View {
    func scrollWheel(onScroll: @escaping (CGFloat) -> Void) -> some View {
        self
    }

    func allowsWindowActivationEventsIfAvailable() -> some View {
        self
    }
}
#endif
