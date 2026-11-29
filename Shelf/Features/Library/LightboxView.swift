import AVFoundation
import AVKit
import AppKit
import ImageIO
import SwiftUI
import ShelfUI

/// Fast thread-safe memory cache for full-resolution Lightbox images with background neighbor preloading.
/// Eliminates disk decode flashes when swiping rapidly between photos.
private enum LightboxImageCache {
    nonisolated(unsafe) private static let cache: NSCache<NSString, NSImage> = {
        let c = NSCache<NSString, NSImage>()
        let smallMachine = ProcessInfo.processInfo.physicalMemory <= 8 * 1024 * 1024 * 1024
        c.totalCostLimit = (smallMachine ? 96 : 192) * 1024 * 1024
        c.countLimit = 18
        return c
    }()

    nonisolated static func cached(id: UUID, revision: Int) -> NSImage? {
        cache.object(forKey: "\(id.uuidString)-\(revision)" as NSString)
    }

    nonisolated static func load(
        id: UUID,
        revision: Int,
        bookmark: Data?,
        originalPath: String
    ) async -> NSImage? {
        let key = "\(id.uuidString)-\(revision)" as NSString
        if let hit = cache.object(forKey: key) { return hit }

        let image: NSImage? = await Task.detached(priority: .userInitiated) {
            if let url = BookmarkStore.resolveURL(bookmark, fallbackPath: originalPath) {
                if let decoded = decodeDisplayImage(at: url) {
                    return decoded
                }
                if let fallback = NSImage(contentsOf: url) {
                    return fallback
                }
            }
            if let data = await ThumbnailCache.thumbnailData(id: id, bookmark: bookmark, originalPath: originalPath) {
                return NSImage(data: data)
            }
            return nil
        }.value

        if let image {
            let cost = max(1, Int(image.size.width * image.size.height) * 4)
            cache.setObject(image, forKey: key, cost: cost)
        }
        return image
    }

    /// Decodes with ImageIO applying EXIF orientation and capping at 3840px so 50MP RAW/PNG files stay snappy.
    private nonisolated static func decodeDisplayImage(at url: URL) -> NSImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        // Let animated GIFs fall back to NSImage(contentsOf:) so animation frames are preserved.
        if CGImageSourceGetCount(source) > 1 {
            return NSImage(contentsOf: url)
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 3840,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        return NSImage(cgImage: cg, size: CGSize(width: cg.width, height: cg.height))
    }
}

/// Eagle-inspired adaptive full-resolution viewer for images and videos.
/// Supports adaptive window fit, Mac trackpad pinch-to-zoom, two-finger horizontal swipe
/// (and mouse drag at 100% fit) with Apple-native momentum latching, ← / → browsing,
/// neighbor preloading, and native macOS full-screen mode.
struct LightboxView: View {
    let asset: Asset
    let assets: [Asset]
    let onNavigate: (UUID) -> Void
    let onClose: () -> Void

    @State private var appeared = false
    @State private var isFullScreen = false
    @State private var isImageZoomed = false
    @State private var swipeOffset: CGFloat = 0
    @State private var transitionDirection: CGFloat = 0
    @State private var swipeMonitor = LightboxTrackpadSwipeController()
    @State private var zoomPanRequest: (dx: CGFloat, dy: CGFloat, seq: Int) = (0, 0, 0)

    private var currentIndex: Int? {
        assets.firstIndex { $0.id == asset.id }
    }

    private var previousAsset: Asset? {
        guard let idx = currentIndex, idx > 0 else { return nil }
        return assets[idx - 1]
    }

    private var nextAsset: Asset? {
        guard let idx = currentIndex, idx + 1 < assets.count else { return nil }
        return assets[idx + 1]
    }

