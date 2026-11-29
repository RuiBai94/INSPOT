import Foundation
import NaturalLanguage

/// Unified search matcher used by the main library and Quick Shelf.
/// Supports multi-token AND queries across names, notes, tags, platforms, creators,
/// source URLs, file formats, Vision labels (with synonyms), and English/Chinese/hex colors.
final class AssetSearchEngine {

    /// Load Apple's English word embedding lazily once per process instead of per search token.
    nonisolated(unsafe) private static let englishEmbedding: NLEmbedding? = NLEmbedding.wordEmbedding(for: .english)

    private var expansionCache: [String: [String]] = [:]

    func matches(_ asset: Asset, query rawQuery: String) -> Bool {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return true }

        // Multi-word AND search: every whitespace-separated token must match.
        let tokens = trimmed.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        return tokens.allSatisfy { matchesSingleToken(asset, token: $0) }
    }

    private func matchesSingleToken(_ asset: Asset, token query: String) -> Bool {
        if asset.name.localizedCaseInsensitiveContains(query)
            || asset.kind.title.localizedCaseInsensitiveContains(query)
            || (!asset.note.isEmpty && asset.note.localizedCaseInsensitiveContains(query))
            || (!asset.uploader.isEmpty && asset.uploader.localizedCaseInsensitiveContains(query))
            || (!asset.platform.isEmpty && asset.platform.localizedCaseInsensitiveContains(query)) {
            return true
        }

        // Rating tokens (e.g. "5星", "4星", "5star")
        if let rating = Self.matchedRating(query) {
            if asset.rating >= rating { return true }
        }

        // Color name (English or Chinese) matches extracted dominant palette.
        if let colorName = Self.matchedColorName(query) {
            if asset.dominantColors.contains(where: { Self.names(forHex: $0).contains(colorName) }) {
                return true
            }
        }

        // Hex color proximity search.
        if let target = Self.rgb(from: query) {
            return asset.dominantColors.contains { hex in
                guard let candidate = Self.rgb(from: hex) else { return false }
                let distance = abs(target.0 - candidate.0)
                    + abs(target.1 - candidate.1)
                    + abs(target.2 - candidate.2)
                return distance < 150
            }
        }

        // File extension & aliases.
        let ext = asset.fileExtension.lowercased()
        if !ext.isEmpty {
            if ext.contains(query) || query.contains(ext) { return true }
            let aliases: [String: Set<String>] = [
                "jpg": ["jpeg"], "jpeg": ["jpg"],
                "mov": ["video", "movie", "视频"], "mp4": ["video", "movie", "视频"],
                "png": ["image", "图片"], "webp": ["image", "图片"], "gif": ["动图", "image"]
            ]
            if aliases[ext]?.contains(query) == true { return true }
        }

        // Source URL / domain.
        if let domain = asset.linkDomain, domain.localizedCaseInsensitiveContains(query) {
            return true
        }
        if !asset.sourceURLString.isEmpty, asset.sourceURLString.localizedCaseInsensitiveContains(query) {
            return true
        }

        // User tags.
        if !asset.tags.isEmpty,
           asset.tags.contains(where: { $0.localizedCaseInsensitiveContains(query) }) {
            return true
        }

        // On-device Vision labels with synonym expansion.
        for term in expandedTerms(for: query) {
            if asset.visionLabels.contains(where: { $0.contains(term) }) {
                return true
            }
        }
        return false
    }

    private func expandedTerms(for query: String) -> [String] {
        if let hit = expansionCache[query] { return hit }

        var terms = [query]
        // Only query the English word embedding for single ASCII alphabetic tokens.
        if !query.contains(" "),
           query.count >= 2,
           query.utf8.allSatisfy({ ($0 >= 65 && $0 <= 90) || ($0 >= 97 && $0 <= 122) }),
           let embedding = Self.englishEmbedding {
            let neighbours = embedding.neighbors(for: query, maximumCount: 6)
                .filter { $0.1 < 1.05 }
                .map { $0.0.lowercased() }
            terms.append(contentsOf: neighbours)
        }

        if expansionCache.count >= 128 {
            expansionCache.removeAll(keepingCapacity: true)
        }
        expansionCache[query] = terms
        return terms
    }

    // MARK: Colors (English + Chinese)

    private static let colorAliases: [String: String] = [
        "grey": "gray", "violet": "purple", "magenta": "pink", "crimson": "red",
        "maroon": "red", "navy": "blue", "aqua": "cyan", "teal": "cyan",
        "turquoise": "cyan", "lime": "green", "beige": "brown", "tan": "brown",
        "gold": "yellow",
        "红": "red", "红色": "red",
        "橙": "orange", "橙色": "orange", "橘色": "orange",
        "黄": "yellow", "黄色": "yellow", "金色": "yellow",
        "绿": "green", "绿色": "green",
        "青": "cyan", "青色": "cyan",
        "蓝": "blue", "蓝色": "blue",
        "紫": "purple", "紫色": "purple",
        "粉": "pink", "粉色": "pink", "桃红": "pink",
        "棕": "brown", "棕色": "brown", "褐色": "brown", "咖啡色": "brown",
        "黑": "black", "黑色": "black",
        "白": "white", "白色": "white",
        "灰": "gray", "灰色": "gray"
    ]

    private static let colorWords: Set<String> = [
        "red", "orange", "yellow", "green", "cyan", "blue", "purple", "pink",
        "brown", "black", "white", "gray"
    ]

    private static func matchedRating(_ query: String) -> Int? {
        for stars in 1...5 {
            if query == "\(stars)星" || query == "\(stars)star" || query == "\(stars)stars" || query == "★\(stars)" {
                return stars
            }
        }
        return nil
    }

    private static func matchedColorName(_ query: String) -> String? {
        let canonical = colorAliases[query] ?? query
        return colorWords.contains(canonical) ? canonical : nil
    }

    private static func names(forHex hex: String) -> Set<String> {
        guard let (r, g, b) = rgb(from: hex) else { return [] }
        let rf = Double(r) / 255, gf = Double(g) / 255, bf = Double(b) / 255

        let maxV = max(rf, gf, bf)
        let minV = min(rf, gf, bf)
        let delta = maxV - minV
        let brightness = maxV
        let saturation = maxV == 0 ? 0 : delta / maxV

        if brightness < 0.16 { return ["black"] }
        if saturation < 0.14 { return brightness > 0.82 ? ["white"] : ["gray"] }

        var hue = 0.0
        if delta > 0 {
            if maxV == rf {
                hue = 60 * ((gf - bf) / delta).truncatingRemainder(dividingBy: 6)
            } else if maxV == gf {
                hue = 60 * ((bf - rf) / delta + 2)
            } else {
                hue = 60 * ((rf - gf) / delta + 4)
            }
            if hue < 0 { hue += 360 }
        }

        var names = Set<String>()
        switch hue {
        case ..<15, 345...: names.insert("red")
        case 15..<45: names.insert("orange")
        case 45..<70: names.insert("yellow")
        case 70..<165: names.insert("green")
        case 165..<200: names.insert("cyan")
        case 200..<256: names.insert("blue")
        case 256..<290: names.insert("purple")
        default: names.insert("pink")
        }

        if hue < 70 || hue >= 345, brightness < 0.6, saturation > 0.25 {
            names.insert("brown")
        }
        return names
    }

    private static func rgb(from text: String) -> (Int, Int, Int)? {
        var cleaned = text.trimmingCharacters(in: .whitespaces)
        if cleaned.hasPrefix("#") { cleaned.removeFirst() }
        guard cleaned.count == 6, cleaned.allSatisfy(\.isHexDigit),
              let value = UInt32(cleaned, radix: 16)
        else { return nil }
        return (Int((value >> 16) & 0xFF), Int((value >> 8) & 0xFF), Int(value & 0xFF))
    }
}
