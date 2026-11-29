import Foundation
import SwiftData

/// A curated website bookmark inside the "灵感站" (Inspiration Sites) gallery.
/// Displays a real rendered webpage preview card with title, subtitle, category tag,
/// and supports in-app live WKWebView browsing or opening in Chrome.
@Model
final class InspirationSite {
    var id: UUID = UUID()
    var title: String = ""
    var urlString: String = ""
    var subtitle: String = ""
    var categoryTag: String = ""
    var note: String = ""
    var tags: [String] = []
    var rating: Int = 0
    var isFavorite: Bool = false
    var addedAt: Date = Date()
    /// Non-nil when soft-deleted into the unified in-app Trash so users can restore or permanently delete it.
    var trashedAt: Date? = nil
    /// Incremented whenever the cached live webpage screenshot is refreshed.
    var snapshotRevision: Int = 0

    var isTrashed: Bool { trashedAt != nil }

    init(
        title: String,
        urlString: String,
        subtitle: String = "",
        categoryTag: String = "",
        note: String = "",
        isFavorite: Bool = false
    ) {
        self.id = UUID()
        self.title = title
        self.urlString = urlString
        self.subtitle = subtitle
        self.categoryTag = categoryTag
        self.note = note
        self.isFavorite = isFavorite
        self.addedAt = Date()
    }

    var url: URL? {
        let trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.lowercased().hasPrefix("http://") || trimmed.lowercased().hasPrefix("https://") {
            return URL(string: trimmed)
        }
        return URL(string: "https://" + trimmed)
    }

    var host: String {
        guard let host = url?.host() else { return urlString }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}