    var body: some View {
        ZStack {
            Color(nsColor: NSColor(calibratedWhite: 0.08, alpha: 0.98))
                .ignoresSafeArea()

            Group {
                if asset.kind == .video {
                    VideoLightbox(
                        asset: asset,
                        isFullScreen: isFullScreen,
                        swipeOffset: $swipeOffset,
                        canGoPrevious: previousAsset != nil,
                        canGoNext: nextAsset != nil,
                        onSwipeNavigate: { dir in navigateBySwipe(direction: dir) },
                        onToggleFullScreen: toggleFullScreen,
                        onBackdropTap: onClose
                    )
                    .id(asset.id)
                } else {
                    ImageLightbox(
                        asset: asset,
                        isFullScreen: isFullScreen,
                        isZoomed: $isImageZoomed,
                        swipeOffset: $swipeOffset,
                        zoomPanRequest: zoomPanRequest,
                        canGoPrevious: previousAsset != nil,
                        canGoNext: nextAsset != nil,
                        onSwipeNavigate: { dir in navigateBySwipe(direction: dir) },
                        onToggleFullScreen: toggleFullScreen,
                        onBackdropTap: onClose
                    )
                    .id(asset.id)
                }
            }
            .offset(x: swipeOffset)
            .opacity(appeared ? max(0.72, 1.0 - min(0.28, abs(swipeOffset) / 600.0)) : 0)
            .scaleEffect(appeared ? 1 : 0.97)

            // Top floating glass bar: title + Full Screen + Close
            VStack {
                HStack(spacing: Spacing.s) {
                    Text(asset.displayName)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .padding(.horizontal, Spacing.m)
                        .padding(.vertical, 6)
                        .glassEffect(.regular, in: .capsule)

                    if let idx = currentIndex, assets.count > 1 {
                        Text("\(idx + 1) / \(assets.count)")
                            .font(.shelfNumeric(11, weight: .medium))
                            .foregroundStyle(.white.opacity(0.8))
                            .padding(.horizontal, Spacing.s)
                            .padding(.vertical, 6)
                            .glassEffect(.regular, in: .capsule)
                    }

                    Spacer()

                    Button(action: toggleFullScreen) {
                        Image(systemName: isFullScreen
                              ? "arrow.down.right.and.arrow.up.left"
                              : "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 13, weight: .semibold))
                            .frame(width: 32, height: 32)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular, in: .circle)
                    .help(isFullScreen ? "Exit Full Screen" : "Enter Full Screen")

                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.system(size: 13, weight: .semibold))
                            .frame(width: 32, height: 32)
                    }
                    .buttonStyle(.plain)
                    .glassEffect(.regular, in: .circle)
                    .help("Close")
                }
                .padding(.horizontal, Spacing.l)
                .padding(.top, Spacing.l)

                Spacer()
            }

            // Prev / Next glass buttons
            HStack {
                if let prev = previousAsset {
                    navButton(symbol: "chevron.left") { navigateTo(prev.id, direction: -1) }
                }
                Spacer()
                if let next = nextAsset {
                    navButton(symbol: "chevron.right") { navigateTo(next.id, direction: 1) }
                }
            }
            .padding(.horizontal, Spacing.l)
        }
        .shelfAnimation(Motion.smooth, value: appeared)
        .onAppear {
            appeared = true
            syncFullScreenState()
            installSwipeMonitor()
        }
        .onDisappear {
            swipeMonitor.uninstall()
        }
        .onChange(of: asset.id) { _, _ in
            isImageZoomed = false
            syncSwipeMonitorCapabilities()
        }
        .onChange(of: isImageZoomed) { _, _ in
            syncSwipeMonitorCapabilities()
        }
        .task(id: asset.id) {
            preloadNeighbors()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEnterFullScreenNotification)) { _ in
            isFullScreen = true
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didExitFullScreenNotification)) { _ in
            isFullScreen = false
        }
        .onKeyPress(.leftArrow) {
            guard let prev = previousAsset else { return .ignored }
            navigateTo(prev.id, direction: -1)
            return .handled
        }
        .onKeyPress(.rightArrow) {
            guard let next = nextAsset else { return .ignored }
            navigateTo(next.id, direction: 1)
            return .handled
        }
        .accessibilityLabel("\(asset.displayName), expanded. Press Escape to close.")
    }

    private func installSwipeMonitor() {
        syncSwipeMonitorCapabilities()
        swipeMonitor.onDeltaOffset = { newOffset in
            swipeOffset = newOffset
        }
        swipeMonitor.onSnapBack = {
            withAnimation(.interactiveSpring(response: 0.28, dampingFraction: 0.84)) {
                swipeOffset = 0
            }
        }
        swipeMonitor.onCommitDirection = { dir in
            navigateBySwipe(direction: dir)
        }
        swipeMonitor.onZoomedPan = { dx, dy in
            zoomPanRequest = (dx, dy, zoomPanRequest.seq &+ 1)
        }
        swipeMonitor.install()
    }

    private func syncSwipeMonitorCapabilities() {
        swipeMonitor.isZoomed = asset.kind != .video && isImageZoomed
        swipeMonitor.canGoPrevious = previousAsset != nil
        swipeMonitor.canGoNext = nextAsset != nil
    }

    /// `direction`: `+1` = next asset (swiped left), `-1` = previous asset (swiped right).
    private func navigateBySwipe(direction: Int) {
        if direction > 0, let next = nextAsset {
            navigateTo(next.id, direction: 1)
        } else if direction < 0, let prev = previousAsset {
            navigateTo(prev.id, direction: -1)
        } else {
            withAnimation(.interactiveSpring(response: 0.28, dampingFraction: 0.84)) {
                swipeOffset = 0
            }
        }
    }

    private func navigateTo(_ targetID: UUID, direction: CGFloat) {
        transitionDirection = direction
        onNavigate(targetID)
        // Enter smoothly from the incoming side and settle with an Apple-native spring.
        swipeOffset = direction * 68
        withAnimation(.interactiveSpring(response: 0.26, dampingFraction: 0.86)) {
            swipeOffset = 0
        }
    }

    private func preloadNeighbors() {
        let neighbors = [previousAsset, nextAsset].compactMap { $0 }.filter { $0.kind != .video && !$0.isLink }
        for item in neighbors {
            let id = item.id
            let rev = item.thumbnailRevision
            let bookmark = item.bookmark
            let path = item.originalPath
            Task(priority: .utility) {
                _ = await LightboxImageCache.load(id: id, revision: rev, bookmark: bookmark, originalPath: path)
            }
        }
    }

    private func navButton(symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .semibold))
                .frame(width: 38, height: 38)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular, in: .circle)
    }

    private func syncFullScreenState() {
        if let win = NSApp.keyWindow {
            isFullScreen = win.styleMask.contains(.fullScreen)
        }
    }

    private func toggleFullScreen() {
        guard let win = NSApp.keyWindow ?? NSApp.windows.first(where: { !($0 is NSPanel) && $0.canBecomeMain }) else {
            return
        }
        win.toggleFullScreen(nil)
    }
}

