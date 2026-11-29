import Foundation

public struct PasteboardSnapshot: Sendable, Equatable {
    public let fileURLs: [URL]
    public let html: String?
    public let webURL: URL?
    public let hasFilePromises: Bool
    public let hasRawImageData: Bool
    public let pageTitle: String?

    public init(
        fileURLs: [URL] = [],
        html: String? = nil,
        webURL: URL? = nil,
        hasFilePromises: Bool = false,
        hasRawImageData: Bool = false,
        pageTitle: String? = nil
    ) {
        self.fileURLs = fileURLs
        self.html = html
        self.webURL = webURL
        self.hasFilePromises = hasFilePromises
        self.hasRawImageData = hasRawImageData
        self.pageTitle = pageTitle
    }
}

public enum DropAction: Sendable, Equatable {
    case importFiles([URL])
    case collectImage(url: URL, srcset: String?, alt: String, linkURL: URL?)
    case receiveFilePromises
    case importImageData
    case addLink(URL)
}

/// Pure drop resolver implementing INSPOT's 7-step pasteboard priority.
public enum WebDropResolver {
    public static func resolve(_ snapshot: PasteboardSnapshot) -> [DropAction] {
        // 1. Local file URLs
        if !snapshot.fileURLs.isEmpty {
            return [.importFiles(snapshot.fileURLs)]
        }

        // 2. HTML containing <img>
        if let html = snapshot.html, !html.isEmpty {
            let extracted = HTMLImageExtractor.images(fromHTML: html, baseURL: snapshot.webURL)
            if let first = extracted.first {
                // If the enclosing link or webURL is a video page (e.g. dragging a YouTube card thumbnail)
                let link = first.linkURL ?? snapshot.webURL
                return [.collectImage(
                    url: first.url,
                    srcset: first.srcset,
                    alt: first.alt,
                    linkURL: link
                )]
            }
        }

        // 3. public.url that looks like an image
        if let url = snapshot.webURL, MediaSite.isLikelyImageURL(url) {
            return [.collectImage(url: url, srcset: nil, alt: snapshot.pageTitle ?? "", linkURL: nil)]
        }


        // 5. File promises
        if snapshot.hasFilePromises {
            return [.receiveFilePromises]
        }

        // 6. Raw TIFF / PNG image data
        if snapshot.hasRawImageData {
            return [.importImageData]
        }

        // 7. Any other http/https URL -> link asset
        if let url = snapshot.webURL,
           let scheme = url.scheme?.lowercased(),
           (scheme == "http" || scheme == "https"),
           url.host() != nil {
            return [.addLink(url)]
        }

        return []
    }
}
