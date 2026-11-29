import Foundation

public struct EagleFolder: Sendable, Equatable {
    public let id: String
    public let name: String
    public let children: [EagleFolder]

    public init(id: String, name: String, children: [EagleFolder] = []) {
        self.id = id
        self.name = name
        self.children = children
    }
}

public struct EagleItem: Sendable, Equatable {
    public let id: String
    public let name: String
    public let ext: String
    public let tags: [String]
    public let folders: [String]
    public let url: String
    public let annotation: String
    public let star: Int
    public let width: Int
    public let height: Int
    public let dominantColors: [String]
    public let isDeleted: Bool
    public let fileURL: URL?

    public init(
        id: String,
        name: String,
        ext: String,
        tags: [String],
        folders: [String],
        url: String,
        annotation: String,
        star: Int,
        width: Int,
        height: Int,
        dominantColors: [String],
        isDeleted: Bool,
        fileURL: URL?
    ) {
        self.id = id
        self.name = name
        self.ext = ext
        self.tags = tags
        self.folders = folders
        self.url = url
        self.annotation = annotation
        self.star = star
        self.width = width
        self.height = height
        self.dominantColors = dominantColors
        self.isDeleted = isDeleted
        self.fileURL = fileURL
    }
}

public struct ParsedEagleLibrary: Sendable, Equatable {
    public let folders: [EagleFolder]
    public let items: [EagleItem]

    public init(folders: [EagleFolder], items: [EagleItem]) {
        self.folders = folders
        self.items = items
    }
}

/// Parses Eagle `.library` bundles (root `metadata.json` + `images/*.info/metadata.json`).
public enum EagleLibrary {
    public enum ParseError: LocalizedError {
        case invalidLibraryDirectory

        public var errorDescription: String? {
            switch self {
            case .invalidLibraryDirectory:
                "Selected folder is not a valid Eagle library."
            }
        }
    }

    public static func parse(at libraryURL: URL) throws -> ParsedEagleLibrary {
        let fm = FileManager.default
        let rootMetaURL = libraryURL.appending(path: "metadata.json", directoryHint: .notDirectory)
        let imagesDir = libraryURL.appending(path: "images", directoryHint: .isDirectory)

        guard fm.fileExists(atPath: rootMetaURL.path) || fm.fileExists(atPath: imagesDir.path) else {
            throw ParseError.invalidLibraryDirectory
        }

        var folders: [EagleFolder] = []
        if let rootData = try? Data(contentsOf: rootMetaURL),
           let rootMeta = try? JSONDecoder().decode(RawRootMetadata.self, from: rootData) {
            folders = (rootMeta.folders ?? []).compactMap { $0.toModel() }
        }

        var items: [EagleItem] = []
        if let infoDirs = try? fm.contentsOfDirectory(
            at: imagesDir,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) {
            let sorted = infoDirs
                .filter { $0.pathExtension.lowercased() == "info" }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }

            for dir in sorted {
                let metaURL = dir.appending(path: "metadata.json", directoryHint: .notDirectory)
                guard let data = try? Data(contentsOf: metaURL),
                      let raw = try? JSONDecoder().decode(RawItemMetadata.self, from: data)
                else { continue }

                let itemID = raw.id ?? dir.deletingPathExtension().lastPathComponent
                let ext = raw.ext ?? ""
                let fileURL = resolveItemFile(in: dir, expectedExt: ext)
                let colors: [String] = (raw.palettes ?? []).compactMap { entry in
                    guard let rgb = entry.color, rgb.count >= 3 else { return nil }
                    let r = max(0, min(255, rgb[0]))
                    let g = max(0, min(255, rgb[1]))
                    let b = max(0, min(255, rgb[2]))
                    return String(format: "#%02X%02X%02X", r, g, b)
                }

                items.append(EagleItem(
                    id: itemID,
                    name: raw.name ?? fileURL?.deletingPathExtension().lastPathComponent ?? itemID,
                    ext: ext,
                    tags: raw.tags ?? [],
                    folders: raw.folders ?? [],
                    url: raw.url ?? "",
                    annotation: raw.annotation ?? "",
                    star: raw.star ?? 0,
                    width: raw.width ?? 0,
                    height: raw.height ?? 0,
                    dominantColors: Array(colors.prefix(5)),
                    isDeleted: raw.isDeleted ?? false,
                    fileURL: fileURL
                ))
            }
        }

        return ParsedEagleLibrary(folders: folders, items: items)
    }

    private static func resolveItemFile(in infoDir: URL, expectedExt: String) -> URL? {
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: infoDir,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return nil }

        let candidates = entries.filter { url in
            let name = url.lastPathComponent
            if name == "metadata.json" { return false }
            if name.lowercased().hasSuffix("_thumbnail.png") { return false }
            return true
        }

        if !expectedExt.isEmpty {
            let targetExt = expectedExt.lowercased()
            if let exact = candidates.first(where: { $0.pathExtension.lowercased() == targetExt }) {
                return exact
            }
        }
        return candidates.first
    }

    private struct RawRootMetadata: Decodable {
        let folders: [RawFolder]?
    }

    private struct RawFolder: Decodable {
        let id: String?
        let name: String?
        let children: [RawFolder]?

        func toModel() -> EagleFolder? {
            guard let id, !id.isEmpty else { return nil }
            let kids = (children ?? []).compactMap { $0.toModel() }
            return EagleFolder(id: id, name: name ?? "Untitled", children: kids)
        }
    }

    private struct RawPalette: Decodable {
        let color: [Int]?
        let ratio: Double?
    }

    private struct RawItemMetadata: Decodable {
        let id: String?
        let name: String?
        let ext: String?
        let tags: [String]?
        let folders: [String]?
        let url: String?
        let annotation: String?
        let star: Int?
        let width: Int?
        let height: Int?
        let palettes: [RawPalette]?
        let isDeleted: Bool?
    }
}