// MARK: - Native macOS Trackpad & Magic Mouse Horizontal Swipe Recognizer

@MainActor
private final class LightboxTrackpadSwipeController {
    var isZoomed = false
    var canGoPrevious = false
    var canGoNext = false

    var onDeltaOffset: ((CGFloat) -> Void)?
    var onSnapBack: (() -> Void)?
    var onCommitDirection: ((Int) -> Void)?
    var onZoomedPan: ((CGFloat, CGFloat) -> Void)?

    private var monitor: Any?
    private var accumulatedX: CGFloat = 0
    private var accumulatedY: CGFloat = 0
    private var lastDeltaX: CGFloat = 0
    private var axisLocked: AxisLock = .none
    private var gestureCommitted = false
    private var lastDiscreteNavigationAt: Date = .distantPast

    private enum AxisLock {
        case none
        case horizontal
        case vertical
    }

    func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self else { return event }
            return self.handleScroll(event)
        }
    }

    func uninstall() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
        resetGesture()
    }

    private func resetGesture() {
        accumulatedX = 0
        accumulatedY = 0
        lastDeltaX = 0
        axisLocked = .none
        gestureCommitted = false
    }

    private func handleScroll(_ event: NSEvent) -> NSEvent? {
        // Ignore events targeted at sheets, popovers, or non-main windows.
        if let win = event.window, (win is NSPanel || win.attachedSheet != nil) {
            return event
        }

        // When zoomed into an image, two-finger trackpad scroll pans smoothly instead of flipping pages.
        if isZoomed {
            if event.hasPreciseScrollingDeltas {
                onZoomedPan?(event.scrollingDeltaX, event.scrollingDeltaY)
                return nil
            }
            return event
        }

        // Case 1: Precise Trackpad / Magic Mouse gesture with phases.
        if event.hasPreciseScrollingDeltas {
            // Once a gesture committed a page turn, swallow all trailing inertia/momentum
            // events so one flick NEVER skips multiple photos.
            if !event.momentumPhase.isEmpty {
                return nil
            }

            switch event.phase {
            case .mayBegin, .began:
                resetGesture()
                return nil

            case .changed:
                if gestureCommitted { return nil }
                let dx = event.scrollingDeltaX
                let dy = event.scrollingDeltaY
                accumulatedX += dx
                accumulatedY += dy
                lastDeltaX = dx

                if axisLocked == .none, (abs(accumulatedX) + abs(accumulatedY)) >= 4 {
                    axisLocked = abs(accumulatedX) >= abs(accumulatedY) * 0.9 ? .horizontal : .vertical
                }
                guard axisLocked == .horizontal else { return nil }

                // Natural macOS feel: moving fingers left produces negative scrollingDeltaX -> next image.
                let visualOffset = applyEdgeResistance(accumulatedX)
                onDeltaOffset?(visualOffset)

                // Fast flick early-commit feels ultra responsive like Apple Photos.
                if accumulatedX <= -150 && canGoNext {
                    gestureCommitted = true
                    onCommitDirection?(1)
                } else if accumulatedX >= 150 && canGoPrevious {
                    gestureCommitted = true
                    onCommitDirection?(-1)
                }
                return nil

            case .ended, .cancelled:
                defer {
                    if !gestureCommitted {
                        onSnapBack?()
                    }
                    accumulatedX = 0
                    accumulatedY = 0
                    lastDeltaX = 0
                    axisLocked = .none
                }
                if gestureCommitted || axisLocked != .horizontal {
                    return nil
                }
                // Commit if dragged past 52pt OR flicked quickly past 22pt.
                if (accumulatedX <= -52 || (accumulatedX <= -22 && lastDeltaX <= -5)) && canGoNext {
                    gestureCommitted = true
                    onCommitDirection?(1)
                } else if (accumulatedX >= 52 || (accumulatedX >= 22 && lastDeltaX >= 5)) && canGoPrevious {
                    gestureCommitted = true
                    onCommitDirection?(-1)
                }
                return nil

            default:
                return nil
            }
        }

        // Case 2: Discrete mouse horizontal tilt/scroll wheel (with debounce cooldown).
        let dx = event.scrollingDeltaX
        let dy = event.scrollingDeltaY
        guard abs(dx) > abs(dy), abs(dx) >= 1.5 else { return nil }
        let now = Date()
        guard now.timeIntervalSince(lastDiscreteNavigationAt) > 0.28 else { return nil }
        if dx < 0, canGoNext {
            lastDiscreteNavigationAt = now
            onCommitDirection?(1)
        } else if dx > 0, canGoPrevious {
            lastDiscreteNavigationAt = now
            onCommitDirection?(-1)
        }
        return nil
    }

    private func applyEdgeResistance(_ raw: CGFloat) -> CGFloat {
        if (raw < 0 && !canGoNext) || (raw > 0 && !canGoPrevious) {
            return raw * 0.24
        }
        return max(-260, min(260, raw))
    }
}

