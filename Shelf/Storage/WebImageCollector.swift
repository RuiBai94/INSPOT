import Foundation
import ImageIO
import InspoCore
import UniformTypeIdentifiers

struct DownloadedWebImage: Sendable {
    let tempFileURL: URL
    let finalMediaURL: URL
    let suggestedName: String
}

/// Downloads web images using `SrcsetParser` + `ImageURLUpgrader` candidates with proper browser headers.
enum WebImageCollector {
    enum CollectError: LocalizedError {
        case unsupportedURL
        case notAnImage
        case downloadFailed(String)

        var errorDescription: String? {
            switch self {
            case .unsupportedURL: "That image address is not supported."
            case .notAnImage: "The server did not return a valid image."
            case .downloadFailed(let detail): "Image download failed: \(detail)"
            }
        }
    }

    private static let chromeUA =
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36"

    static func download(
        imageURL: URL,
        srcset: String? = nil,
        alt: String? = nil,
        pageURL: URL? = nil,
        title: String? = nil
    ) async throws -> DownloadedWebImage {
        let baseName = chooseName(alt: alt, title: title, fallbackURL: imageURL)

        // Handle inline data: URLs directly.
        if imageURL.scheme?.lowercased() == "data" {
            let (data, type) = try decodeDataURL(imageURL)
            guard let resolved = resolvedImageType(fromResponse: type, data: data, sourceURL: imageURL) else {
                throw CollectError.notAnImage
            }
            let temp = try writeTempFile(data: data, ext: resolved.preferredFilenameExtension ?? "png")
            return DownloadedWebImage(tempFileURL: temp, finalMediaURL: imageURL, suggestedName: baseName)
        }

        let primaryURL = srcset.flatMap { SrcsetParser.best(srcset: $0, base: pageURL) } ?? imageURL
        var candidates = ImageURLUpgrader.candidates(for: primaryURL)
        if !candidates.contains(imageURL) {
            candidates.append(imageURL)
        }

        var lastError: Error = CollectError.notAnImage

        for candidate in candidates {
            guard let scheme = candidate.scheme?.lowercased(),
                  scheme == "http" || scheme == "https"
            else { continue }

            var request = URLRequest(url: candidate)
            request.timeoutInterval = 30
            request.setValue(chromeUA, forHTTPHeaderField: "User-Agent")
            request.setValue("image/png,image/jpeg,image/gif,image/webp,image/*;q=0.8", forHTTPHeaderField: "Accept")
            if let pageURL {
                request.setValue(pageURL.absoluteString, forHTTPHeaderField: "Referer")
            }

            do {
                let (data, response) = try await URLSession.shared.data(for: request)
                guard let http = response as? HTTPURLResponse,
                      (200...299).contains(http.statusCode),
                      !data.isEmpty
                else {
                    lastError = CollectError.downloadFailed("HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)")
                    continue
                }

                let mime = http.value(forHTTPHeaderField: "Content-Type")?
                    .components(separatedBy: ";").first?
                    .trimmingCharacters(in: .whitespaces)
                let mimeType = mime.flatMap { UTType(mimeType: $0) }

                guard let type = resolvedImageType(fromResponse: mimeType, data: data, sourceURL: candidate) else {
                    lastError = CollectError.notAnImage
                    continue
                }

                let ext = preferredExtension(for: type, sourceURL: candidate)
                let temp = try writeTempFile(data: data, ext: ext)
                let finalURL = http.url ?? candidate
                return DownloadedWebImage(
                    tempFileURL: temp,
                    finalMediaURL: finalURL,
                    suggestedName: baseName
                )
            } catch {
                lastError = error
                continue
            }
        }

        throw lastError
    }

    // MARK: - Helpers

    private static func writeTempFile(data: Data, ext: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appending(path: "inspo-webimg", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appending(path: "\(UUID().uuidString).\(ext)", directoryHint: .notDirectory)
        try data.write(to: file, options: .atomic)
        return file
    }

    private static func decodeDataURL(_ url: URL) throws -> (Data, UTType?) {
        let string = url.absoluteString
        guard let comma = string.firstIndex(of: ",") else { throw CollectError.unsupportedURL }

        let header = string[string.index(string.startIndex, offsetBy: 5)..<comma]
        let body = String(string[string.index(after: comma)...])

        let mime = header.components(separatedBy: ";").first ?? ""
        let type = mime.isEmpty ? nil : UTType(mimeType: mime)

        if header.contains("base64") {
            guard let data = Data(base64Encoded: body) else { throw CollectError.unsupportedURL }
            return (data, type)
        }
        guard let decoded = body.removingPercentEncoding,
              let data = decoded.data(using: .utf8)
        else { throw CollectError.unsupportedURL }
        return (data, type)
    }

    private static func resolvedImageType(fromResponse: UTType?, data: Data, sourceURL: URL) -> UTType? {
        if let fromResponse, fromResponse.conforms(to: .image) {
            return fromResponse
        }
        // Sniff actual bytes with ImageIO (handles servers returning application/octet-stream or missing MIME).
        if let source = CGImageSourceCreateWithData(data as CFData, nil),
           let typeID = CGImageSourceGetType(source) as String?,
           let sniffed = UTType(typeID),
           sniffed.conforms(to: .image) {
            return sniffed
        }
        // Check SVG text payload.
        if let prefix = String(data: data.prefix(256), encoding: .utf8)?.lowercased(),
           prefix.contains("<svg") {
            return .svg
        }
        let ext = sourceURL.pathExtension.lowercased()
        if !ext.isEmpty, let byExt = UTType(filenameExtension: ext), byExt.conforms(to: .image) {
            return byExt
        }
        return nil
    }

    private static func preferredExtension(for type: UTType, sourceURL: URL) -> String {
        if type == .jpeg { return "jpg" }
        if type == .png { return "png" }
        if type == .gif { return "gif" }
        if type == .webP { return "webp" }
        if type == .svg { return "svg" }
        if let pref = type.preferredFilenameExtension { return pref }
        let ext = sourceURL.pathExtension.lowercased()
        return ext.isEmpty ? "png" : ext
    }

    private static func chooseName(alt: String?, title: String?, fallbackURL: URL) -> String {
        if let alt {
            let trimmed = alt.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return String(trimmed.prefix(80))
            }
        }
        if let title {
            let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return String(trimmed.prefix(80))
            }
        }
        let base = fallbackURL.deletingPathExtension().lastPathComponent
            .removingPercentEncoding?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if base.isEmpty || fallbackURL.scheme == "data" || base.count > 60 {
            let stamp = Date().formatted(.dateTime.year().month().day().hour().minute().second())
            return "Web Image \(stamp)"
        }
        return base
    }
}
