import Foundation

/// Safe cross-filesystem filename sanitization preserving CJK characters.
public enum FileNamer {
    public static func sanitize(_ name: String, maxBytes: Int = 120) -> String {
        let stripped = name.unicodeScalars.filter { scalar in
            if scalar == "/" || scalar == ":" || scalar == "\0" { return false }
            if CharacterSet.controlCharacters.contains(scalar) { return false }
            return true
        }
        var cleaned = String(String.UnicodeScalarView(stripped))
            .trimmingCharacters(in: .whitespacesAndNewlines)

        while cleaned.hasPrefix(".") {
            cleaned.removeFirst()
        }
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)

        if cleaned.isEmpty {
            return "Untitled"
        }

        if maxBytes > 0, cleaned.utf8.count > maxBytes {
            var truncated = ""
            var usedBytes = 0
            for ch in cleaned {
                let len = String(ch).utf8.count
                if usedBytes + len > maxBytes { break }
                truncated.append(ch)
                usedBytes += len
            }
            cleaned = truncated.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return cleaned.isEmpty ? "Untitled" : cleaned
    }
}
