import Foundation

/// Creating and resolving file bookmarks without app-sandbox security scopes.
/// Falls back to `originalPath` when a bookmark is missing or stale.
enum BookmarkStore {

    static func makeBookmark(for url: URL) throws -> Data {
        try url.bookmarkData(
            options: [],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
    }

    /// Resolves a bookmark (or falls back to `fallbackPath`) and runs `body`.
    static func withResolvedURL<T>(
        _ bookmark: Data?,
        fallbackPath: String = "",
        _ body: (URL) throws -> T
    ) rethrows -> T? {
        guard let url = resolveURL(bookmark, fallbackPath: fallbackPath) else {
            return nil
        }
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        return try body(url)
    }

    /// Resolves a bookmark without UI, falling back to `fallbackPath` if the file exists there.
    static func resolveURL(_ bookmark: Data?, fallbackPath: String = "") -> URL? {
        if let bookmark {
            var isStale = false
            if let url = try? URL(
                resolvingBookmarkData: bookmark,
                options: [.withoutUI],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            ), FileManager.default.fileExists(atPath: url.path) {
                return url
            }
        }
        if !fallbackPath.isEmpty {
            let fallback = URL(fileURLWithPath: fallbackPath)
            if FileManager.default.fileExists(atPath: fallback.path) {
                return fallback
            }
        }
        return nil
    }
}
