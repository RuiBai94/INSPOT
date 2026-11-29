import AppKit
import Foundation
import InspoCore
import SwiftData

struct CollectionDTO: Codable, Sendable {
    let id: String
    let name: String
    let parentId: String?
    let depth: Int
}

struct CollectImageResult: Codable, Sendable {
    let ok: Bool
    let duplicate: Bool
    let assetId: String?
    let collection: String?
    let error: String?
}

struct AssetDTO: Codable, Sendable {
    let id: String
    let name: String
    let kind: String
    let collection: String?
    let path: String
    let sourceUrl: String
    let mediaUrl: String
    let width: Int
    let height: Int
    let durationSeconds: Double
}


/// App-level capture coordinator independent of any window lifecycle.
/// Used by `LocalAPIServer`, URL scheme (`inspo://`), window drops, menu bar, and UI views.
@MainActor
final class CaptureService {
    static let shared = CaptureService()

    weak var appState: AppState?

    private var context: ModelContext { Store.container.mainContext }
    private var actions: LibraryActions { LibraryActions(context: context, app: appState ?? AppState()) }

    private init() {}

    func showToast(_ message: String) {
        appState?.showToast(message)
    }

    // MARK: - Collections

    func collections() -> [CollectionDTO] {
        let all = (try? context.fetch(FetchDescriptor<ShelfCategory>())) ?? []
        let sorted = all.sorted { lhs, rhs in
            if lhs.sortIndex != rhs.sortIndex { return lhs.sortIndex < rhs.sortIndex }
            return lhs.createdAt < rhs.createdAt
        }

        let childrenMap = Dictionary(grouping: sorted, by: { $0.parent?.id })
        var result: [CollectionDTO] = []
        var visited = Set<UUID>()

        func walk(parentID: UUID?, depth: Int) {
            for cat in childrenMap[parentID] ?? [] {
                guard visited.insert(cat.id).inserted else { continue }
                result.append(CollectionDTO(
                    id: cat.id.uuidString,
                    name: cat.name,
                    parentId: cat.parent?.id.uuidString,
                    depth: depth
                ))
                walk(parentID: cat.id, depth: depth + 1)
            }
        }
        walk(parentID: nil, depth: 0)

        // Include any orphans if a cycle ever occurred.
        for cat in sorted where !visited.contains(cat.id) {
            result.append(CollectionDTO(
                id: cat.id.uuidString,
                name: cat.name,
                parentId: cat.parent?.id.uuidString,
                depth: 0
            ))
        }
        return result
    }

    func category(for id: UUID?) -> ShelfCategory? {
        guard let id else { return nil }
        let all = (try? context.fetch(FetchDescriptor<ShelfCategory>())) ?? []
        return all.first { $0.id == id }
    }

    // MARK: - Web Image Capture

    func collectImage(
        imageURL: URL,
        srcset: String? = nil,
        alt: String? = nil,
        pageURL: URL? = nil,
        linkURL: URL? = nil,
        title: String? = nil,
        collectionID: UUID? = nil
    ) async -> CollectImageResult {
        // Check duplicates before downloading by checking upgraded candidates and original URL.
        let primaryURL = srcset.flatMap { SrcsetParser.best(srcset: $0, base: pageURL) } ?? imageURL
        let candidateStrings = Set(ImageURLUpgrader.candidates(for: primaryURL).map(\.absoluteString) + [imageURL.absoluteString])

        let existingAssets = (try? context.fetch(FetchDescriptor<Asset>())) ?? []
        if let existing = existingAssets.first(where: { !$0.isTrashed && !$0.mediaURLString.isEmpty && candidateStrings.contains($0.mediaURLString) }) {
            let colName = existing.category?.name
            showToast(duplicateToast(collectionName: colName))
            return CollectImageResult(
                ok: true,
                duplicate: true,
                assetId: existing.id.uuidString,
                collection: colName,
                error: nil
            )
        }

        do {
            let downloaded = try await WebImageCollector.download(
                imageURL: imageURL,
                srcset: srcset,
                alt: alt,
                pageURL: pageURL,
                title: title
            )

            // Re-check duplicate against final resolved mediaURL (e.g. after redirects).
            let postDownloadAssets = (try? context.fetch(FetchDescriptor<Asset>())) ?? []
            if let existing = postDownloadAssets.first(where: { !$0.isTrashed && $0.mediaURLString == downloaded.finalMediaURL.absoluteString }) {
                try? FileManager.default.removeItem(at: downloaded.tempFileURL)
                let colName = existing.category?.name
                showToast(duplicateToast(collectionName: colName))
                return CollectImageResult(
                    ok: true,
                    duplicate: true,
                    assetId: existing.id.uuidString,
                    collection: colName,
                    error: nil
                )
            }

            let ingested = try LibraryStorage.ingest(
                downloaded.tempFileURL,
                mode: .move,
                preferredName: downloaded.suggestedName
            )

            let destCategory = category(for: collectionID)
            let chosenSourceURL = chooseSourceURL(linkURL: linkURL, pageURL: pageURL)
            let site = MediaSite.detect(pageURL ?? linkURL ?? downloaded.finalMediaURL)
            let tags = site == .other ? [] : [site.displayName]

            guard let asset = await actions.importIngestedFile(
                ingested,
                into: destCategory,
                preferredName: downloaded.suggestedName,
                sourceURL: chosenSourceURL?.absoluteString ?? "",
                mediaURL: downloaded.finalMediaURL.absoluteString,
                platform: site.rawValue,
                tags: tags
            ) else {
                LibraryStorage.trash(originalPath: ingested.path)
                return CollectImageResult(
                    ok: false,
                    duplicate: false,
                    assetId: nil,
                    collection: nil,
                    error: "Downloaded file could not be imported."
                )
            }

            appState?.selectedAssetIDs = [asset.id]
            let colName = destCategory?.name
            showToast(collectedToast(collectionName: colName))

            return CollectImageResult(
                ok: true,
                duplicate: false,
                assetId: asset.id.uuidString,
                collection: colName,
                error: nil
            )
        } catch {
            showToast("Image capture failed")
            return CollectImageResult(
                ok: false,
                duplicate: false,
                assetId: nil,
                collection: nil,
                error: error.localizedDescription
            )
        }
    }