// MARK: - Adaptive Full-Resolution Image with Trackpad Pinch-to-Zoom, Pan & Drag-Swipe

private struct ImageLightbox: View {
    let asset: Asset
    let isFullScreen: Bool
    @Binding var isZoomed: Bool
    @Binding var swipeOffset: CGFloat
    let zoomPanRequest: (dx: CGFloat, dy: CGFloat, seq: Int)
    let canGoPrevious: Bool
    let canGoNext: Bool
    let onSwipeNavigate: (Int) -> Void
    let onToggleFullScreen: () -> Void
    let onBackdropTap: () -> Void

    @State private var nsImage: NSImage?
    @State private var scale: CGFloat = 1.0
    @State private var pinchBaseScale: CGFloat = 1.0
    @State private var offset: CGSize = .zero
    @State private var dragBaseOffset: CGSize = .zero
    @State private var lastViewportSize: CGSize = .zero
    @State private var lastFitSize: CGSize = .zero

    private let minScale: CGFloat = 0.5
    private let maxScale: CGFloat = 8.0

    var body: some View {
        let effectiveImage = nsImage ?? LightboxImageCache.cached(id: asset.id, revision: asset.thumbnailRevision)

        GeometryReader { geo in
            let horizontalInset: CGFloat = isFullScreen ? 24 : 72
            let verticalInset: CGFloat = isFullScreen ? 56 : 112
            let viewport = CGSize(
                width: max(120, geo.size.width - horizontalInset),
                height: max(120, geo.size.height - verticalInset)
            )
            let fitSize = adaptiveFitSize(for: effectiveImage?.size, in: viewport)

            ZStack {
                // Full-canvas backdrop tap target (only dismisses when not zoomed in)
                Color.clear
                    .contentShape(.rect)
                    .onTapGesture {
                        if scale <= 1.02 {
                            onBackdropTap()
                        }
                    }

                if let effectiveImage {
                    Image(nsImage: effectiveImage)
                        .resizable()
                        .interpolation(.high)
                        .aspectRatio(contentMode: .fit)
                        .frame(width: fitSize.width, height: fitSize.height)
                        .clipShape(RoundedRectangle(cornerRadius: scale > 1.02 ? 0 : 4, style: .continuous))
                        .shadow(color: .black.opacity(scale > 1.02 ? 0 : 0.45), radius: 24, y: 10)
                        .scaleEffect(scale)
                        .offset(offset)
                        .onTapGesture(count: 2) {
                            withAnimation(.snappy(duration: 0.22)) {
                                if scale > 1.05 {
                                    resetZoom()
                                } else {
                                    scale = 2.0
                                    pinchBaseScale = 2.0
                                    offset = .zero
                                    dragBaseOffset = .zero
                                    isZoomed = true
                                }
                            }
                        }
                } else {
                    ProgressView()
                        .controlSize(.large)
                        .tint(.white)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .contentShape(.rect)
            .clipped()
            .onChange(of: geo.size, initial: true) { _, newSize in
                lastViewportSize = newSize
                lastFitSize = fitSize
            }
            .gesture(magnifyGesture(canvasSize: geo.size, fitSize: fitSize))
            .simultaneousGesture(panOrSwipeGesture(canvasSize: geo.size, fitSize: fitSize))
            .overlay(alignment: .bottom) {
                zoomControls
                    .padding(.bottom, Spacing.l)
            }
        }
        .onChange(of: zoomPanRequest.seq) { _, _ in
            guard scale > 1.02 else { return }
            let proposed = CGSize(
                width: offset.width + zoomPanRequest.dx,
                height: offset.height + zoomPanRequest.dy
            )
            offset = clampedOffset(proposed, scale: scale, canvasSize: lastViewportSize, fitSize: lastFitSize)
            dragBaseOffset = offset
        }
        .onKeyPress(characters: CharacterSet(charactersIn: "+=")) { _ in
            zoomBy(1.25)
            return .handled
        }
        .onKeyPress(characters: CharacterSet(charactersIn: "-_")) { _ in
            zoomBy(1 / 1.25)
            return .handled
        }
        .onKeyPress(characters: CharacterSet(charactersIn: "0")) { _ in
            withAnimation(.snappy(duration: 0.18)) { resetZoom() }
            return .handled
        }
        .task(id: asset.id) {
            resetZoom()
            if let hit = LightboxImageCache.cached(id: asset.id, revision: asset.thumbnailRevision) {
                nsImage = hit
                return
            }
            nsImage = await LightboxImageCache.load(
                id: asset.id,
                revision: asset.thumbnailRevision,
                bookmark: asset.bookmark,
                originalPath: asset.originalPath
            )
        }
    }

    private func adaptiveFitSize(for imageSize: CGSize?, in viewport: CGSize) -> CGSize {
        guard let imageSize, imageSize.width > 0, imageSize.height > 0 else {
            return viewport
        }
        let ratio = min(viewport.width / imageSize.width, viewport.height / imageSize.height)
        return CGSize(
            width: max(60, imageSize.width * ratio),
            height: max(60, imageSize.height * ratio)
        )
    }

    private func clampedOffset(_ proposed: CGSize, scale: CGFloat, canvasSize: CGSize, fitSize: CGSize) -> CGSize {
        let scaledW = fitSize.width * scale
        let scaledH = fitSize.height * scale
        let maxX = max(0, (scaledW - canvasSize.width) / 2 + 48)
        let maxY = max(0, (scaledH - canvasSize.height) / 2 + 48)
        return CGSize(
            width: clamp(proposed.width, min: -maxX, max: maxX),
            height: clamp(proposed.height, min: -maxY, max: maxY)
        )
    }

    private func magnifyGesture(canvasSize: CGSize, fitSize: CGSize) -> some Gesture {
        MagnifyGesture()
            .onChanged { value in
                let next = clamp(pinchBaseScale * value.magnification, min: minScale, max: maxScale)
                scale = next
                isZoomed = next > 1.02
                if next <= 1.01 {
                    offset = .zero
                    dragBaseOffset = .zero
                } else {
                    offset = clampedOffset(offset, scale: next, canvasSize: canvasSize, fitSize: fitSize)
                }
            }
            .onEnded { _ in
                if scale < 1.0 {
                    withAnimation(.snappy(duration: 0.18)) {
                        resetZoom()
                    }
                } else {
                    pinchBaseScale = scale
                    isZoomed = scale > 1.02
                    offset = clampedOffset(offset, scale: scale, canvasSize: canvasSize, fitSize: fitSize)
                    dragBaseOffset = offset
                }
            }
    }

    /// Pans when zoomed in; horizontally swipes between photos when at fit-to-window scale.
    private func panOrSwipeGesture(canvasSize: CGSize, fitSize: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 10)
            .onChanged { value in
                if scale > 1.02 {
                    let proposed = CGSize(
                        width: dragBaseOffset.width + value.translation.width,
                        height: dragBaseOffset.height + value.translation.height
                    )
                    offset = clampedOffset(proposed, scale: scale, canvasSize: canvasSize, fitSize: fitSize)
                } else if abs(value.translation.width) > abs(value.translation.height) * 0.9 {
                    let raw = value.translation.width
                    if (raw < 0 && !canGoNext) || (raw > 0 && !canGoPrevious) {
                        swipeOffset = raw * 0.24
                    } else {
                        swipeOffset = max(-260, min(260, raw))
                    }
                }
            }
            .onEnded { value in
                if scale > 1.02 {
                    dragBaseOffset = offset
                    return
                }
                let dx = value.translation.width
                let predicted = value.predictedEndTranslation.width
                if (dx <= -65 || predicted <= -140) && canGoNext {
                    onSwipeNavigate(1)
                } else if (dx >= 65 || predicted >= 140) && canGoPrevious {
                    onSwipeNavigate(-1)
                } else {
                    withAnimation(.interactiveSpring(response: 0.28, dampingFraction: 0.84)) {
                        swipeOffset = 0
                    }
                }
            }
    }

    private func zoomBy(_ factor: CGFloat) {
        withAnimation(.snappy(duration: 0.16)) {
            scale = clamp(scale * factor, min: minScale, max: maxScale)
            pinchBaseScale = scale
            isZoomed = scale > 1.02
            if scale <= 1.02 {
                offset = .zero
                dragBaseOffset = .zero
            }
        }
    }

    private var zoomControls: some View {
        GlassEffectContainer(spacing: Spacing.s) {
            HStack(spacing: Spacing.m) {
                Button {
                    zoomBy(1 / 1.25)
                } label: {
                    Image(systemName: "minus.magnifyingglass")
                }
                .buttonStyle(.plain)
                .help("Zoom Out")

                Button {
                    withAnimation(.snappy(duration: 0.18)) { resetZoom() }
                } label: {
                    Text("\(Int((scale * 100).rounded()))%")
                        .font(.shelfNumeric(12, weight: .medium))
                        .frame(width: 44)
                }
                .buttonStyle(.plain)
                .help("Fit to Window")

                Button {
                    zoomBy(1.25)
                } label: {
                    Image(systemName: "plus.magnifyingglass")
                }
                .buttonStyle(.plain)
                .help("Zoom In")

                Divider().frame(height: 16)

                Button {
                    withAnimation(.snappy(duration: 0.18)) { resetZoom() }
                } label: {
                    Image(systemName: "arrow.up.left.and.down.right.magnifyingglass")
                }
                .buttonStyle(.plain)
                .help("Fit to Window")

                Button(action: onToggleFullScreen) {
                    Image(systemName: isFullScreen
                          ? "arrow.down.right.and.arrow.up.left"
                          : "arrow.up.left.and.arrow.down.right")
                }
                .buttonStyle(.plain)
                .help(isFullScreen ? "Exit Full Screen" : "Enter Full Screen")
            }
            .padding(.horizontal, Spacing.l)
            .frame(height: 38)
            .glassEffect(.regular, in: .capsule)
        }
    }

    private func resetZoom() {
        scale = 1.0
        pinchBaseScale = 1.0
        offset = .zero
        dragBaseOffset = .zero
        isZoomed = false
    }

    private func clamp(_ value: CGFloat, min low: CGFloat, max high: CGFloat) -> CGFloat {
        Swift.min(high, Swift.max(low, value))
    }
}

// MARK: - Adaptive Video Lightbox with Full-Screen & Horizontal Swipe Support

private struct VideoLightbox: View {
    let asset: Asset
    let isFullScreen: Bool
    @Binding var swipeOffset: CGFloat
    let canGoPrevious: Bool
    let canGoNext: Bool
    let onSwipeNavigate: (Int) -> Void
    let onToggleFullScreen: () -> Void
    let onBackdropTap: () -> Void

