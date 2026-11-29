import Foundation

/// Upgrades thumbnail CDN image URLs to their highest-resolution variants.
/// Always returns an ordered, deduplicated list ending with the original URL.
public enum ImageURLUpgrader {
    public static func candidates(for url: URL) -> [URL] {
        guard let host = url.host()?.lowercased() else { return [url] }
        var list: [URL] = []

        if host == "i.pinimg.com" {
            list.append(contentsOf: pinterestCandidates(for: url))
        } else if host == "mir-s3-cdn-cf.behance.net" || host.hasSuffix(".behance.net") {
            list.append(contentsOf: behanceCandidates(for: url))
        } else if host == "cdn.dribbble.com" {
            if let upgraded = dribbbleCandidate(for: url) {
                list.append(upgraded)
            }
        } else if host == "pbs.twimg.com" {
            if let upgraded = twitterCandidate(for: url) {
                list.append(upgraded)
            }
        } else if host == "images.unsplash.com" {
            if let upgraded = unsplashCandidate(for: url) {
                list.append(upgraded)
            }
        } else if host.hasSuffix(".huaban.com") || host.hasSuffix(".huabanimg.com") {
            if let upgraded = huabanCandidate(for: url) {
                list.append(upgraded)
            }
        }

        list.append(url)
        return deduplicate(list)
    }

    private static func pinterestCandidates(for url: URL) -> [URL] {
        let path = url.path
        // Match /<seg>/<rest> where <seg> is \d+x, \d+x\d+(_RS)?, or originals
        let pattern = #"^/(\d+x(?:\d+(?:_RS)?)?|originals)/(.+)$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: path, range: NSRange(path.startIndex..., in: path)),
              let restRange = Range(match.range(at: 2), in: path)
        else { return [] }

        let rest = String(path[restRange])
        var results: [URL] = []

        if let orig = replacingPath(url, with: "/originals/\(rest)") {
            results.append(orig)
        }
        let lowerRest = rest.lowercased()
        if lowerRest.hasSuffix(".jpg") || lowerRest.hasSuffix(".jpeg") {
            let pngRest: String
            if lowerRest.hasSuffix(".jpeg") {
                pngRest = String(rest.dropLast(5)) + ".png"
            } else {
                pngRest = String(rest.dropLast(4)) + ".png"
            }
            if let origPng = replacingPath(url, with: "/originals/\(pngRest)") {
                results.append(origPng)
            }
        }
        if let mid = replacingPath(url, with: "/736x/\(rest)") {
            results.append(mid)
        }
        return results
    }

    private static func behanceCandidates(for url: URL) -> [URL] {
        let path = url.path
        if let regex = try? NSRegularExpression(pattern: #"^(/project_modules/)([^/]+)(/.+)$"#),
           let match = regex.firstMatch(in: path, range: NSRange(path.startIndex..., in: path)),
           let prefixRange = Range(match.range(at: 1), in: path),
           let suffixRange = Range(match.range(at: 3), in: path) {
            let prefix = String(path[prefixRange])
            let suffix = String(path[suffixRange])
            return ["source", "max_3840", "fs", "1400"].compactMap { size in
                replacingPath(url, with: "\(prefix)\(size)\(suffix)")
            }
        }

        if let regex = try? NSRegularExpression(pattern: #"^(/projects/)([^/]+)(/.+)$"#),
           let match = regex.firstMatch(in: path, range: NSRange(path.startIndex..., in: path)),
           let prefixRange = Range(match.range(at: 1), in: path),
           let suffixRange = Range(match.range(at: 3), in: path) {
            let prefix = String(path[prefixRange])
            let suffix = String(path[suffixRange])
            if let upgraded = replacingPath(url, with: "\(prefix)max_808\(suffix)") {
                return [upgraded]
            }
        }
        return []
    }

    private static func dribbbleCandidate(for url: URL) -> URL? {
        guard var comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let items = comps.queryItems, !items.isEmpty
        else { return nil }

        let stripped = items.filter { item in
            let lower = item.name.lowercased()
            return lower != "resize" && lower != "vertical"
        }
        guard stripped.count != items.count else { return nil }
        comps.queryItems = stripped.isEmpty ? nil : stripped
        return comps.url
    }

    private static func twitterCandidate(for url: URL) -> URL? {
        guard url.path.hasPrefix("/media/"),
              var comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else { return nil }

        var items = comps.queryItems ?? []
        if let idx = items.firstIndex(where: { $0.name == "name" }) {
            items[idx].value = "orig"
        } else {
            items.append(URLQueryItem(name: "name", value: "orig"))
        }
        comps.queryItems = items
        return comps.url
    }

    private static func unsplashCandidate(for url: URL) -> URL? {
        guard var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        var items = comps.queryItems ?? []
        items.removeAll { $0.name == "w" || $0.name == "h" || $0.name == "q" || $0.name == "fit" }
        items.append(URLQueryItem(name: "w", value: "2400"))
        items.append(URLQueryItem(name: "q", value: "90"))
        comps.queryItems = items
        return comps.url
    }

    private static func huabanCandidate(for url: URL) -> URL? {
        let path = url.path
        guard let range = path.range(of: #"_fw\d+.*$"#, options: .regularExpression) else { return nil }
        let upgradedPath = String(path[..<range.lowerBound])
        return replacingPath(url, with: upgradedPath)
    }

    private static func replacingPath(_ url: URL, with newPath: String) -> URL? {
        guard var comps = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        comps.path = newPath
        return comps.url
    }

    private static func deduplicate(_ urls: [URL]) -> [URL] {
        var seen = Set<String>()
        var result: [URL] = []
        for u in urls {
            if seen.insert(u.absoluteString).inserted {
                result.append(u)
            }
        }
        return result
    }
}
