import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import InspoCore
import SwiftData
import UniformTypeIdentifiers
import Vision

struct AgentServiceError: Error, Sendable {
    let status: String
    let body: AgentErrorBody

    init(status: String, code: String, message: String, hint: String? = nil) {
        self.status = status
        self.body = AgentErrorBody(code: code, message: message, hint: hint)
    }
}

/// Thread-safe in-memory cache of Apple Vision image feature prints for fast local similarity search.
private actor VisualFeaturePrintCache {
    static let shared = VisualFeaturePrintCache()

    private var cache: [UUID: VNFeaturePrintObservation] = [:]
    private let maxEntries = 400

    func distance(
        sourceID: UUID,
        sourcePath: String,
        targetID: UUID,
        targetPath: String
    ) -> Float? {
        guard let sourceFP = loadFeaturePrint(for: sourceID, imagePath: sourcePath),
              let targetFP = loadFeaturePrint(for: targetID, imagePath: targetPath)
        else { return nil }
        var dist: Float = 0
        guard (try? sourceFP.computeDistance(&dist, to: targetFP)) != nil else { return nil }
        return dist
    }

    private func loadFeaturePrint(for assetID: UUID, imagePath: String) -> VNFeaturePrintObservation? {
        if let hit = cache[assetID] {
            return hit
        }
        let url = URL(fileURLWithPath: imagePath)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }

        let request = VNGenerateImageFeaturePrintRequest()
        let handler = VNImageRequestHandler(url: url, options: [:])
        do {
            try handler.perform([request])
            guard let obs = request.results?.first as? VNFeaturePrintObservation else { return nil }
            if cache.count >= maxEntries {
                cache.removeAll(keepingCapacity: true)
            }
            cache[assetID] = obs
            return obs
        } catch {
            return nil
        }
    }
}

/// Single-source-of-truth business logic backing the versioned `/api/v1/*` Agent Connect API.
/// Reuses `Store`, `CaptureService`, `AssetSearchEngine`, `LibraryActions`, `BookmarkStore`,
/// `ThumbnailCache`, `AVFoundation`, and Apple `Vision`.
@MainActor
final class AgentConnectService {
    static let shared = AgentConnectService()

    private let searchEngine = AssetSearchEngine()
    private let isoFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private var context: ModelContext { Store.container.mainContext }
    private var appState: AppState? { CaptureService.shared.appState }
    private var actions: LibraryActions { LibraryActions(context: context, app: appState ?? AppState()) }

    private init() {}

    // MARK: - Health

    func health() -> AgentHealthDTO {
        let allAssets = (try? context.fetch(FetchDescriptor<Asset>())) ?? []
        let activeAssets = allAssets.filter { !$0.isTrashed }
        let trashedCount = allAssets.count - activeAssets.count
        let folders = (try? context.fetch(FetchDescriptor<ShelfCategory>())) ?? []
        let smartFolders = (try? context.fetch(FetchDescriptor<SmartFolder>())) ?? []
        let sites = ((try? context.fetch(FetchDescriptor<InspirationSite>())) ?? []).filter { !$0.isTrashed }

        let images = activeAssets.filter { $0.kind == .image || $0.kind == .svg }.count
        let videos = activeAssets.filter { $0.kind == .video }.count
        let links = activeAssets.filter { $0.kind == .link }.count
        let other = max(0, activeAssets.count - images - videos - links)

        let fm = FileManager.default
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
        let cliPath = LibraryLocation.agentBinaryURL.path
        let ffmpegAvailable = Self.optionalSystemToolPath("ffmpeg") != nil
        let ffprobeAvailable = Self.optionalSystemToolPath("ffprobe") != nil

        return AgentHealthDTO(
            app: "INSPOT",
            appVersion: version,
            apiVersion: AgentProtocol.apiVersion,
            protocol: AgentProtocol.protocolName,
            running: true,
            pid: ProcessInfo.processInfo.processIdentifier,
            bindHost: AgentProtocol.defaultHost,
            port: LocalAPIServer.shared.port,
            libraryPath: LibraryLocation.rootURL.path,
            libraryExists: fm.fileExists(atPath: LibraryLocation.rootURL.path),
            storeExists: fm.fileExists(atPath: LibraryLocation.storeURL.path),
            permissions: AgentConnectConfig.shared.permissionsDTO(),
            stats: AgentLibraryStatsDTO(
                totalAssets: activeAssets.count,
                images: images,
                videos: videos,
                links: links,
                other: other,
                folders: folders.count,
                smartFolders: smartFolders.count,
                inspirationSites: sites.count,
                trashedAssets: trashedCount,
                selectedAssets: appState?.selectedAssetIDs.count ?? 0
            ),
            tools: AgentToolAvailabilityDTO(
                avFoundation: true,
                vision: true,
                ffmpegAvailable: ffmpegAvailable,
                ffprobeAvailable: ffprobeAvailable,
                cliInstalled: fm.isExecutableFile(atPath: cliPath),
                cliPath: cliPath
            )
        )
    }

    /// Optionally discovers Homebrew/system `ffmpeg` or `ffprobe` if installed on the user's Mac;
    /// native AVFoundation handles standard local videos without any external binaries.
    private static func optionalSystemToolPath(_ name: String) -> String? {
        let candidates = [
            "/opt/homebrew/bin/\(name)",
            "/usr/local/bin/\(name)",
            LibraryLocation.binDirectory.appending(path: name).path
        ]
        let fm = FileManager.default
        return candidates.first { fm.isExecutableFile(atPath: $0) }
    }

    // MARK: - Folders

