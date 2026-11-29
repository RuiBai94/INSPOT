import AppKit
import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Everything known about a file at import time. Sendable so it can cross back to
/// the main actor, where the SwiftData model is created.
struct ImportedFile: Sendable {
    let name: String
    let kind: ItemKind
    let bookmark: Data
    let originalPath: String
    let fileSize: Int64
    let pixelWidth: Int
    let pixelHeight: Int
    let durationSeconds: Double
    let createdAt: Date?
    let modifiedAt: Date?
    let dominantColors: [String]
}

/// Reads metadata and mints bookmarks for library-ingested files. Runs off the main actor.
enum ImportService {

    static func prepare(urls: [URL]) async -> [ImportedFile] {
        var results: [ImportedFile] = []
        for url in urls {
            if let file = await prepare(url: url) {
                results.append(file)
            }
        }
        return results
    }

    static func prepare(url: URL) async -> ImportedFile? {
        guard !ImportExclusions.excludes(url) else { return nil }

        let keys: Set<URLResourceKey> = [
            .contentTypeKey, .fileSizeKey, .creationDateKey, .contentModificationDateKey
        ]
        let values = try? url.resourceValues(forKeys: keys)

        // Plain directories are handled at the LibraryActions level (recursively imported as collections).
        if values?.contentType?.conforms(to: .folder) == true {
            return nil
        }

        guard let type = values?.contentType, let kind = ItemKind.matching(type) else {
            return nil
        }
        guard let bookmark = try? BookmarkStore.makeBookmark(for: url) else {
            return nil
        }

        let dimensions: (width: Int, height: Int)?
        let duration: Double
        let colors: [String]
        if kind == .video {
            let videoMeta = await videoMetadata(of: url)
            dimensions = videoMeta.dimensions
            duration = videoMeta.duration
            colors = videoMeta.colors
        } else {
            dimensions = pixelDimensions(of: url)
            duration = 0
            colors = (kind == .image || kind == .svg) ? ColorExtractor.dominantColors(of: url) : []
        }

        return ImportedFile(
            name: url.deletingPathExtension().lastPathComponent,
            kind: kind,
            bookmark: bookmark,
            originalPath: url.path(percentEncoded: false),
            fileSize: Int64(values?.fileSize ?? 0),
            pixelWidth: dimensions?.width ?? 0,
            pixelHeight: dimensions?.height ?? 0,
            durationSeconds: duration,
            createdAt: values?.creationDate,
            modifiedAt: values?.contentModificationDate,
            dominantColors: colors
        )
    }

    /// Recursively discovers supported files inside a dropped folder.
    static func discoverSupportedFiles(in directory: URL, cap: Int = 1000) -> [URL] {
        let skipped: Set<String> = [
            "node_modules", ".git", ".build", "build", "dist", "Pods", ".venv",
            "venv", "DerivedData", "vendor", "target", ".next", ".svelte-kit"
        ]
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .contentTypeKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else { return [] }

        var results: [URL] = []
        for case let file as URL in enumerator {
            if results.count >= cap { break }
            guard let vals = try? file.resourceValues(
                forKeys: [.isRegularFileKey, .isDirectoryKey, .contentTypeKey]
            ) else { continue }
            if vals.isDirectory == true {
                if skipped.contains(file.lastPathComponent) { enumerator.skipDescendants() }
                continue
            }
            guard vals.isRegularFile == true,
                  !ImportExclusions.excludes(file),
                  let type = vals.contentType,
                  ItemKind.matching(type) != nil
            else { continue }
            results.append(file)
        }
        return results
    }

    // MARK: Dimensions & Duration

    /// Reads the natural dimensions, duration, and poster-frame dominant colors of a video.
    private static func videoMetadata(of url: URL) async -> (dimensions: (width: Int, height: Int)?, duration: Double, colors: [String]) {
        let avAsset = AVURLAsset(url: url)
        var dims: (width: Int, height: Int)? = nil
        var secs: Double = 0
        var colors: [String] = []

        if let tracks = try? await avAsset.loadTracks(withMediaType: .video),
           let track = tracks.first,
           let size = try? await track.load(.naturalSize),
           let transform = try? await track.load(.preferredTransform) {
            let oriented = size.applying(transform)
            let w = Int(abs(oriented.width).rounded())
            let h = Int(abs(oriented.height).rounded())
            if w > 0, h > 0 { dims = (w, h) }
        }
        if let dur = try? await avAsset.load(.duration), dur.seconds.isFinite, dur.seconds > 0 {
            secs = dur.seconds
        }

        let generator = AVAssetImageGenerator(asset: avAsset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 96, height: 96)
        let sampleTime = CMTime(seconds: min(1.0, secs * 0.2), preferredTimescale: 600)
        if let cgImage = try? await generator.image(at: sampleTime).image {
            colors = ColorExtractor.dominantColors(in: cgImage)
        }
        return (dims, secs, colors)
    }

    /// Reads pixel dimensions without decoding the image.
    private static func pixelDimensions(of url: URL) -> (width: Int, height: Int)? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        else { return nil }

        guard let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int
        else { return nil }

        return (width, height)
    }
}

/// Pulls a small palette out of an image by downsampling and bucketing.
enum ColorExtractor {

    static func dominantColors(of url: URL, limit: Int = 5) -> [String] {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceThumbnailMaxPixelSize: 48
              ] as CFDictionary)
        else { return [] }

        return dominantColors(in: image, limit: limit)
    }

    static func dominantColors(in image: CGImage, limit: Int = 5) -> [String] {
        let width = 32
        let height = 32
        var pixels = [UInt8](repeating: 0, count: width * height * 4)

        guard let context = CGContext(
            data: &pixels,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return [] }

        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))

        // Bucket into a coarse grid so near identical shades collapse together.
        var counts: [Int: Int] = [:]
        for index in stride(from: 0, to: pixels.count, by: 4) {
            let alpha = pixels[index + 3]
            guard alpha > 128 else { continue }

            let r = Int(pixels[index]) / 32
            let g = Int(pixels[index + 1]) / 32
            let b = Int(pixels[index + 2]) / 32
            counts[(r << 10) | (g << 5) | b, default: 0] += 1
        }

        return counts
            .sorted { $0.value > $1.value }
            .prefix(limit)
            .map { key, _ in
                let r = ((key >> 10) & 0x1F) * 32 + 16
                let g = ((key >> 5) & 0x1F) * 32 + 16
                let b = (key & 0x1F) * 32 + 16
                return String(format: "#%02X%02X%02X", min(r, 255), min(g, 255), min(b, 255))
            }
    }
}
