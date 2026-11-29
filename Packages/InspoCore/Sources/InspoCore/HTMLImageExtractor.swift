import Foundation

public struct ExtractedImage: Sendable, Equatable {
    public let url: URL
    public let alt: String
    public let linkURL: URL?
    public let srcset: String?

    public init(url: URL, alt: String = "", linkURL: URL? = nil, srcset: String? = nil) {
        self.url = url
        self.alt = alt
        self.linkURL = linkURL
        self.srcset = srcset
    }
}

/// Parses HTML `srcset` attributes and selects the highest-resolution candidate.
public enum SrcsetParser {
    public static func best(srcset: String, base: URL? = nil) -> URL? {
        let trimmed = srcset.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // Split on commas that separate entries (not commas embedded inside URLs like Cloudinary transforms).
        let entries = splitSrcsetEntries(trimmed)
        var bestURL: URL?
        var bestScore: Double = -1

        for entry in entries {
            let parts = entry.split(whereSeparator: { $0.isWhitespace })
            guard let rawURL = parts.first else { continue }
            let urlString = decodeHTMLEntities(String(rawURL))
            guard let resolved = resolveURL(urlString, base: base) else { continue }

            let score: Double
            if parts.count >= 2 {
                let descriptor = String(parts[1]).lowercased()
                if descriptor.hasSuffix("w"), let w = Double(descriptor.dropLast()) {
                    // Prefer width descriptors on a larger scale than small x multipliers.
                    score = w
                } else if descriptor.hasSuffix("x"), let x = Double(descriptor.dropLast()) {
                    score = x * 1000.0
                } else {
                    score = 1.0
                }
            } else {
                score = 1.0
            }

            if score > bestScore {
                bestScore = score
                bestURL = resolved
            }
        }
        return bestURL
    }

    private static func splitSrcsetEntries(_ input: String) -> [String] {
        // Match: URL (non-whitespace, may contain commas) + optional whitespace + optional descriptor + comma/end.
        // We scan token by token so URLs containing commas like `/w_800,q_auto/img.jpg 800w, ...` stay intact.
        var entries: [String] = []
        var current = ""
        let chars = Array(input)
        var i = 0

        while i < chars.count {
            let ch = chars[i]
            if ch == "," {
                let candidate = current.trimmingCharacters(in: .whitespacesAndNewlines)
                // If current has whitespace (meaning URL + descriptor) OR next non-space looks like a new entry
                // and current does not end inside a path segment, treat comma as separator.
                let hasSpace = candidate.contains(where: { $0.isWhitespace })
                let nextIsSpace = (i + 1 < chars.count) && chars[i + 1].isWhitespace
                if !candidate.isEmpty && (hasSpace || nextIsSpace) {
                    entries.append(candidate)
                    current = ""
                    i += 1
                    continue
                }
            }
            current.append(ch)
            i += 1
        }
        let tail = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tail.isEmpty {
            entries.append(tail)
        }
        return entries
    }

    static func resolveURL(_ raw: String, base: URL?) -> URL? {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        if cleaned.hasPrefix("//") {
            let scheme = base?.scheme ?? "https"
            return URL(string: "\(scheme):\(cleaned)")
        }
        if let base {
            return URL(string: cleaned, relativeTo: base)?.absoluteURL
        }
        return URL(string: cleaned)
    }

    static func decodeHTMLEntities(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
    }
}

/// Lightweight HTML parser extracting `<img>` tags and enclosing `<a href>` links without WebKit.
public enum HTMLImageExtractor {
    public static func images(fromHTML html: String, baseURL: URL? = nil) -> [ExtractedImage] {
        guard !html.isEmpty else { return [] }

        // Tokenize relevant tags in document order: <a ...>, </a>, <img ...>
        let tagPattern = #"<(/?)(a|img)\b([^>]*)>"#
        guard let regex = try? NSRegularExpression(pattern: tagPattern, options: [.caseInsensitive, .dotMatchesLineSeparators]) else {
            return []
        }

        let nsHTML = html as NSString
        let matches = regex.matches(in: html, range: NSRange(location: 0, length: nsHTML.length))

        var linkStack: [URL?] = []
        var results: [ExtractedImage] = []

        for match in matches {
            let isClosing = nsHTML.substring(with: match.range(at: 1)) == "/"
            let tagName = nsHTML.substring(with: match.range(at: 2)).lowercased()
            let attrString = nsHTML.substring(with: match.range(at: 3))

            if tagName == "a" {
                if isClosing {
                    if !linkStack.isEmpty { linkStack.removeLast() }
                } else {
                    let attrs = parseAttributes(attrString)
                    let href = attrs["href"].flatMap { SrcsetParser.resolveURL($0, base: baseURL) }
                    linkStack.append(href)
                }
            } else if tagName == "img", !isClosing {
                let attrs = parseAttributes(attrString)
                let srcset = attrs["srcset"]
                let alt = attrs["alt"] ?? ""
                let bestFromSrcset = srcset.flatMap { SrcsetParser.best(srcset: $0, base: baseURL) }
                let fromSrc = (attrs["src"] ?? attrs["data-src"]).flatMap {
                    SrcsetParser.resolveURL($0, base: baseURL)
                }
                guard let imageURL = bestFromSrcset ?? fromSrc else { continue }
                let enclosingLink = linkStack.last(where: { $0 != nil }) ?? nil
                results.append(ExtractedImage(
                    url: imageURL,
                    alt: alt,
                    linkURL: enclosingLink,
                    srcset: srcset
                ))
            }
        }
        return results
    }

    private static func parseAttributes(_ raw: String) -> [String: String] {
        let pattern = #"([a-zA-Z0-9_-]+)\s*=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>`]+))"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else {
            return [:]
        }
        let ns = raw as NSString
        let matches = regex.matches(in: raw, range: NSRange(location: 0, length: ns.length))
        var dict: [String: String] = [:]
        for m in matches {
            let key = ns.substring(with: m.range(at: 1)).lowercased()
            let valRange: NSRange
            if m.range(at: 2).location != NSNotFound {
                valRange = m.range(at: 2)
            } else if m.range(at: 3).location != NSNotFound {
                valRange = m.range(at: 3)
            } else {
                valRange = m.range(at: 4)
            }
            let val = SrcsetParser.decodeHTMLEntities(ns.substring(with: valRange))
            dict[key] = val
        }
        return dict
    }
}
