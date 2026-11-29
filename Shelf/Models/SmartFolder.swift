import Foundation
import SwiftData

/// Eagle-style Smart Folder: dynamically groups non-trashed assets matching saved filter rules.
@Model
final class SmartFolder {
    var id: UUID = UUID()
    var name: String = "Smart Folder"
    var symbolName: String = "sparkles.rectangle.stack"
    var colorHex: String = "#1E88E5"
    var createdAt: Date = Date()

    // Filter rules (empty / 0 / "all" means unrestricted)
    var keyword: String = ""
    var kindRaw: String = "all"
    var formatFilter: String = ""
    var requiredTag: String = ""
    var colorFilterHex: String = ""
    var minRating: Int = 0
    var platformFilter: String = ""
    var orientationRaw: String = "all"
    /// 0 = any time; otherwise only assets added within the last N days.
    var recentDays: Int = 0

    init(
        name: String = "Smart Folder",
        symbolName: String = "sparkles.rectangle.stack",
        colorHex: String = "#1E88E5",
        keyword: String = "",
        kindRaw: String = "all",
        formatFilter: String = "",
        requiredTag: String = "",
        colorFilterHex: String = "",
        minRating: Int = 0,
        platformFilter: String = "",
        orientationRaw: String = "all",
        recentDays: Int = 0
    ) {
        self.id = UUID()
        self.name = name
        self.symbolName = symbolName
        self.colorHex = colorHex
        self.createdAt = Date()
        self.keyword = keyword
        self.kindRaw = kindRaw
        self.formatFilter = formatFilter
        self.requiredTag = requiredTag
        self.colorFilterHex = colorFilterHex
        self.minRating = minRating
        self.platformFilter = platformFilter
        self.orientationRaw = orientationRaw
        self.recentDays = recentDays
    }

    func matches(_ asset: Asset, engine: AssetSearchEngine) -> Bool {
        guard !asset.isTrashed else { return false }

        let kind = KindFilter(rawValue: kindRaw) ?? .all
        guard kind.matches(asset) else { return false }

        let orientation = OrientationFilter(rawValue: orientationRaw) ?? .all
        guard orientation.matches(asset) else { return false }

        if minRating > 0, asset.rating < minRating {
            return false
        }

        if !formatFilter.isEmpty {
            let ext = asset.fileExtension.lowercased()
            let target = formatFilter.lowercased()
            let matchesExt = (ext == target)
                || (target == "jpg" && ext == "jpeg")
                || (target == "jpeg" && ext == "jpg")
            if !matchesExt { return false }
        }

        if !requiredTag.isEmpty,
           !asset.tags.contains(where: { $0.caseInsensitiveCompare(requiredTag) == .orderedSame }) {
            return false
        }

        if !platformFilter.isEmpty {
            let p = asset.platform.lowercased()
            let src = (asset.sourceName ?? "").lowercased()
            let domain = (asset.linkDomain ?? "").lowercased()
            let target = platformFilter.lowercased()
            if !p.contains(target) && !src.contains(target) && !domain.contains(target) {
                return false
            }
        }

        if !colorFilterHex.isEmpty, !engine.matches(asset, query: colorFilterHex) {
            return false
        }

        if recentDays > 0 {
            let cutoff = Date().addingTimeInterval(-Double(recentDays) * 86_400)
            if asset.addedAt < cutoff { return false }
        }

        if !keyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           !engine.matches(asset, query: keyword) {
            return false
        }

        return true
    }
}
