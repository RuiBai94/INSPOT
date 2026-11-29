import Foundation
import SwiftData

/// A category is the top level collection and the same entity the coded folder
/// component draws. An asset lives in one category, or in none, which is Inbox.
@Model
final class ShelfCategory {
    #Index<ShelfCategory>([\.createdAt])

    var id: UUID = UUID()
    var name: String = "New Category"
    var createdAt: Date = Date()

    /// SF Symbol shown in the sidebar and on empty cards. User picked.
    var symbolName: String = "square.stack"
    /// Optional user-uploaded custom icon (normalized PNG <= 10 MB source), takes priority over `symbolName`.
    @Attribute(.externalStorage)
    var customIconData: Data? = nil
    /// Optional Eagle-style folder tint hex (e.g. "#FF3B30"). Empty = default label color.
    var colorHex: String = ""
    /// The asset whose preview fronts the card stack. Nil falls back to newest.
    var coverAssetID: UUID?

    /// Hierarchy and ordering for nested folders.
    var parent: ShelfCategory?
    @Relationship(inverse: \ShelfCategory.parent)
    var children: [ShelfCategory] = []
    var sortIndex: Int = 0

    @Relationship(deleteRule: .nullify, inverse: \Asset.category)
    var assets: [Asset] = []

    init(name: String = "New Category") {
        self.id = UUID()
        self.name = name
        self.createdAt = Date()
    }

    var itemCount: Int { assets.filter { !$0.isTrashed }.count }

    /// Total non-trashed assets in this folder and all descendant folders (cycle-safe).
    var recursiveItemCount: Int {
        var visited = Set<UUID>()
        func count(_ node: ShelfCategory) -> Int {
            guard visited.insert(node.id).inserted else { return 0 }
            return node.assets.filter { !$0.isTrashed }.count + node.children.reduce(0) { $0 + count($1) }
        }
        return count(self)
    }

    /// Set containing this category's ID plus every descendant category ID (cycle-safe).
    func selfAndDescendantIDs() -> Set<UUID> {
        var result = Set<UUID>()
        func walk(_ node: ShelfCategory) {
            guard result.insert(node.id).inserted else { return }
            for child in node.children {
                walk(child)
            }
        }
        walk(self)
        return result
    }

    /// True if `other` is this category or any descendant of it.
    func isAncestor(of other: ShelfCategory?) -> Bool {
        guard let other else { return false }
        return selfAndDescendantIDs().contains(other.id)
    }

    /// Dominant colors merged across everything inside, most common first. The
    /// extractor buckets coarsely, so equal hexes really are the same color.
    func palette(limit: Int = 10) -> [String] {
        var counts: [String: Int] = [:]
        for asset in assets where !asset.isTrashed {
            for hex in asset.dominantColors {
                counts[hex, default: 0] += 1
            }
        }
        // Ties break on the hex itself: dictionary order is randomized, so
        // without this, equal count colors swap places between renders.
        return counts
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .prefix(limit)
            .map(\.key)
    }
}
