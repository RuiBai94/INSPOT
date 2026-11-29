import AppKit
import Foundation
import UniformTypeIdentifiers

/// Builds drag payloads (`NSItemProvider`) for library assets so that:
/// 1. Dragging OUT to Finder, Desktop, Figma, Photoshop, WeChat, Preview, etc. delivers a
///    real, complete, viewable media file (`.jpg`, `.png`, `.webp`, `.mp4`, `.mov`, ...) via an
///    instant APFS copy-on-write clone — NEVER a `.textClipping` and NEVER moving/deleting the
///    library original!
/// 2. Dragging INSIDE INSPOT onto a sidebar folder or Trash carries the internal asset ID(s)
///    so folders reclassify assets cleanly without triggering duplicate file re-imports.
enum AssetDragHelper {
    static let internalTypeIdentifier = "app.inspot.asset-id"
    static let internalPasteboardType = NSPasteboard.PasteboardType(internalTypeIdentifier)

    private static let dragExportRoot: URL = FileManager.default.temporaryDirectory
        .appending(path: "INSPOTDragExport", directoryHint: .isDirectory)

    /// Creates an `NSItemProvider` for dragging `asset` (and, if `asset` is part of a multi-selection,
    /// preserves all selected IDs for internal folder drops).
    @MainActor
    static func itemProvider(for asset: Asset, selectedIDs: Set<UUID>) -> NSItemProvider {
        let draggedIDs: [UUID] = selectedIDs.contains(asset.id)
            ? Array(selectedIDs)
            : [asset.id]
        let idsPayload = draggedIDs.map(\.uuidString).joined(separator: "\n")

        let provider: NSItemProvider
        if !asset.isLink,
           let sourceURL = BookmarkStore.resolveURL(asset.bookmark, fallbackPath: asset.originalPath),
           FileManager.default.fileExists(atPath: sourceURL.path),
           let exportURL = makeCloneForDrag(from: sourceURL, displayName: asset.displayName) {
            // `NSItemProvider(contentsOf:)` registers the real file URL and concrete media UTType
            // (`public.jpeg`, `public.png`, `public.mpeg-4`, etc.) in the exact format macOS Finder,
            // Desktop, Preview, Figma, Photoshop, WeChat, and browsers expect.
            provider = NSItemProvider(contentsOf: exportURL) ?? NSItemProvider()
            provider.suggestedName = asset.name
        } else if let linkURL = asset.linkURL {
            provider = NSItemProvider(object: linkURL as NSURL)
            provider.suggestedName = asset.name
        } else {
            provider = NSItemProvider()
        }

        // Attach internal InspoShelf asset ID(s) for in-app sidebar/folder/trash drops.
        // Visibility `.ownProcess` ensures external apps (like Finder) never see raw text IDs.
        provider.registerDataRepresentation(
            forTypeIdentifier: internalTypeIdentifier,
            visibility: .ownProcess
        ) { completion in
            completion(Data(idsPayload.utf8), nil)
            return nil
        }

        return provider
    }

    /// Reads internal dragged asset UUIDs from an AppKit dragging pasteboard, if present.
    static func extractInternalAssetIDs(from pasteboard: NSPasteboard) -> [UUID] {
        // 1. Preferred: dedicated internal pasteboard type.
        if let data = pasteboard.data(forType: internalPasteboardType),
           let raw = String(data: data, encoding: .utf8) {
            let uuids = raw
                .split(whereSeparator: \.isNewline)
                .compactMap { UUID(uuidString: String($0).trimmingCharacters(in: .whitespaces)) }
            if !uuids.isEmpty {
                return uuids
            }
        }

        // 2. Fallback: legacy plain UUID strings (if any).
        if let strings = pasteboard.readObjects(forClasses: [NSString.self], options: nil) as? [String] {
            let uuids = strings.compactMap(UUID.init(uuidString:))
            if !uuids.isEmpty {
                return uuids
            }
        }
        return []
    }

    /// Returns true if the pasteboard carries a file URL from our own drag export staging folder
    /// or inside the InspoShelf library itself (prevents accidental self-reimport duplicates).
    static func isInternalDrag(_ pasteboard: NSPasteboard) -> Bool {
        if !extractInternalAssetIDs(from: pasteboard).isEmpty {
            return true
        }
        if let urls = pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL] {
            let dragPrefix = dragExportRoot.standardizedFileURL.path
            let libPrefix = LibraryLocation.itemsDirectory.standardizedFileURL.path
            if !urls.isEmpty && urls.allSatisfy({
                let p = $0.standardizedFileURL.path
                return p.hasPrefix(dragPrefix) || p.hasPrefix(libPrefix)
            }) {
                return true
            }
        }
        return false
    }

    /// Creates an instant APFS copy-on-write clone in a temporary directory with a clean filename.
    /// Because it lives in temp, Finder/Desktop can safely copy or move it without ever touching
    /// the original file stored in `~/Pictures/InspoShelf.library/Items/`.
    private static func makeCloneForDrag(from sourceURL: URL, displayName: String) -> URL? {
        let fm = FileManager.default
        cleanupStaleExports()

        let dir = dragExportRoot.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        do {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            let sanitized = sanitizeFilename(displayName, fallbackExt: sourceURL.pathExtension)
            let destURL = dir.appending(path: sanitized)
            try fm.copyItem(at: sourceURL, to: destURL)
            return destURL
        } catch {
            return nil
        }
    }

    private static func sanitizeFilename(_ raw: String, fallbackExt: String) -> String {
        let cleaned = raw
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        var name = cleaned.isEmpty ? "INSPOT-Asset" : cleaned
        if !fallbackExt.isEmpty && !name.lowercased().hasSuffix(".\(fallbackExt.lowercased())") {
            name += ".\(fallbackExt)"
        }
        return name
    }

    private static func cleanupStaleExports() {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(
            at: dragExportRoot,
            includingPropertiesForKeys: [.creationDateKey],
            options: [.skipsHiddenFiles]
        ) else { return }
        let cutoff = Date().addingTimeInterval(-600)
        for url in entries {
            if let created = (try? url.resourceValues(forKeys: [.creationDateKey]))?.creationDate,
               created < cutoff {
                try? fm.removeItem(at: url)
            }
        }
    }
}