    // MARK: - Queries (for Local API & E2E)

    func recentAssets(limit: Int = 50) -> [AssetDTO] {
        var descriptor = FetchDescriptor<Asset>(sortBy: [SortDescriptor(\.addedAt, order: .reverse)])
        descriptor.fetchLimit = max(1, min(500, limit))
        let list = ((try? context.fetch(descriptor)) ?? []).filter { !$0.isTrashed }
        return list.map { asset in
            AssetDTO(
                id: asset.id.uuidString,
                name: asset.name,
                kind: asset.kind.rawValue,
                collection: asset.category?.name,
                path: asset.originalPath,
                sourceUrl: asset.sourceURLString.isEmpty ? asset.linkURLString : asset.sourceURLString,
                mediaUrl: asset.mediaURLString,
                width: asset.pixelWidth,
                height: asset.pixelHeight,
                durationSeconds: asset.durationSeconds
            )
        }
    }


    /// Debug-only batch file import used by performance benchmarks.
    func importLocalPaths(_ paths: [String], collectionID: UUID? = nil) async -> Int {
        let urls = paths.map { URL(fileURLWithPath: $0) }
        let dest = category(for: collectionID)
        let created = await actions.importFiles(urls, into: dest)
        return created.count
    }

    // MARK: - URL Scheme (`inspo://add?...` and `inspo://download?...`)

    func handleURLScheme(_ url: URL) {
        guard url.scheme?.lowercased() == "inspo",
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        else { return }

        func param(_ name: String) -> String? {
            items.first(where: { $0.name == name })?.value
        }

        let collectionID = param("collection").flatMap(UUID.init(uuidString:))

        switch url.host()?.lowercased() {
        case "add":
            guard let imageString = param("url"),
                  let imageURL = URL(string: imageString)
            else { return }
            let pageURL = param("page").flatMap(URL.init(string:))
            let linkURL = param("link").flatMap(URL.init(string:))
            let title = param("title")
            let alt = param("alt")
            let srcset = param("srcset")
            Task {
                _ = await collectImage(
                    imageURL: imageURL,
                    srcset: srcset,
                    alt: alt,
                    pageURL: pageURL,
                    linkURL: linkURL,
                    title: title,
                    collectionID: collectionID
                )
            }
        case "site":
            guard let raw = param("url"), !raw.isEmpty else { return }
            _ = collectSite(
                urlString: raw,
                title: param("title"),
                subtitle: param("subtitle"),
                categoryTag: param("category"),
                screenshotDataURL: nil
            )
        default:
            break
        }
    }

    // MARK: - Inspiration Site Collection

    struct CollectSiteResult: Encodable {
        let ok: Bool
        let duplicate: Bool
        let siteId: String?
        let error: String?
    }

