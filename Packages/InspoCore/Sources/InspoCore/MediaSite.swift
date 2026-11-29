import Foundation

/// Recognizes supported media and design platforms.
public enum MediaSite: String, Sendable, Equatable, CaseIterable, Codable {
    case pinterest
    case behance
    case dribbble
    case unsplash
    case other

    public var displayName: String {
        switch self {
        case .pinterest: "Pinterest"
        case .behance: "Behance"
        case .dribbble: "Dribbble"
        case .unsplash: "Unsplash"
        case .other: "Web"
        }
    }

    public var symbolName: String {
        switch self {
        case .pinterest: "pin.fill"
        case .behance: "paintbrush.pointed.fill"
        case .dribbble: "basketball.fill"
        case .unsplash: "camera.fill"
        case .other: "globe"
        }
    }

    public static func detect(_ url: URL) -> MediaSite {
        guard let host = url.host()?.lowercased() else { return .other }

        if host == "pin.it" || host == "i.pinimg.com" || host.hasSuffix(".pinimg.com") || isPinterestHost(host) {
            return .pinterest
        }
        if host == "behance.net" || host.hasSuffix(".behance.net") {
            return .behance
        }
        if host == "dribbble.com" || host.hasSuffix(".dribbble.com") {
            return .dribbble
        }
        if host == "unsplash.com" || host.hasSuffix(".unsplash.com") {
            return .unsplash
        }
        return .other
    }


    public static func isLikelyImageURL(_ url: URL) -> Bool {
        if url.scheme?.lowercased() == "data" {
            return url.absoluteString.lowercased().hasPrefix("data:image/")
        }
        let imageExtensions: Set<String> = [
            "jpg", "jpeg", "png", "gif", "webp", "heic", "heif", "avif", "svg", "bmp", "tif", "tiff", "ico"
        ]
        if imageExtensions.contains(url.pathExtension.lowercased()) {
            return true
        }
        guard let host = url.host()?.lowercased() else { return false }
        let imageCDNHosts = [
            "i.pinimg.com",
            "mir-s3-cdn-cf.behance.net",
            "cdn.dribbble.com",
            "pbs.twimg.com",
            "images.unsplash.com"
        ]
        return imageCDNHosts.contains(host)
    }

    private static func isPinterestHost(_ host: String) -> Bool {
        // Matches pinterest.com, www.pinterest.jp, uk.pinterest.com, pinterest.co.uk, etc.
        let labels = host.split(separator: ".")
        guard labels.count >= 2 else { return false }
        return labels.contains("pinterest")
    }
}