    @State private var player: AVPlayer?
    @State private var isPlaying = false
    @State private var duration: Double = 0
    @State private var time: Double = 0
    @State private var isMuted = false
    @State private var isScrubbing = false
    @State private var timeObserver: Any?

    var body: some View {
        GeometryReader { geo in
            let maxW = max(240, geo.size.width - (isFullScreen ? 0 : 72))
            let maxH = max(180, geo.size.height - (isFullScreen ? 0 : 120))
            let fit = fitVideoSize(maxWidth: maxW, maxHeight: maxH)

            ZStack {
                Color.clear
                    .contentShape(.rect)
                    .onTapGesture { onBackdropTap() }

                if let player {
                    PlayerSurface(player: player)
                        .frame(width: fit.width, height: fit.height)
                        .clipShape(RoundedRectangle(cornerRadius: isFullScreen ? 0 : 8, style: .continuous))
                        .shadow(color: .black.opacity(isFullScreen ? 0 : 0.45), radius: 24, y: 10)
                        .contentShape(.rect)
                        .onTapGesture { togglePlayback() }
                } else {
                    ProgressView()
                        .controlSize(.large)
                        .tint(.white)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .gesture(
                DragGesture(minimumDistance: 16)
                    .onChanged { value in
                        guard !isScrubbing, abs(value.translation.width) > abs(value.translation.height) * 1.1 else { return }
                        let raw = value.translation.width
                        if (raw < 0 && !canGoNext) || (raw > 0 && !canGoPrevious) {
                            swipeOffset = raw * 0.24
                        } else {
                            swipeOffset = max(-260, min(260, raw))
                        }
                    }
                    .onEnded { value in
                        guard !isScrubbing else { return }
                        let dx = value.translation.width
                        let predicted = value.predictedEndTranslation.width
                        if (dx <= -65 || predicted <= -140) && canGoNext {
                            onSwipeNavigate(1)
                        } else if (dx >= 65 || predicted >= 140) && canGoPrevious {
                            onSwipeNavigate(-1)
                        } else {
                            withAnimation(.interactiveSpring(response: 0.28, dampingFraction: 0.84)) {
                                swipeOffset = 0
                            }
                        }
                    }
            )
            .overlay(alignment: .bottom) {
                controls
                    .padding(.bottom, Spacing.l)
            }
        }
        .onKeyPress(.space) {
            togglePlayback()
            return .handled
        }
        .onAppear { load() }
        .onDisappear { teardown() }
    }

    private var videoAspect: CGFloat {
        guard asset.pixelWidth > 0, asset.pixelHeight > 0 else { return 16 / 9 }
        return CGFloat(asset.pixelWidth) / CGFloat(asset.pixelHeight)
    }

    private func fitVideoSize(maxWidth: CGFloat, maxHeight: CGFloat) -> CGSize {
        let aspect = videoAspect
        if maxWidth / maxHeight > aspect {
            return CGSize(width: maxHeight * aspect, height: maxHeight)
        } else {
            return CGSize(width: maxWidth, height: maxWidth / aspect)
        }
    }

    private var controls: some View {
        GlassEffectContainer(spacing: Spacing.s) {
            HStack(spacing: Spacing.m) {
                Button(action: togglePlayback) {
                    Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .frame(width: 22)
                }
                .buttonStyle(.plain)

                Text(timestamp(time))
                    .font(.shelfNumeric(11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 40, alignment: .trailing)

                Slider(
                    value: Binding(
                        get: { time },
                        set: { seek(to: $0) }
                    ),
                    in: 0...max(duration, 0.01)
                ) { editing in
                    isScrubbing = editing
                }
                .controlSize(.small)
                .frame(width: 260)

                Text(timestamp(duration))
                    .font(.shelfNumeric(11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .frame(width: 40, alignment: .leading)

                Button {
                    isMuted.toggle()
                    player?.isMuted = isMuted
                } label: {
                    Image(systemName: isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .font(.system(size: 12, weight: .medium))
                        .frame(width: 20)
                }
                .buttonStyle(.plain)

                Divider().frame(height: 16)

                Button(action: onToggleFullScreen) {
                    Image(systemName: isFullScreen
                          ? "arrow.down.right.and.arrow.up.left"
                          : "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 12, weight: .medium))
                        .frame(width: 20)
                }
                .buttonStyle(.plain)
                .help(isFullScreen ? "Exit Full Screen" : "Enter Full Screen")
            }
            .padding(.horizontal, Spacing.l)
            .frame(height: 44)
            .glassEffect(.regular, in: .capsule)
        }
    }

    private func load() {
        let bookmark = asset.bookmark
        let path = asset.originalPath
        Task {
            let resolvedURL = await Task.detached(priority: .userInitiated) {
                BookmarkStore.resolveURL(bookmark, fallbackPath: path)
            }.value
            guard !Task.isCancelled, let url = resolvedURL else { return }

            let avPlayer = AVPlayer(url: url)
            avPlayer.isMuted = isMuted
            self.player = avPlayer

            timeObserver = avPlayer.addPeriodicTimeObserver(
                forInterval: CMTime(seconds: 0.1, preferredTimescale: 600),
                queue: .main
            ) { current in
                Task { @MainActor in
                    if !isScrubbing { time = current.seconds }
                }
            }

            if let loaded = try? await avPlayer.currentItem?.asset.load(.duration) {
                duration = loaded.seconds.isFinite ? loaded.seconds : 0
            }
            avPlayer.play()
            isPlaying = true
        }
    }

    private func teardown() {
        if let timeObserver { player?.removeTimeObserver(timeObserver) }
        timeObserver = nil
        player?.pause()
        player = nil
    }

    private func togglePlayback() {
        guard let player else { return }
        if isPlaying {
            player.pause()
        } else {
            if duration > 0, time >= duration - 0.05 {
                player.seek(to: .zero)
            }
            player.play()
        }
        isPlaying.toggle()
    }

    private func seek(to seconds: Double) {
        time = seconds
        player?.seek(
            to: CMTime(seconds: seconds, preferredTimescale: 600),
            toleranceBefore: .zero,
            toleranceAfter: .zero
        )
    }

    private func timestamp(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00" }
        let total = Int(seconds.rounded())
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

private struct PlayerSurface: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.player = player
        view.controlsStyle = .none
        view.videoGravity = .resizeAspect
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        view.player = player
    }
}
