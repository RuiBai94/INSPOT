import Foundation
import InspoCore

/// Manages copying/moving assets into INSPOT's Eagle-style `Items/<UUID>/` folder
/// and moving removed items to the macOS Trash.
enum LibraryStorage {
    enum IngestMode: Sendable {
        case copy
        case move
    }

    /// Copies or moves `src` into `Items/<UUID>/<sanitizedName>.<ext>` and returns the new URL.
    static func ingest(
        _ src: URL,
        mode: IngestMode,
        preferredName: String? = nil
    ) throws -> URL {
        LibraryLocation.ensureDirectories()
        let fm = FileManager.default

        let ext = src.pathExtension
        let rawBase: String
        if let preferredName, !preferredName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            rawBase = preferredName
        } else {
            rawBase = src.deletingPathExtension().lastPathComponent
        }
        let cleanBase = sanitizeFilename(rawBase)
        let filename = ext.isEmpty ? cleanBase : "\(cleanBase).\(ext)"

        let itemFolder = LibraryLocation.itemsDirectory.appending(
            path: UUID().uuidString,
            directoryHint: .isDirectory
        )
        try fm.createDirectory(at: itemFolder, withIntermediateDirectories: true)

        let destination = itemFolder.appending(path: filename, directoryHint: .notDirectory)
        switch mode {
        case .copy:
            try fm.copyItem(at: src, to: destination)
        case .move:
            do {
                try fm.moveItem(at: src, to: destination)
            } catch {
                // Cross-volume moves can fail; copy then remove source as fallback.
                try fm.copyItem(at: src, to: destination)
                try? fm.removeItem(at: src)
            }
        }
        return destination
    }

    /// If `originalPath` lives inside this library's `Items/` folder, moves its
    /// `<UUID>` item folder to the macOS Trash. External files are untouched.
    static func trash(originalPath: String) {
        guard !originalPath.isEmpty else { return }
        let fileURL = URL(fileURLWithPath: originalPath).standardizedFileURL
        let itemsRoot = LibraryLocation.itemsDirectory.standardizedFileURL

        let fileComponents = fileURL.pathComponents
        let rootComponents = itemsRoot.pathComponents
        guard fileComponents.count > rootComponents.count,
              Array(fileComponents.prefix(rootComponents.count)) == rootComponents
        else { return }

        // Direct child of Items/ is the <UUID> folder for this asset.
        let itemFolder = itemsRoot.appending(path: fileComponents[rootComponents.count], directoryHint: .isDirectory)
        guard FileManager.default.fileExists(atPath: itemFolder.path) else { return }
        try? FileManager.default.trashItem(at: itemFolder, resultingItemURL: nil)
    }

    /// Sanitizes a filename: strips `/`, `:`, `\0`, and control chars, trims whitespace,
    /// preserves CJK, caps at 120 UTF-8 bytes, and falls back to "Untitled".
    static func sanitizeFilename(_ name: String, maxBytes: Int = 120) -> String {
        FileNamer.sanitize(name, maxBytes: maxBytes)
    }
}