    func listFolders(includeSmartFolders: Bool = true) -> AgentFoldersResponseDTO {
        let allCategories = (try? context.fetch(FetchDescriptor<ShelfCategory>())) ?? []
        let sorted = allCategories.sorted { lhs, rhs in
            if lhs.sortIndex != rhs.sortIndex { return lhs.sortIndex < rhs.sortIndex }
            return lhs.createdAt < rhs.createdAt
        }

        let childrenMap = Dictionary(grouping: sorted, by: { $0.parent?.id })
        let allAssets = (try? context.fetch(FetchDescriptor<Asset>())) ?? []
        let activeAssets = allAssets.filter { !$0.isTrashed && $0.kind != .project && $0.kind != .note && $0.kind != .palette }
        let sites = ((try? context.fetch(FetchDescriptor<InspirationSite>())) ?? []).filter { !$0.isTrashed }

        var folderDTOs: [AgentFolderDTO] = []
        var visited = Set<UUID>()

        func walk(parentID: UUID?, depth: Int, parentPath: String) {
            for cat in childrenMap[parentID] ?? [] {
                guard visited.insert(cat.id).inserted else { continue }
                let fullPath = parentPath.isEmpty ? cat.name : "\(parentPath) / \(cat.name)"
                let directCount = activeAssets.filter { $0.allCategoryIDs.contains(cat.id) }.count
                let descendantIDs = cat.selfAndDescendantIDs()
                let recursiveCount = activeAssets.filter { $0.belongsToAny(descendantIDs) }.count

                folderDTOs.append(AgentFolderDTO(
                    id: cat.id.uuidString,
                    name: cat.name,
                    parentId: cat.parent?.id.uuidString,
                    depth: depth,
                    path: fullPath,
                    itemCount: directCount,
                    recursiveItemCount: recursiveCount,
                    symbolName: cat.symbolName,
                    colorHex: cat.colorHex,
                    sortIndex: cat.sortIndex,
                    palette: cat.palette(limit: 6),
                    createdAt: isoFormatter.string(from: cat.createdAt)
                ))
                walk(parentID: cat.id, depth: depth + 1, parentPath: fullPath)
            }
        }
        walk(parentID: nil, depth: 0, parentPath: "")

        for cat in sorted where !visited.contains(cat.id) {
            let directCount = activeAssets.filter { $0.allCategoryIDs.contains(cat.id) }.count
            folderDTOs.append(AgentFolderDTO(
                id: cat.id.uuidString,
                name: cat.name,
                parentId: cat.parent?.id.uuidString,
                depth: 0,
                path: cat.name,
                itemCount: directCount,
                recursiveItemCount: directCount,
                symbolName: cat.symbolName,
                colorHex: cat.colorHex,
                sortIndex: cat.sortIndex,
                palette: cat.palette(limit: 6),
                createdAt: isoFormatter.string(from: cat.createdAt)
            ))
        }

        var smartDTOs: [AgentSmartFolderDTO] = []
        if includeSmartFolders {
            let smarts = ((try? context.fetch(FetchDescriptor<SmartFolder>())) ?? [])
                .sorted { $0.createdAt < $1.createdAt }
            smartDTOs = smarts.map { sf in
                let count = activeAssets.filter { sf.matches($0, engine: searchEngine) }.count
                return AgentSmartFolderDTO(
                    id: sf.id.uuidString,
                    name: sf.name,
                    symbolName: sf.symbolName,
                    colorHex: sf.colorHex,
                    matchCount: count,
                    keyword: sf.keyword,
                    kind: sf.kindRaw,
                    requiredTag: sf.requiredTag,
                    minRating: sf.minRating
                )
            }
        }

        let summary = AgentFoldersSummaryDTO(
            allItems: activeAssets.count,
            uncategorized: activeAssets.filter(\.isUncategorized).count,
            untagged: activeAssets.filter { $0.tags.isEmpty }.count,
            trash: allAssets.filter(\.isTrashed).count,
            inspirationSites: sites.count
        )

        return AgentFoldersResponseDTO(folders: folderDTOs, smartFolders: smartDTOs, summary: summary)
    }

    // MARK: - Search Assets

    func searchAssets(queryItems: [URLQueryItem]) -> AgentSearchResponseDTO {
        func param(_ names: String...) -> String? {
            for name in names {
                if let val = queryItems.first(where: { $0.name == name })?.value,
                   !val.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return val.trimmingCharacters(in: .whitespacesAndNewlines)
                }
            }
            return nil
        }

        let query = param("q", "query") ?? ""
        let kindRaw = (param("kind") ?? "all").lowercased()
        let folderParam = param("folderId", "folder")
        let includeSubfolders = parseBool(param("includeSubfolders"), default: true)
        let tagParam = param("tag", "tags")
        let colorParam = param("color")
        let platformParam = param("platform")
        let formatParam = param("format")
        let orientationRaw = (param("orientation") ?? "all").lowercased()
        let minRating = Int(param("minRating") ?? "0") ?? 0
        let sortRaw = (param("sort") ?? "dateAdded").lowercased()
        let orderRaw = (param("order") ?? "desc").lowercased()
        let includeTrashed = parseBool(param("includeTrashed"), default: false)
        let limit = max(1, min(200, Int(param("limit") ?? "30") ?? 30))
        let offset = max(0, Int(param("offset") ?? "0") ?? 0)

        let allCategories = (try? context.fetch(FetchDescriptor<ShelfCategory>())) ?? []
        let folderLookup = buildFolderRefMap(categories: allCategories)

        var allowedFolderIDs: Set<UUID>? = nil
        if let folderParam {
            if let cat = resolveCategory(identifier: folderParam, categories: allCategories, refs: folderLookup) {
                allowedFolderIDs = includeSubfolders ? cat.selfAndDescendantIDs() : [cat.id]
            } else {
                // Unknown folder filter -> empty result set rather than leaking all assets.
                return AgentSearchResponseDTO(query: query, total: 0, offset: offset, limit: limit, hasMore: false, items: [])
            }
        }

