import AppKit
import CoreGraphics
import ImageIO
import QuickLookThumbnailing
import UniformTypeIdentifiers

/// Disk backed thumbnail cache keyed by item id. Everything here runs off the main
/// actor and returns PNG/JPEG `Data`, so no non sendable image type crosses a boundary.
enum ThumbnailCache {

    static let pixelSize = CGSize(width: 512, height: 512)

    // MARK: Cache location

    static var directory: URL {
        LibraryLocation.thumbnailsDirectory
    }

    private static func cacheURL(for id: UUID) -> URL {
        directory.appending(path: "\(id.uuidString).png", directoryHint: .notDirectory)
    }

    /// Cached thumbnail data for an item, generating it from bookmark / originalPath if needed.
    static func thumbnailData(id: UUID, bookmark: Data?, originalPath: String = "") async -> Data? {
        let cached = cacheURL(for: id)
        if let data = try? Data(contentsOf: cached) {
            return data
        }

        guard let source = BookmarkStore.resolveURL(bookmark, fallbackPath: originalPath) else {
            return nil
        }

        let generated = await generate(for: source)
        if let generated {
            try? FileManager.default.createDirectory(
                at: directory, withIntermediateDirectories: true
            )
            try? generated.write(to: cached, options: .atomic)
        }
        return generated
    }

    static func hasCached(id: UUID) -> Bool {
        FileManager.default.fileExists(atPath: cacheURL(for: id).path)
    }

    static func removeCached(id: UUID) {
        try? FileManager.default.removeItem(at: cacheURL(for: id))
    }

    /// Stores image data that did not come from a file, such as Open Graph images for links.
    static func store(_ data: Data, id: UUID) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: cacheURL(for: id), options: .atomic)
    }

    // MARK: Generation

    private static func generate(for url: URL) async -> Data? {
        if let data = await quickLookThumbnail(for: url) {
            return data
        }
        return coreGraphicsThumbnail(for: url)
    }

    private static func quickLookThumbnail(for url: URL) async -> Data? {
        let request = QLThumbnailGenerator.Request(
            fileAt: url,
            size: pixelSize,
            scale: 2,
            representationTypes: .all
        )

        return await withCheckedContinuation { continuation in
            QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { representation, _ in
                let data = representation.flatMap { pngData(from: $0.cgImage) }
                continuation.resume(returning: data)
            }
        }
    }

    private static func coreGraphicsThumbnail(for url: URL) -> Data? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(pixelSize.width, pixelSize.height)
        ]

        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            return nil
        }
        return pngData(from: image)
    }

    private static func pngData(from image: CGImage?) -> Data? {
        guard let image else { return nil }

        let transparent = ThumbnailStore.usesAlpha(image)
        let type = transparent ? UTType.png : UTType.jpeg
        let options = transparent
            ? nil
            : [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary

        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data as CFMutableData, type.identifier as CFString, 1, nil
        ) else { return nil }

        CGImageDestinationAddImage(destination, image, options)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }
}
