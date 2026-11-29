import Foundation
import InspoCore
import SwiftData

/// One piece of material in the library. The file itself is never copied: `bookmark`
/// is a security scoped reference to wherever the user keeps it.
@Model
final class Asset {
    #Index<Asset>([\.addedAt], [\.name])

    var id: UUID = UUID()
    var name: String = ""
    var kindRaw: String = ItemKind.image.rawValue

    /// Security scoped bookmark. Nil only for content authored inside Shelf.
    var bookmark: Data?
    /// Last known path, shown when the original cannot be resolved.
    var originalPath: String = ""
    /// Set for links, which have no file and therefore no bookmark.
    var linkURLString: String = ""
    /// When the link's site last answered a preview fetch. Nil means never reached,
    /// which is the only state that stays eligible for another automatic try.
    var previewFetchedAt: Date?
    /// Bumped when the cached preview changes after import, such as an Open Graph
    /// image arriving. Thumbnail views key on it to reload.
    var thumbnailRevision: Int = 0

    /// What the on device classifier saw in the preview. Searchable, lowercase.
    var visionLabels: [String] = []
    /// Set once the classifier has run, so the backfill never repeats work, even
    /// for images where it found nothing.
    var visionScanned: Bool = false

    /// Dev project metadata, gathered by a shallow scan at import.
    var projectLanguages: [String] = []
    var projectFileCount: Int = 0
    var projectIsGit: Bool = false

    var fileSize: Int64 = 0
    var pixelWidth: Int = 0
    var pixelHeight: Int = 0

    var addedAt: Date = Date()
    var contentCreatedAt: Date?
    var contentModifiedAt: Date?

    var note: String = ""
    var tags: [String] = []
    /// Dominant colors as hex, extracted at import for images and SVG.
    var dominantColors: [String] = []

    /// Web provenance & media metadata (defaults ensure lightweight SwiftData migration).
    var sourceURLString: String = ""
    var mediaURLString: String = ""
    var platform: String = ""
    var rating: Int = 0
    var durationSeconds: Double = 0
    var uploader: String = ""

    var category: ShelfCategory?
    /// Additional folder memberships so an asset can belong to multiple folders (Eagle-style).
    var extraCategoryIDs: [UUID] = []
    /// Non-nil when soft-deleted into the in-app Trash (Eagle-style).
    var trashedAt: Date? = nil

    init(
        name: String,
        kind: ItemKind,
        bookmark: Data?,
        originalPath: String,
        fileSize: Int64 = 0,
        pixelWidth: Int = 0,
        pixelHeight: Int = 0,
        contentCreatedAt: Date? = nil,
        contentModifiedAt: Date? = nil,
        dominantColors: [String] = [],
        category: ShelfCategory? = nil
    ) {
        self.id = UUID()
        self.name = name
        self.kindRaw = kind.rawValue
        self.bookmark = bookmark
        self.originalPath = originalPath
        self.fileSize = fileSize
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.addedAt = Date()
        self.contentCreatedAt = contentCreatedAt
        self.contentModifiedAt = contentModifiedAt
        self.category = category
        self.dominantColors = dominantColors
    }

    var kind: ItemKind {
        ItemKind(rawValue: kindRaw) ?? .image
    }

    var isLink: Bool { kind == .link }
    var isProject: Bool { kind == .project }
    var isTrashed: Bool { trashedAt != nil }

    var linkURL: URL? {
        if !sourceURLString.isEmpty, let url = URL(string: sourceURLString) {
            return url
        }
        return linkURLString.isEmpty ? nil : URL(string: linkURLString)
    }

    var durationText: String? {
        guard durationSeconds > 0 else { return nil }
        let total = Int(durationSeconds.rounded())
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%d:%02d", m, s)
    }

    /// Host without a leading www, which is what a link card shows.
    var linkDomain: String? {
        guard let host = linkURL?.host() else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    var allCategoryIDs: Set<UUID> {
        var ids = Set(extraCategoryIDs)
        if let primary = category?.id { ids.insert(primary) }
        return ids
    }

    var isUncategorized: Bool {
        category == nil && extraCategoryIDs.isEmpty
    }

    func belongsToAny(_ ids: Set<UUID>) -> Bool {
        if let primary = category?.id, ids.contains(primary) { return true }
        return extraCategoryIDs.contains { ids.contains($0) }
    }

    /// Human name for the link's source: known platforms by name, otherwise the
    /// domain with its ending trimmed and capitalized.
    var sourceName: String? {
        guard let url = linkURL, let domain = linkDomain else { return nil }
        let site = MediaSite.detect(url)
        if site != .other {
            return site.displayName
        }

        let known: [String: String] = [
            "vimeo.com": "Vimeo", "github.com": "GitHub", "figma.com": "Figma",
            "x.com": "X", "twitter.com": "X", "instagram.com": "Instagram",
            "medium.com": "Medium", "producthunt.com": "Product Hunt",
            "unsplash.com": "Unsplash", "huaban.com": "Huaban",
            "xiaohongshu.com": "Xiaohongshu", "artstation.com": "ArtStation"
        ]
        if let name = known.first(where: { domain.hasSuffix($0.key) })?.value {
            return name
        }
        let base = domain.split(separator: ".").first.map(String.init) ?? domain
        return base.prefix(1).uppercased() + base.dropFirst()
    }

    /// Derived from the stored path rather than a field, so it also applies to
    /// assets imported before extensions were shown.
    var fileExtension: String {
        isLink ? "" : URL(fileURLWithPath: originalPath).pathExtension
    }

    /// What the user sees. Finder shows the extension, so Shelf does too.
    var displayName: String {
        fileExtension.isEmpty ? name : "\(name).\(fileExtension)"
    }

    /// Dimensions line for the inspector and list detail, when meaningful.
    var dimensionsText: String? {
        guard pixelWidth > 0, pixelHeight > 0 else { return nil }
        return "\(pixelWidth) x \(pixelHeight)"
    }

    var fileSizeText: String? {
        guard fileSize > 0 else { return nil }
        return ByteCountFormatter.string(fromByteCount: fileSize, countStyle: .file)
    }

    /// What the list row shows trailing: the domain for links, otherwise
    /// dimensions when we have them, else size.
    var detailText: String? {
        if isLink { return linkDomain }
        if isProject {
            var parts: [String] = []
            if let language = projectLanguages.first { parts.append(language) }
            if projectFileCount > 0 { parts.append("\(projectFileCount) files") }
            return parts.isEmpty ? nil : parts.joined(separator: ", ")
        }
        return dimensionsText ?? fileSizeText
    }
}
