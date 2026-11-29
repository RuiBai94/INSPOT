import AppKit
import Foundation
import WebKit

/// Captures and caches real rendered 16:10 webpage screenshots for Inspiration Sites
/// using an offscreen `WKWebView`, serialized gently so the UI stays 60fps and lightweight.
@MainActor
final class SiteSnapshotService {
    static let shared = SiteSnapshotService()

    private var inFlight: Set<UUID> = []
    private var memoryCache: [String: NSImage] = [:]

    private init() {}

    static var snapshotsDirectory: URL {
        LibraryLocation.rootURL.appending(path: "SiteSnapshots", directoryHint: .isDirectory)
    }

    static func snapshotURL(for id: UUID) -> URL {
        snapshotsDirectory.appending(path: "\(id.uuidString).jpg")
    }

    /// Instant RAM-only cache lookup (never touches disk on the main thread).
    func memoryCachedImage(for id: UUID, revision: Int) -> NSImage? {
        memoryCache["\(id.uuidString)-\(revision)"]
    }

    /// Loads cached snapshot from RAM or decodes from disk off the main thread.
    func loadCachedImage(for id: UUID, revision: Int) async -> NSImage? {
        let key = "\(id.uuidString)-\(revision)"
        if let hit = memoryCache[key] { return hit }
        let fileURL = Self.snapshotURL(for: id)
        let loaded: NSImage? = await Task.detached(priority: .userInitiated) {
            guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
            return NSImage(contentsOf: fileURL)
        }.value
        if let loaded {
            memoryCache[key] = loaded
        }
        return loaded
    }

    func cachedImage(for id: UUID, revision: Int) -> NSImage? {
        let key = "\(id.uuidString)-\(revision)"
        if let hit = memoryCache[key] { return hit }
        let fileURL = Self.snapshotURL(for: id)
        guard FileManager.default.fileExists(atPath: fileURL.path),
              let img = NSImage(contentsOf: fileURL) else {
            return nil
        }
        memoryCache[key] = img
        return img
    }

    func saveCustomSnapshot(_ image: NSImage, for id: UUID) -> Bool {
        guard let jpeg = jpegData(from: image, maxWidth: 1280) else { return false }
        let dir = Self.snapshotsDirectory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let dest = Self.snapshotURL(for: id)
        do {
            try jpeg.write(to: dest, options: .atomic)
            // Evict old revisions from memory cache for this id
            memoryCache = memoryCache.filter { !$0.key.hasPrefix(id.uuidString) }
            return true
        } catch {
            return false
        }
    }

    func removeSnapshot(for id: UUID) {
        try? FileManager.default.removeItem(at: Self.snapshotURL(for: id))
        memoryCache = memoryCache.filter { !$0.key.hasPrefix(id.uuidString) }
    }

    /// Captures a real webpage screenshot offscreen if not already cached (or when `force` is true).
    func captureIfNeeded(for site: InspirationSite, force: Bool = false) async -> NSImage? {
        let id = site.id
        if !force, let cached = cachedImage(for: id, revision: site.snapshotRevision) {
            return cached
        }
        guard let url = site.url else { return nil }
        guard !inFlight.contains(id) else { return nil }
        inFlight.insert(id)
        defer { inFlight.remove(id) }

        let captured = await OffscreenWebSnapshotter().capture(url: url)
        guard let captured else { return nil }
        if saveCustomSnapshot(captured, for: id) {
            site.snapshotRevision += 1
            try? site.modelContext?.save()
            memoryCache["\(id.uuidString)-\(site.snapshotRevision)"] = captured
            return captured
        }
        return nil
    }

    private func jpegData(from image: NSImage, maxWidth: CGFloat) -> Data? {
        let size = image.size
        guard size.width > 0, size.height > 0 else { return nil }
        let scale = min(1.0, maxWidth / size.width)
        let targetW = max(1, Int((size.width * scale).rounded()))
        let targetH = max(1, Int((size.height * scale).rounded()))

        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: targetW,
            pixelsHigh: targetH,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return nil }

        NSGraphicsContext.saveGraphicsState()
        if let ctx = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.current = ctx
            ctx.imageInterpolation = .high
            image.draw(
                in: NSRect(x: 0, y: 0, width: targetW, height: targetH),
                from: NSRect(origin: .zero, size: size),
                operation: .copy,
                fraction: 1.0
            )
        }
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .jpeg, properties: [.compressionFactor: 0.86])
    }
}

/// One-shot offscreen WKWebView snapshotter with automatic timeout & cleanup.
@MainActor
private final class OffscreenWebSnapshotter: NSObject, WKNavigationDelegate {
    private var webView: WKWebView?
    private var continuation: CheckedContinuation<NSImage?, Never>?
    private var timeoutTask: Task<Void, Never>?
    private var finished = false

    func capture(url: URL) async -> NSImage? {
        await withCheckedContinuation { cont in
            self.continuation = cont

            let config = WKWebViewConfiguration()
            config.websiteDataStore = .nonPersistent()
            config.mediaTypesRequiringUserActionForPlayback = .all

            let wv = WKWebView(frame: NSRect(x: 0, y: 0, width: 1280, height: 800), configuration: config)
            wv.navigationDelegate = self
            wv.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
            self.webView = wv

            var request = URLRequest(url: url, timeoutInterval: 12)
            request.cachePolicy = .returnCacheDataElseLoad
            wv.load(request)

            timeoutTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(11))
                self?.takeSnapshotAndFinish()
            }
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor [weak self] in
            // Give hero images & webfonts ~1.2s to paint cleanly before snapping.
            try? await Task.sleep(for: .milliseconds(1200))
            self?.takeSnapshotAndFinish()
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        finish(with: nil)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        finish(with: nil)
    }

    private func takeSnapshotAndFinish() {
        guard !finished, let wv = webView else { return }
        let config = WKSnapshotConfiguration()
        config.rect = CGRect(x: 0, y: 0, width: 1280, height: 800)
        config.snapshotWidth = 960
        wv.takeSnapshot(with: config) { [weak self] image, _ in
            Task { @MainActor in
                self?.finish(with: image)
            }
        }
    }

    private func finish(with image: NSImage?) {
        guard !finished else { return }
        finished = true
        timeoutTask?.cancel()
        timeoutTask = nil
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        webView = nil
        continuation?.resume(returning: image)
        continuation = nil
    }
}