        let requiredTags: [String] = (tagParam ?? "")
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }

        let allAssets = (try? context.fetch(FetchDescriptor<Asset>())) ?? []
        let filtered = allAssets.filter { asset in
            if !includeTrashed && asset.isTrashed { return false }
            if asset.kind == .project || asset.kind == .note || asset.kind == .palette { return false }

            if !matchesKindFilter(asset, kindRaw: kindRaw) { return false }
            if let orientation = OrientationFilter(rawValue: orientationRaw), !orientation.matches(asset) { return false }

            if let allowedFolderIDs, !asset.belongsToAny(allowedFolderIDs) {
                return false
            }

            if let formatParam {
                let ext = asset.fileExtension.lowercased()
                let target = formatParam.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
                let match = (ext == target) || (target == "jpg" && ext == "jpeg") || (target == "jpeg" && ext == "jpg")
                if !match { return false }
            }

            if let platformParam {
                let target = platformParam.lowercased()
                let p = asset.platform.lowercased()
                let src = (asset.sourceName ?? "").lowercased()
                let dom = (asset.linkDomain ?? "").lowercased()
                if !p.contains(target) && !src.contains(target) && !dom.contains(target) {
                    return false
                }
            }

            if minRating > 0, asset.rating < minRating { return false }

            if !requiredTags.isEmpty {
                for reqTag in requiredTags {
                    if !asset.tags.contains(where: { $0.caseInsensitiveCompare(reqTag) == .orderedSame }) {
                        return false
                    }
                }
            }

            if let colorParam, !searchEngine.matches(asset, query: colorParam) {
                return false
            }

            if !query.isEmpty, !searchEngine.matches(asset, query: query) {
                return false
            }

            return true
        }

        let sorted = filtered.sorted { lhs, rhs in
            switch sortRaw {
            case "name":
                return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            case "size":
                return lhs.fileSize < rhs.fileSize
            case "rating":
                if lhs.rating != rhs.rating { return lhs.rating < rhs.rating }
                return lhs.addedAt < rhs.addedAt
            default:
                return lhs.addedAt < rhs.addedAt
            }
        }
        let ordered = (orderRaw == "asc") ? sorted : Array(sorted.reversed())
        let total = ordered.count
        let page = ordered.dropFirst(offset).prefix(limit)
        let items = page.map { makeAssetDTO($0, folderRefs: folderLookup) }

        return AgentSearchResponseDTO(
            query: query,
            total: total,
            offset: offset,
            limit: limit,
            hasMore: offset + items.count < total,
            items: items
        )
    }

    // MARK: - Current Selection

    func selection() -> AgentSelectionResponseDTO {
        let allCategories = (try? context.fetch(FetchDescriptor<ShelfCategory>())) ?? []
        let folderLookup = buildFolderRefMap(categories: allCategories)

        guard let appState else {
            return AgentSelectionResponseDTO(
                view: "allItems",
                activeFolder: nil,
                searchText: "",
                selectedCount: 0,
                items: [],
                selectedSite: nil
            )
        }

        let viewName: String
        var activeFolder: AgentFolderRefDTO? = nil
        switch appState.selection {
        case .allItems: viewName = "allItems"
        case .organize: viewName = "organize:\(appState.organizeTab.rawValue)"
        case .recent: viewName = "recent"
        case .trash: viewName = "trash"
        case .inspirationSites: viewName = "inspirationSites"
        case .smartFolder(let id): viewName = "smartFolder:\(id.uuidString)"
        case .category(let id):
            viewName = "folder:\(id.uuidString)"
            activeFolder = folderLookup[id]
        }

        let selectedIDs = appState.selectedAssetIDs
        let selectedAssets: [AgentAssetDTO]
        if selectedIDs.isEmpty {
            selectedAssets = []
        } else {
            let allAssets = (try? context.fetch(FetchDescriptor<Asset>())) ?? []
            selectedAssets = allAssets
                .filter { selectedIDs.contains($0.id) }
                .sorted { $0.addedAt > $1.addedAt }
                .map { makeAssetDTO($0, folderRefs: folderLookup) }
        }

        var selectedSiteDTO: AgentInspirationSiteDTO? = nil
        if let siteID = appState.selectedSiteID {
            let allSites = (try? context.fetch(FetchDescriptor<InspirationSite>())) ?? []
            if let site = allSites.first(where: { $0.id == siteID }) {
                selectedSiteDTO = AgentInspirationSiteDTO(
                    id: site.id.uuidString,
                    title: site.title,
                    url: site.urlString,
                    subtitle: site.subtitle,
                    categoryTag: site.categoryTag,
                    note: site.note,
                    tags: site.tags,
                    rating: site.rating,
                    isFavorite: site.isFavorite
                )
            }
        }

        return AgentSelectionResponseDTO(
            view: viewName,
            activeFolder: activeFolder,
            searchText: appState.searchText,
            selectedCount: selectedAssets.count,
            items: selectedAssets,
            selectedSite: selectedSiteDTO
        )
    }

    // MARK: - Asset Detail

    func assetDetail(idString: String, ensureThumbnail: Bool = false) async -> Result<AgentAssetDTO, AgentServiceError> {
        let allCategories = (try? context.fetch(FetchDescriptor<ShelfCategory>())) ?? []
        let folderLookup = buildFolderRefMap(categories: allCategories)

        switch findAsset(idString: idString) {
        case .failure(let err):
            return .failure(err)
        case .success(let asset):
            if ensureThumbnail && !ThumbnailCache.hasCached(id: asset.id) {
                _ = await ThumbnailCache.thumbnailData(
                    id: asset.id,
                    bookmark: asset.bookmark,
                    originalPath: asset.originalPath
                )
            }
            return .success(makeAssetDTO(asset, folderRefs: folderLookup))
        }
    }

    // MARK: - Similar Assets (Local Apple Vision + Palette + Tags/Labels)

    func findSimilar(
        idString: String,
        limit: Int = 10,
        kindFilter: String = "all"
    ) async -> Result<AgentSimilarResponseDTO, AgentServiceError> {
        let clampedLimit = max(1, min(50, limit))
        let allCategories = (try? context.fetch(FetchDescriptor<ShelfCategory>())) ?? []
        let folderLookup = buildFolderRefMap(categories: allCategories)

        guard case .success(let source) = findAsset(idString: idString) else {
            return .failure(AgentServiceError(
                status: "404 Not Found",
                code: "ASSET_NOT_FOUND",
                message: "Asset not found: \(idString)"
            ))
        }

        let allAssets = (try? context.fetch(FetchDescriptor<Asset>())) ?? []
        let candidates = allAssets.filter { candidate in
            guard candidate.id != source.id, !candidate.isTrashed else { return false }
            if candidate.kind == .project || candidate.kind == .note || candidate.kind == .palette { return false }
            let k = kindFilter.lowercased()
            if k == "same" { return candidate.kind == source.kind }
            return matchesKindFilter(candidate, kindRaw: k)
        }

        // Snapshot source features for Sendable off-main visual comparison.
        let sourceImagePath = bestVisualImagePath(for: source)
        let sourceColors = source.dominantColors
        let sourceTags = Set(source.tags.map { $0.lowercased() })
        let sourceLabels = Set(source.visionLabels.map { $0.lowercased() })
        let sourceFolders = source.allCategoryIDs
        let sourceAspect: Double? = (source.pixelWidth > 0 && source.pixelHeight > 0)
            ? Double(source.pixelWidth) / Double(source.pixelHeight)
            : nil

        struct CandidateSnapshot: Sendable {
            let id: UUID
            let imagePath: String?
            let dominantColors: [String]
            let tags: Set<String>
            let visionLabels: Set<String>
            let folders: Set<UUID>
            let sameKind: Bool
            let aspectRatio: Double?
            let fastScore: Double
        }

        // Fast metadata & palette pass to shortlist top candidates for Vision feature-print scoring.
        var snapshots: [CandidateSnapshot] = candidates.map { cand in
            let tags = Set(cand.tags.map { $0.lowercased() })
            let labels = Set(cand.visionLabels.map { $0.lowercased() })
            let folders = cand.allCategoryIDs
            let aspect: Double? = (cand.pixelWidth > 0 && cand.pixelHeight > 0)
                ? Double(cand.pixelWidth) / Double(cand.pixelHeight)
                : nil

            let paletteSim = Self.paletteSimilarity(sourceColors, cand.dominantColors)
            let tagSim = Self.jaccard(sourceTags, tags)
            let labelSim = Self.jaccard(sourceLabels, labels)
            let folderBonus = !sourceFolders.isDisjoint(with: folders) ? 1.0 : 0.0
            let fast = paletteSim * 0.45 + labelSim * 0.25 + tagSim * 0.20 + folderBonus * 0.10

            return CandidateSnapshot(
                id: cand.id,
                imagePath: bestVisualImagePath(for: cand),
                dominantColors: cand.dominantColors,
                tags: tags,
                visionLabels: labels,
                folders: folders,
                sameKind: cand.kind == source.kind,
                aspectRatio: aspect,
                fastScore: fast
            )
        }

        // Keep top 80 by fast score for Vision comparison so large libraries remain instantaneous.
        if snapshots.count > 80 {
            snapshots.sort { $0.fastScore > $1.fastScore }
            snapshots = Array(snapshots.prefix(80))
        }

        let sourceID = source.id
        let scoredList: [(id: UUID, score: Double, reasons: [String], usedVision: Bool)] = await Task.detached(priority: .userInitiated) {
            var results: [(UUID, Double, [String], Bool)] = []
            for snap in snapshots {
                var weightedSum = 0.0
                var weightTotal = 0.0
                var reasons: [String] = []
                var usedVision = false

                if let sourceImagePath, let candPath = snap.imagePath,
                   let distance = await VisualFeaturePrintCache.shared.distance(
                       sourceID: sourceID,
                       sourcePath: sourceImagePath,
                       targetID: snap.id,
                       targetPath: candPath
                   ) {
                    // Vision feature print distance is typically 0.0 (identical) to ~1.6 (unrelated).
                    let visualSim = max(0.0, min(1.0, 1.0 - (Double(distance) / 1.45)))
                    weightedSum += visualSim * 0.50
                    weightTotal += 0.50
                    usedVision = true
                    if visualSim >= 0.45 { reasons.append("visual") }
                }

                if !sourceColors.isEmpty && !snap.dominantColors.isEmpty {
                    let colorSim = Self.paletteSimilarity(sourceColors, snap.dominantColors)
                    weightedSum += colorSim * 0.22
                    weightTotal += 0.22
                    if colorSim >= 0.60 { reasons.append("palette") }
                }

                if !sourceLabels.isEmpty && !snap.visionLabels.isEmpty {
                    let labelSim = Self.jaccard(sourceLabels, snap.visionLabels)
                    weightedSum += labelSim * 0.14
                    weightTotal += 0.14
                    if labelSim > 0.15 { reasons.append("visionLabels") }
                }

                if !sourceTags.isEmpty && !snap.tags.isEmpty {
                    let tagSim = Self.jaccard(sourceTags, snap.tags)
                    weightedSum += tagSim * 0.14
                    weightTotal += 0.14
                    if tagSim > 0 { reasons.append("tags") }
                }

                var score = weightTotal > 0 ? (weightedSum / weightTotal) : 0.0
                if !sourceFolders.isDisjoint(with: snap.folders) {
                    score = min(1.0, score + 0.06)
                    reasons.append("sameFolder")
                }
                if snap.sameKind {
                    score = min(1.0, score + 0.03)
                }
                if let a = sourceAspect, let b = snap.aspectRatio {
                    let ratioDiff = abs(log(max(0.05, a) / max(0.05, b)))
                    if ratioDiff < 0.22 {
                        score = min(1.0, score + 0.03)
                        reasons.append("aspectRatio")
                    }
                }

                if score > 0.05 {
                    results.append((snap.id, (score * 1000).rounded() / 1000, reasons, usedVision))
                }
            }

            results.sort { $0.1 > $1.1 }
            return Array(results.prefix(clampedLimit))
        }.value

        let assetMap = Dictionary(uniqueKeysWithValues: candidates.map { ($0.id, $0) })
        let items: [AgentSimilarItemDTO] = scoredList.compactMap { entry in
            guard let asset = assetMap[entry.id] else { return nil }
            return AgentSimilarItemDTO(
                score: entry.score,
                reasons: entry.reasons,
                asset: makeAssetDTO(asset, folderRefs: folderLookup)
            )
        }

        var strategies = ["palette", "tags", "visionLabels", "folder"]
        if scoredList.contains(where: { $0.usedVision }) {
            strategies.insert("appleVisionFeaturePrint", at: 0)
        }

        return .success(AgentSimilarResponseDTO(
            sourceAssetId: source.id.uuidString,
            sourceName: source.name,
            strategy: strategies,
            count: items.count,
            items: items
        ))
    }

    // MARK: - Video Keyframes (AVFoundation + ffmpeg fallback)

    func videoKeyframes(
        idString: String,
        count: Int = 6,
        timestamps: [Double]? = nil,
        maxWidth: Int = 640,
        format: String = "jpeg",
        includeBase64: Bool = false
    ) async -> Result<AgentKeyframesResponseDTO, AgentServiceError> {
        guard case .success(let asset) = findAsset(idString: idString) else {
            return .failure(AgentServiceError(
                status: "404 Not Found",
                code: "ASSET_NOT_FOUND",
                message: "Asset not found: \(idString)"
            ))
        }

        guard asset.kind == .video else {
            return .failure(AgentServiceError(
                status: "422 Unprocessable Entity",
                code: "NOT_A_VIDEO",
                message: "Asset '\(asset.name)' is of kind '\(asset.kind.rawValue)', not a video."
            ))
        }

        guard let videoURL = BookmarkStore.resolveURL(asset.bookmark, fallbackPath: asset.originalPath),
              FileManager.default.fileExists(atPath: videoURL.path) else {
            return .failure(AgentServiceError(
                status: "404 Not Found",
                code: "ASSET_FILE_MISSING",
                message: "Local video file is missing on disk.",
                hint: asset.originalPath
            ))
        }

        let clampedCount = max(1, min(16, count))
        let clampedMaxWidth = max(160, min(1920, maxWidth))
        let usePNG = format.lowercased() == "png"
        let ext = usePNG ? "png" : "jpg"
        let mimeType = usePNG ? "image/png" : "image/jpeg"
        let assetIDStr = asset.id.uuidString
        let assetName = asset.name
        let storedDuration = asset.durationSeconds
        let storedWidth = asset.pixelWidth
        let storedHeight = asset.pixelHeight
        let ffmpegPath = Self.optionalSystemToolPath("ffmpeg") ?? ""

        let cacheDir = LibraryLocation.agentCacheDirectory
            .appending(path: "keyframes", directoryHint: .isDirectory)
            .appending(path: assetIDStr, directoryHint: .isDirectory)

        let extraction = await Task.detached(priority: .userInitiated) {
            await Self.extractKeyframesOffMain(
                videoURL: videoURL,
                cacheDir: cacheDir,
                storedDuration: storedDuration,
                storedWidth: storedWidth,
                storedHeight: storedHeight,
                count: clampedCount,
                explicitTimestamps: timestamps,
                maxWidth: clampedMaxWidth,
                usePNG: usePNG,
                ext: ext,
                mimeType: mimeType,
                includeBase64: includeBase64,
                ffmpegPath: ffmpegPath
            )
        }.value

        switch extraction {
        case .failure(let err):
            return .failure(err)
        case .success(let output):
            return .success(AgentKeyframesResponseDTO(
                assetId: assetIDStr,
                name: assetName,
                durationSeconds: output.duration,
                width: output.width,
                height: output.height,
                engine: output.engine,
                cacheDirectory: cacheDir.path,
                frames: output.frames
            ))
        }
    }

    // MARK: - Export Assets

    func exportAssets(_ request: AgentExportRequestDTO) -> Result<AgentExportResponseDTO, AgentServiceError> {
        guard AgentConnectConfig.shared.isEnabled else {
            return .failure(AgentServiceError(
                status: "403 Forbidden",
                code: "AGENT_DISABLED",
                message: "Agent Connect is disabled in INSPOT Settings."
            ))
        }
        guard AgentConnectConfig.shared.allowExport else {
            return .failure(AgentServiceError(
                status: "403 Forbidden",
                code: "EXPORT_NOT_AUTHORIZED",
                message: "Asset export is disabled in INSPOT Settings -> Agent Connect."
            ))
        }

        let allAssets = (try? context.fetch(FetchDescriptor<Asset>())) ?? []
        let allCategories = (try? context.fetch(FetchDescriptor<ShelfCategory>())) ?? []
        let folderLookup = buildFolderRefMap(categories: allCategories)

        var targetAssets: [Asset] = []
        if request.useSelection == true {
            let selectedIDs = appState?.selectedAssetIDs ?? []
            targetAssets = allAssets.filter { selectedIDs.contains($0.id) }
        }
        if let requestedIDs = request.assetIds, !requestedIDs.isEmpty {
            let byID = Dictionary(uniqueKeysWithValues: allAssets.map { ($0.id.uuidString.lowercased(), $0) })
            for raw in requestedIDs {
                let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if let asset = byID[normalized] {
                    if !targetAssets.contains(where: { $0.id == asset.id }) {
                        targetAssets.append(asset)
                    }
                }
            }
        }

        guard !targetAssets.isEmpty else {
            return .failure(AgentServiceError(
                status: "400 Bad Request",
                code: "NO_ASSETS_SPECIFIED",
                message: "No matching assets found to export. Provide 'assetIds' or set 'useSelection': true while items are selected."
            ))
        }

        let destDir: URL
        if let customPath = request.destinationDir?.trimmingCharacters(in: .whitespacesAndNewlines), !customPath.isEmpty {
            let expanded = (customPath as NSString).expandingTildeInPath
            let url = URL(fileURLWithPath: expanded, isDirectory: true)
            guard AgentConnectConfig.isSafeExportDirectory(url) else {
                return .failure(AgentServiceError(
                    status: "403 Forbidden",
                    code: "UNSAFE_DESTINATION",
                    message: "Refusing to export into protected system directory: \(expanded)"
                ))
            }
            destDir = url
        } else {
            let stamp = ISO8601DateFormatter().string(from: Date())
                .replacingOccurrences(of: ":", with: "-")
            destDir = LibraryLocation.agentExportsDirectory.appending(path: "export-\(stamp)", directoryHint: .isDirectory)
        }

        let fm = FileManager.default
        do {
            try fm.createDirectory(at: destDir, withIntermediateDirectories: true)
        } catch {
            return .failure(AgentServiceError(
                status: "500 Internal Server Error",
                code: "EXPORT_DIR_ERROR",
                message: "Could not create export directory: \(error.localizedDescription)"
            ))
        }

        let preserveNames = request.preserveFilenames ?? true
        let overwrite = request.overwrite ?? false

        var results: [AgentExportItemDTO] = []
        var exportedCount = 0
        var skippedCount = 0
        var exportedDTOs: [AgentAssetDTO] = []

        for asset in targetAssets {
            if asset.isLink {
                skippedCount += 1
                results.append(AgentExportItemDTO(
                    assetId: asset.id.uuidString,
                    name: asset.name,
                    sourcePath: nil,
                    exportedPath: nil,
                    fileSize: 0,
                    ok: false,
                    error: "Link assets have no local file to copy."
                ))
                continue
            }

            guard let src = BookmarkStore.resolveURL(asset.bookmark, fallbackPath: asset.originalPath),
                  fm.fileExists(atPath: src.path) else {
                skippedCount += 1
                results.append(AgentExportItemDTO(
                    assetId: asset.id.uuidString,
                    name: asset.name,
                    sourcePath: asset.originalPath,
                    exportedPath: nil,
                    fileSize: 0,
                    ok: false,
                    error: "Source file missing on disk."
                ))
                continue
            }

            let ext = src.pathExtension
            let baseName: String
            if preserveNames {
                baseName = FileNamer.sanitize(asset.name, maxBytes: 120)
            } else {
                baseName = asset.id.uuidString
            }

            var candidate = destDir.appending(path: ext.isEmpty ? baseName : "\(baseName).\(ext)")
            if overwrite {
                try? fm.removeItem(at: candidate)
            } else {
                var suffix = 2
                while fm.fileExists(atPath: candidate.path) {
                    candidate = destDir.appending(path: ext.isEmpty ? "\(baseName) \(suffix)" : "\(baseName) \(suffix).\(ext)")
                    suffix += 1
                }
            }

            do {
                try fm.copyItem(at: src, to: candidate)
                exportedCount += 1
                exportedDTOs.append(makeAssetDTO(asset, folderRefs: folderLookup))
                results.append(AgentExportItemDTO(
                    assetId: asset.id.uuidString,
                    name: asset.name,
                    sourcePath: src.path,
                    exportedPath: candidate.path,
                    fileSize: asset.fileSize,
                    ok: true,
                    error: nil
                ))
            } catch {
                skippedCount += 1
                results.append(AgentExportItemDTO(
                    assetId: asset.id.uuidString,
                    name: asset.name,
                    sourcePath: src.path,
                    exportedPath: nil,
                    fileSize: 0,
                    ok: false,
                    error: error.localizedDescription
                ))
            }
        }

        var manifestPath: String? = nil
        if request.includeMetadataJson == true {
            let manifestURL = destDir.appending(path: "manifest.json")
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            if let data = try? encoder.encode(exportedDTOs),
               (try? data.write(to: manifestURL, options: .atomic)) != nil {
                manifestPath = manifestURL.path
            }
        }

        return .success(AgentExportResponseDTO(
            destinationDir: destDir.path,
            exportedCount: exportedCount,
            skippedCount: skippedCount,
            manifestPath: manifestPath,
            items: results
        ))
    }

    // MARK: - Import Assets (Write-Authorized Only)

    func importAssets(
        _ request: AgentImportRequestDTO,
        bearerToken: String?
    ) async -> Result<AgentImportResponseDTO, AgentServiceError> {
        if let authFailure = AgentConnectConfig.shared.validateWriteAuthorization(bearerToken: bearerToken) {
            return .failure(AgentServiceError(
                status: authFailure.status,
                code: authFailure.error.code,
                message: authFailure.error.message,
                hint: authFailure.error.hint
            ))
        }

        let hasPaths = !(request.paths ?? []).isEmpty
        let hasImageURL = !(request.imageUrl ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasLinkURL = !(request.linkUrl ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard hasPaths || hasImageURL || hasLinkURL else {
            return .failure(AgentServiceError(
                status: "400 Bad Request",
                code: "MISSING_IMPORT_SOURCE",
                message: "Provide at least one of 'paths', 'imageUrl', or 'linkUrl'."
            ))
        }

        let allCategories = (try? context.fetch(FetchDescriptor<ShelfCategory>())) ?? []
        let folderLookup = buildFolderRefMap(categories: allCategories)
        var targetCategory: ShelfCategory? = nil
        if let fid = request.folderId?.trimmingCharacters(in: .whitespacesAndNewlines), !fid.isEmpty {
            targetCategory = resolveCategory(identifier: fid, categories: allCategories, refs: folderLookup)
        } else if let fname = request.folderName?.trimmingCharacters(in: .whitespacesAndNewlines), !fname.isEmpty {
            targetCategory = resolveCategory(identifier: fname, categories: allCategories, refs: folderLookup)
        }

        let extraTags = (request.tags ?? [])
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let noteText = request.note?.trimmingCharacters(in: .whitespacesAndNewlines)
        let ratingVal = request.rating.map { max(0, min(5, $0)) }
        let sourceURL = request.sourceUrl?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        var items: [AgentImportItemDTO] = []
        var importedCount = 0
        var duplicateCount = 0
        var skippedCount = 0

        // 1. Local file paths
        for rawPath in request.paths ?? [] {
            let expanded = (rawPath as NSString).expandingTildeInPath
            let url = URL(fileURLWithPath: expanded)
            guard FileManager.default.fileExists(atPath: url.path) else {
                skippedCount += 1
                items.append(AgentImportItemDTO(
                    ok: false, duplicate: false, assetId: nil, name: url.lastPathComponent,
                    kind: nil, folder: targetCategory?.name, path: expanded,
                    error: "File does not exist."
                ))
                continue
            }
            guard !ImportExclusions.excludes(url) else {
                skippedCount += 1
                items.append(AgentImportItemDTO(
                    ok: false, duplicate: false, assetId: nil, name: url.lastPathComponent,
                    kind: nil, folder: targetCategory?.name, path: expanded,
                    error: "Excluded archive/installer file type."
                ))
                continue
            }

            do {
                let ingested = try LibraryStorage.ingest(url, mode: .copy, preferredName: request.title)
                if let asset = await actions.importIngestedFile(
                    ingested,
                    into: targetCategory,
                    preferredName: request.title,
                    sourceURL: sourceURL,
                    tags: extraTags
                ) {
                    if let noteText, !noteText.isEmpty { asset.note = noteText }
                    if let ratingVal { asset.rating = ratingVal }
                    try? context.save()
                    importedCount += 1
                    items.append(AgentImportItemDTO(
                        ok: true, duplicate: false, assetId: asset.id.uuidString,
                        name: asset.name, kind: asset.kind.rawValue,
                        folder: asset.category?.name, path: asset.originalPath, error: nil
                    ))
                } else {
                    LibraryStorage.trash(originalPath: ingested.path)
                    skippedCount += 1
                    items.append(AgentImportItemDTO(
                        ok: false, duplicate: false, assetId: nil, name: url.lastPathComponent,
                        kind: nil, folder: targetCategory?.name, path: expanded,
                        error: "Unsupported media file type."
                    ))
                }
            } catch {
                skippedCount += 1
                items.append(AgentImportItemDTO(
                    ok: false, duplicate: false, assetId: nil, name: url.lastPathComponent,
                    kind: nil, folder: targetCategory?.name, path: expanded,
                    error: error.localizedDescription
                ))
            }
        }

        // 2. Web image URL
        if let rawImage = request.imageUrl?.trimmingCharacters(in: .whitespacesAndNewlines), !rawImage.isEmpty {
            if let imgURL = URL(string: rawImage) {
                let res = await CaptureService.shared.collectImage(
                    imageURL: imgURL,
                    pageURL: request.pageUrl.flatMap(URL.init(string:)),
                    title: request.title,
                    collectionID: targetCategory?.id
                )
                if res.ok, let aid = res.assetId, let uuid = UUID(uuidString: aid) {
                    let fetched = (try? context.fetch(FetchDescriptor<Asset>()))?.first { $0.id == uuid }
                    if let asset = fetched, !res.duplicate {
                        if !extraTags.isEmpty {
                            let merged = Array(Set(asset.tags + extraTags)).sorted()
                            asset.tags = merged
                        }
                        if let noteText, !noteText.isEmpty { asset.note = noteText }
                        if let ratingVal { asset.rating = ratingVal }
                        try? context.save()
                    }
                    if res.duplicate { duplicateCount += 1 } else { importedCount += 1 }
                    items.append(AgentImportItemDTO(
                        ok: true, duplicate: res.duplicate, assetId: aid,
                        name: fetched?.name ?? request.title, kind: fetched?.kind.rawValue ?? "image",
                        folder: res.collection, path: fetched?.originalPath, error: nil
                    ))
                } else {
                    skippedCount += 1
                    items.append(AgentImportItemDTO(
                        ok: false, duplicate: false, assetId: nil, name: request.title,
                        kind: "image", folder: targetCategory?.name, path: nil,
                        error: res.error ?? "Image collection failed."
                    ))
                }
            } else {
                skippedCount += 1
                items.append(AgentImportItemDTO(
                    ok: false, duplicate: false, assetId: nil, name: request.title,
                    kind: "image", folder: targetCategory?.name, path: nil,
                    error: "Invalid imageUrl."
                ))
            }
        }

        // 3. Link URL
        if let rawLink = request.linkUrl?.trimmingCharacters(in: .whitespacesAndNewlines), !rawLink.isEmpty {
            var normalized = rawLink
            if !normalized.lowercased().hasPrefix("http") { normalized = "https://" + normalized }
            if let url = URL(string: normalized), url.host() != nil {
                let asset = Asset(
                    name: (request.title?.isEmpty == false) ? request.title! : (url.host() ?? normalized),
                    kind: .link,
                    bookmark: nil,
                    originalPath: "",
                    category: targetCategory
                )
                asset.linkURLString = url.absoluteString
                asset.sourceURLString = url.absoluteString
                asset.tags = extraTags
                if let noteText, !noteText.isEmpty { asset.note = noteText }
                if let ratingVal { asset.rating = ratingVal }
                context.insert(asset)
                try? context.save()
                importedCount += 1
                items.append(AgentImportItemDTO(
                    ok: true, duplicate: false, assetId: asset.id.uuidString,
                    name: asset.name, kind: asset.kind.rawValue,
                    folder: targetCategory?.name, path: "", error: nil
                ))
            } else {
                skippedCount += 1
                items.append(AgentImportItemDTO(
                    ok: false, duplicate: false, assetId: nil, name: request.title,
                    kind: "link", folder: targetCategory?.name, path: nil,
                    error: "Invalid linkUrl."
                ))
            }
        }

        return .success(AgentImportResponseDTO(
            importedCount: importedCount,
            duplicateCount: duplicateCount,
            skippedCount: skippedCount,
            items: items
        ))
    }

    // MARK: - Helpers

    private func findAsset(idString: String) -> Result<Asset, AgentServiceError> {
        let trimmed = idString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .failure(AgentServiceError(
                status: "400 Bad Request",
                code: "INVALID_ASSET_ID",
                message: "Asset ID cannot be empty."
            ))
        }
        let allAssets = (try? context.fetch(FetchDescriptor<Asset>())) ?? []
        if let uuid = UUID(uuidString: trimmed),
           let exact = allAssets.first(where: { $0.id == uuid }) {
            return .success(exact)
        }
        let lowered = trimmed.lowercased()
        let prefixMatches = allAssets.filter { $0.id.uuidString.lowercased().hasPrefix(lowered) }
        if prefixMatches.count == 1, let single = prefixMatches.first {
            return .success(single)
        }
        if prefixMatches.count > 1 {
            return .failure(AgentServiceError(
                status: "409 Conflict",
                code: "AMBIGUOUS_ASSET_ID",
                message: "Multiple assets match prefix '\(trimmed)'. Provide the full UUID."
            ))
        }
        return .failure(AgentServiceError(
            status: "404 Not Found",
            code: "ASSET_NOT_FOUND",
            message: "No asset found with ID '\(trimmed)'."
        ))
    }

    private func buildFolderRefMap(categories: [ShelfCategory]) -> [UUID: AgentFolderRefDTO] {
        let byID = Dictionary(uniqueKeysWithValues: categories.map { ($0.id, $0) })
        var result: [UUID: AgentFolderRefDTO] = [:]

        func path(for cat: ShelfCategory) -> String {
            var parts: [String] = [cat.name]
            var seen: Set<UUID> = [cat.id]
            var current = cat.parent
            while let parent = current, seen.insert(parent.id).inserted {
                parts.insert(parent.name, at: 0)
                current = parent.parent
            }
            return parts.joined(separator: " / ")
        }

        for (id, cat) in byID {
            result[id] = AgentFolderRefDTO(id: id.uuidString, name: cat.name, path: path(for: cat))
        }
        return result
    }

    private func resolveCategory(
        identifier: String,
        categories: [ShelfCategory],
        refs: [UUID: AgentFolderRefDTO]
    ) -> ShelfCategory? {
        if let uuid = UUID(uuidString: identifier) {
            return categories.first { $0.id == uuid }
        }
        let lowered = identifier.lowercased()
        if let byPath = categories.first(where: { refs[$0.id]?.path.lowercased() == lowered }) {
            return byPath
        }
        return categories.first { $0.name.lowercased() == lowered }
    }

    private func makeAssetDTO(_ asset: Asset, folderRefs: [UUID: AgentFolderRefDTO]) -> AgentAssetDTO {
        let resolvedURL = asset.isLink ? nil : BookmarkStore.resolveURL(asset.bookmark, fallbackPath: asset.originalPath)
        let resolvedPath = resolvedURL?.path ?? asset.originalPath
        let fileExists = !asset.isLink && !resolvedPath.isEmpty && FileManager.default.fileExists(atPath: resolvedPath)

        let thumbCandidate = LibraryLocation.thumbnailsDirectory
            .appending(path: "\(asset.id.uuidString).png", directoryHint: .notDirectory)
        let thumbPath = FileManager.default.fileExists(atPath: thumbCandidate.path) ? thumbCandidate.path : nil

        let aspect: Double? = (asset.pixelWidth > 0 && asset.pixelHeight > 0)
            ? ((Double(asset.pixelWidth) / Double(asset.pixelHeight)) * 1000).rounded() / 1000
            : nil

        let orientation: String
        if let ratio = aspect {
            if ratio > 1.15 { orientation = "landscape" }
            else if ratio < 0.87 { orientation = "portrait" }
            else { orientation = "square" }
        } else {
            orientation = "unknown"
        }

        let primaryFolder = asset.category.flatMap { folderRefs[$0.id] }
        let allFolders = asset.allCategoryIDs.compactMap { folderRefs[$0] }.sorted { $0.path < $1.path }

        return AgentAssetDTO(
            id: asset.id.uuidString,
            name: asset.name,
            displayName: asset.displayName,
            kind: asset.kind.rawValue,
            fileExtension: asset.fileExtension,
            filePath: resolvedPath,
            fileExists: fileExists,
            thumbnailPath: thumbPath,
            fileSize: asset.fileSize,
            width: asset.pixelWidth,
            height: asset.pixelHeight,
            aspectRatio: aspect,
            orientation: orientation,
            durationSeconds: asset.durationSeconds,
            durationText: asset.durationText,
            rating: asset.rating,
            tags: asset.tags,
            note: asset.note,
            dominantColors: asset.dominantColors,
            visionLabels: asset.visionLabels,
            sourceUrl: asset.sourceURLString,
            mediaUrl: asset.mediaURLString,
            linkUrl: asset.linkURLString,
            linkDomain: asset.linkDomain,
            platform: asset.platform,
            sourceName: asset.sourceName,
            uploader: asset.uploader,
            folder: primaryFolder,
            folders: allFolders,
            addedAt: isoFormatter.string(from: asset.addedAt),
            contentCreatedAt: asset.contentCreatedAt.map { isoFormatter.string(from: $0) },
            contentModifiedAt: asset.contentModifiedAt.map { isoFormatter.string(from: $0) },
            isTrashed: asset.isTrashed
        )
    }

    private func bestVisualImagePath(for asset: Asset) -> String? {
        let thumb = LibraryLocation.thumbnailsDirectory
            .appending(path: "\(asset.id.uuidString).png", directoryHint: .notDirectory)
        if FileManager.default.fileExists(atPath: thumb.path) {
            return thumb.path
        }
        if asset.kind == .image,
           let url = BookmarkStore.resolveURL(asset.bookmark, fallbackPath: asset.originalPath),
           FileManager.default.fileExists(atPath: url.path) {
            return url.path
        }
        return nil
    }

    private func matchesKindFilter(_ asset: Asset, kindRaw: String) -> Bool {
        switch kindRaw {
        case "", "all": return true
        case "image", "images": return asset.kind == .image || asset.kind == .svg
        case "svg": return asset.kind == .svg
        case "video", "videos": return asset.kind == .video
        case "link", "links": return asset.kind == .link
        case "design": return asset.kind == .design
        case "font": return asset.kind == .font
        default: return asset.kind.rawValue.lowercased() == kindRaw
        }
    }

    private func parseBool(_ raw: String?, default defaultValue: Bool) -> Bool {
        guard let raw else { return defaultValue }
        switch raw.lowercased() {
        case "1", "true", "yes", "on": return true
        case "0", "false", "no", "off": return false
        default: return defaultValue
        }
    }

    // MARK: - Off-Main Similarity & Keyframe Helpers

    private nonisolated static func jaccard(_ a: Set<String>, _ b: Set<String>) -> Double {
        guard !a.isEmpty || !b.isEmpty else { return 0 }
        let unionCount = a.union(b).count
        guard unionCount > 0 else { return 0 }
        return Double(a.intersection(b).count) / Double(unionCount)
    }

    private nonisolated static func paletteSimilarity(_ a: [String], _ b: [String]) -> Double {
        let rgbA = a.compactMap(parseRGB)
        let rgbB = b.compactMap(parseRGB)
        guard !rgbA.isEmpty, !rgbB.isEmpty else { return 0 }

        func avgMinDist(_ src: [(Double, Double, Double)], _ dst: [(Double, Double, Double)]) -> Double {
            var total = 0.0
            for c in src {
                var best = Double.greatestFiniteMagnitude
                for d in dst {
                    let dr = c.0 - d.0
                    let dg = c.1 - d.1
                    let db = c.2 - d.2
                    let dist = sqrt(dr * dr + dg * dg + db * db)
                    if dist < best { best = dist }
                }
                total += best
            }
            return total / Double(src.count)
        }

        let maxDist = sqrt(255.0 * 255.0 * 3.0)
        let symmetric = (avgMinDist(rgbA, rgbB) + avgMinDist(rgbB, rgbA)) * 0.5
        return max(0.0, min(1.0, 1.0 - (symmetric / (maxDist * 0.75))))
    }

    private nonisolated static func parseRGB(_ hex: String) -> (Double, Double, Double)? {
        var cleaned = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("#") { cleaned.removeFirst() }
        guard cleaned.count == 6, let val = UInt32(cleaned, radix: 16) else { return nil }
        return (
            Double((val >> 16) & 0xFF),
            Double((val >> 8) & 0xFF),
            Double(val & 0xFF)
        )
    }

    private struct KeyframeExtractionOutput: Sendable {
        let duration: Double
        let width: Int
        let height: Int
        let engine: String
        let frames: [AgentVideoKeyframeDTO]
    }

    private nonisolated static func extractKeyframesOffMain(
        videoURL: URL,
        cacheDir: URL,
        storedDuration: Double,
        storedWidth: Int,
        storedHeight: Int,
        count: Int,
        explicitTimestamps: [Double]?,
        maxWidth: Int,
        usePNG: Bool,
        ext: String,
        mimeType: String,
        includeBase64: Bool,
        ffmpegPath: String
    ) async -> Result<KeyframeExtractionOutput, AgentServiceError> {
        let avAsset = AVURLAsset(url: videoURL)
        var duration = storedDuration
        if let loadedDur = try? await avAsset.load(.duration), loadedDur.seconds.isFinite, loadedDur.seconds > 0 {
            duration = loadedDur.seconds
        }

        var videoWidth = storedWidth
        var videoHeight = storedHeight
        if let tracks = try? await avAsset.loadTracks(withMediaType: .video),
           let track = tracks.first,
           let size = try? await track.load(.naturalSize),
           let transform = try? await track.load(.preferredTransform) {
            let oriented = size.applying(transform)
            let w = Int(abs(oriented.width).rounded())
            let h = Int(abs(oriented.height).rounded())
            if w > 0, h > 0 {
                videoWidth = w
                videoHeight = h
            }
        }

        let targetTimes: [Double]
        if let explicitTimestamps, !explicitTimestamps.isEmpty {
            targetTimes = explicitTimestamps.prefix(16).map { t in
                duration > 0 ? max(0, min(duration - 0.05, t)) : max(0, t)
            }
        } else if duration > 0.2 {
            if count == 1 {
                targetTimes = [duration * 0.2]
            } else {
                let start = min(duration * 0.05, 1.0)
                let end = max(start, duration * 0.95)
                let step = (end - start) / Double(count - 1)
                targetTimes = (0..<count).map { start + Double($0) * step }
            }
        } else {
            targetTimes = [0]
        }

        let fm = FileManager.default
        do {
            try fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        } catch {
            return .failure(AgentServiceError(
                status: "500 Internal Server Error",
                code: "CACHE_DIR_ERROR",
                message: "Could not create keyframe cache directory: \(error.localizedDescription)"
            ))
        }

        // Primary engine: native Apple AVFoundation (hardware-accelerated, zero external deps).
        let generator = AVAssetImageGenerator(asset: avAsset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: CGFloat(maxWidth), height: CGFloat(maxWidth))
        generator.requestedTimeToleranceBefore = CMTime(seconds: 0.35, preferredTimescale: 600)
        generator.requestedTimeToleranceAfter = CMTime(seconds: 0.35, preferredTimescale: 600)

        var frames: [AgentVideoKeyframeDTO] = []
        for (idx, seconds) in targetTimes.enumerated() {
            let cmTime = CMTime(seconds: seconds, preferredTimescale: 600)
            guard let generated = try? await generator.image(at: cmTime) else { continue }
            let cg = generated.image
            let actualSeconds = generated.actualTime.seconds.isFinite ? generated.actualTime.seconds : seconds
            guard let data = encodeCGImage(cg, usePNG: usePNG) else { continue }

            let ms = Int((actualSeconds * 1000).rounded())
            let fileURL = cacheDir.appending(path: String(format: "frame-%02d-%dms-w%d.%@", idx + 1, ms, maxWidth, ext))
            do {
                try data.write(to: fileURL, options: .atomic)
                frames.append(AgentVideoKeyframeDTO(
                    index: idx,
                    timestampSeconds: (actualSeconds * 1000).rounded() / 1000,
                    timestampText: formatTimestamp(actualSeconds),
                    path: fileURL.path,
                    width: cg.width,
                    height: cg.height,
                    mimeType: mimeType,
                    bytes: data.count,
                    base64: includeBase64 ? data.base64EncodedString() : nil
                ))
            } catch {
                continue
            }
        }

        if !frames.isEmpty {
            return .success(KeyframeExtractionOutput(
                duration: duration,
                width: videoWidth,
                height: videoHeight,
                engine: "avfoundation",
                frames: frames
            ))
        }

        // Fallback engine: bundled ffmpeg for uncommon codecs.
        if fm.isExecutableFile(atPath: ffmpegPath) {
            var ffFrames: [AgentVideoKeyframeDTO] = []
            for (idx, seconds) in targetTimes.enumerated() {
                let ms = Int((seconds * 1000).rounded())
                let fileURL = cacheDir.appending(path: String(format: "ff-frame-%02d-%dms-w%d.%@", idx + 1, ms, maxWidth, ext))
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: ffmpegPath)
                proc.arguments = [
                    "-y", "-hide_banner", "-loglevel", "error",
                    "-ss", String(format: "%.3f", seconds),
                    "-i", videoURL.path,
                    "-frames:v", "1",
                    "-vf", "scale='min(\(maxWidth),iw)':-2",
                    fileURL.path
                ]
                proc.standardOutput = FileHandle.nullDevice
                proc.standardError = FileHandle.nullDevice
                if (try? proc.run()) != nil {
                    proc.waitUntilExit()
                    if proc.terminationStatus == 0, let data = try? Data(contentsOf: fileURL) {
                        let dims = imageDimensions(from: data)
                        ffFrames.append(AgentVideoKeyframeDTO(
                            index: idx,
                            timestampSeconds: (seconds * 1000).rounded() / 1000,
                            timestampText: formatTimestamp(seconds),
                            path: fileURL.path,
                            width: dims.width,
                            height: dims.height,
                            mimeType: mimeType,
                            bytes: data.count,
                            base64: includeBase64 ? data.base64EncodedString() : nil
                        ))
                    }
                }
            }
            if !ffFrames.isEmpty {
                return .success(KeyframeExtractionOutput(
                    duration: duration,
                    width: videoWidth,
                    height: videoHeight,
                    engine: "ffmpeg",
                    frames: ffFrames
                ))
            }
        }

        return .failure(AgentServiceError(
            status: "422 Unprocessable Entity",
            code: "KEYFRAME_EXTRACTION_FAILED",
            message: "Could not extract video keyframes from this file."
        ))
    }

    private nonisolated static func encodeCGImage(_ image: CGImage, usePNG: Bool) -> Data? {
        let data = NSMutableData()
        let uti = (usePNG ? UTType.png : UTType.jpeg).identifier as CFString
        guard let dest = CGImageDestinationCreateWithData(data as CFMutableData, uti, 1, nil) else { return nil }
        let options: CFDictionary? = usePNG ? nil : ([kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
        CGImageDestinationAddImage(dest, image, options)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    private nonisolated static func imageDimensions(from data: Data) -> (width: Int, height: Int) {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = props[kCGImagePropertyPixelWidth] as? Int,
              let h = props[kCGImagePropertyPixelHeight] as? Int
        else { return (0, 0) }
        return (w, h)
    }

    private nonisolated static func formatTimestamp(_ seconds: Double) -> String {
        let clamped = max(0, seconds)
        let whole = Int(clamped)
        let h = whole / 3600
        let m = (whole % 3600) / 60
        let s = whole % 60
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        }
        return String(format: "%02d:%02d", m, s)
    }
}