    /// Saves a webpage directly into 「灵感站」 (Inspiration Sites), deduplicating by normalized URL
    /// and saving any live Chrome viewport screenshot immediately as the card cover.
    func collectSite(
        urlString rawURL: String,
        title: String? = nil,
        subtitle: String? = nil,
        categoryTag: String? = nil,
        screenshotDataURL: String? = nil
    ) -> CollectSiteResult {
        var cleanURL = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanURL.isEmpty else {
            return CollectSiteResult(ok: false, duplicate: false, siteId: nil, error: "Empty URL")
        }
        if !cleanURL.lowercased().hasPrefix("http://") && !cleanURL.lowercased().hasPrefix("https://") {
            cleanURL = "https://" + cleanURL
        }
        guard let parsed = URL(string: cleanURL), parsed.host() != nil else {
            return CollectSiteResult(ok: false, duplicate: false, siteId: nil, error: "Invalid URL")
        }

        let normalized = normalizeSiteURL(cleanURL)
        let existing = (try? context.fetch(FetchDescriptor<InspirationSite>())) ?? []
        if let found = existing.first(where: { normalizeSiteURL($0.urlString) == normalized }) {
            let wasTrashed = found.isTrashed
            // Restore if previously trashed and bump timestamp to top so it surfaces at position #1.
            found.trashedAt = nil
            found.addedAt = Date()
            if let dataURL = screenshotDataURL, let img = decodeImageDataURL(dataURL),
               SiteSnapshotService.shared.saveCustomSnapshot(img, for: found.id) {
                found.snapshotRevision += 1
            }
            try? context.save()
            appState?.siteSortField = .dateAdded
            appState?.siteSortAscending = false
            appState?.selectedSiteID = found.id
            showToast(wasTrashed ? String(localized: "Saved to Inspiration Sites") : String(localized: "Website already in Inspiration Sites"))
            return CollectSiteResult(ok: true, duplicate: !wasTrashed, siteId: found.id.uuidString, error: nil)
        }

        let hostTitle = parsed.host()?.replacingOccurrences(of: "www.", with: "") ?? cleanURL
        let trimmedTitle = (title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTitle = trimmedTitle.isEmpty ? hostTitle : trimmedTitle
        let cleanSubtitle = (subtitle ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanCat = (categoryTag ?? "").trimmingCharacters(in: .whitespacesAndNewlines)

        let site = InspirationSite(
            title: cleanTitle,
            urlString: cleanURL,
            subtitle: cleanSubtitle,
            categoryTag: cleanCat.isEmpty ? "审美积累" : cleanCat
        )
        site.addedAt = Date()
        context.insert(site)

        var hasSnapshot = false
        if let dataURL = screenshotDataURL, let img = decodeImageDataURL(dataURL),
           SiteSnapshotService.shared.saveCustomSnapshot(img, for: site.id) {
            site.snapshotRevision += 1
            hasSnapshot = true
        }
        try? context.save()

        appState?.siteSortField = .dateAdded
        appState?.siteSortAscending = false
        appState?.selectedSiteID = site.id

        if !hasSnapshot {
            Task { @MainActor in
                _ = await SiteSnapshotService.shared.captureIfNeeded(for: site, force: true)
            }
        }

        showToast(String(localized: "Saved to Inspiration Sites"))
        return CollectSiteResult(ok: true, duplicate: false, siteId: site.id.uuidString, error: nil)
    }

    private func normalizeSiteURL(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if s.hasPrefix("http://") { s = "https://" + s.dropFirst(7) }
        if s.hasPrefix("https://www.") { s = "https://" + s.dropFirst(12) }
        while s.hasSuffix("/") { s.removeLast() }
        return s
    }

    private func decodeImageDataURL(_ dataURL: String) -> NSImage? {
        guard let comma = dataURL.firstIndex(of: ",") else { return nil }
        let base64 = String(dataURL[dataURL.index(after: comma)...])
        guard let data = Data(base64Encoded: base64, options: .ignoreUnknownCharacters) else { return nil }
        return NSImage(data: data)
    }

    // MARK: - Helpers

    private func chooseSourceURL(linkURL: URL?, pageURL: URL?) -> URL? {
        if let linkURL,
           let scheme = linkURL.scheme?.lowercased(),
           (scheme == "http" || scheme == "https") {
            return linkURL
        }
        return pageURL
    }

    private func collectedToast(collectionName: String?) -> String {
        if let collectionName, !collectionName.isEmpty {
            return String(localized: "Collected into \"\(collectionName)\"")
        }
        return String(localized: "Collected into INSPOT")
    }

    private func duplicateToast(collectionName: String?) -> String {
        if let collectionName, !collectionName.isEmpty {
            return String(localized: "Already in \"\(collectionName)\"")
        }
        return String(localized: "Already in library")
    }
}
