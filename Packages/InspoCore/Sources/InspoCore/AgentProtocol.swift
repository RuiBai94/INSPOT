import Foundation

/// Shared versioned wire contract between INSPOT.app (`LocalAPIServer` `/api/v1/*`)
/// and the `inspo-agent` CLI / MCP stdio server.
public enum AgentProtocol {
    public static let apiVersion = "1.0"
    public static let protocolName = "inspo-agent-v1"
    public static let mcpProtocolVersion = "2025-03-26"
    public static let supportedMCPProtocolVersions = ["2025-03-26", "2024-11-05"]
    public static let defaultHost = "127.0.0.1"
    public static let defaultPort: UInt16 = 41597
    public static let configFileName = "agent-connect.json"
    public static let binaryName = "inspo-agent"

    /// Strictly verifies that a host string refers only to local loopback.
    public static func isLoopbackHost(_ host: String) -> Bool {
        let normalized = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if normalized == "::1" || normalized == "[::1]" || normalized.hasPrefix("[::1]:") {
            return true
        }
        let bare: String
        if let colon = normalized.firstIndex(of: ":"), !normalized.hasPrefix("[") {
            bare = String(normalized[..<colon])
        } else {
            bare = normalized
        }
        return bare == "127.0.0.1" || bare == "localhost"
    }
}

/// Discovery & permission state persisted locally with `0600` permissions at
/// `~/Library/Application Support/INSPOT/agent-connect.json`.
public struct AgentDiscoveryConfig: Codable, Sendable, Equatable {
    public let apiVersion: String
    public let host: String
    public let port: UInt16
    public let enabled: Bool
    public let allowExport: Bool
    public let allowWrite: Bool
    public let writeToken: String
    public let libraryPath: String
    public let updatedAt: String

    public init(
        apiVersion: String = AgentProtocol.apiVersion,
        host: String = AgentProtocol.defaultHost,
        port: UInt16 = AgentProtocol.defaultPort,
        enabled: Bool = true,
        allowExport: Bool = true,
        allowWrite: Bool = false,
        writeToken: String = "",
        libraryPath: String = "",
        updatedAt: String = ISO8601DateFormatter().string(from: Date())
    ) {
        self.apiVersion = apiVersion
        self.host = host
        self.port = port
        self.enabled = enabled
        self.allowExport = allowExport
        self.allowWrite = allowWrite
        self.writeToken = writeToken
        self.libraryPath = libraryPath
        self.updatedAt = updatedAt
    }
}

// MARK: - Structured Envelopes

public struct AgentErrorBody: Codable, Sendable, Equatable {
    public let code: String
    public let message: String
    public let hint: String?

    public init(code: String, message: String, hint: String? = nil) {
        self.code = code
        self.message = message
        self.hint = hint
    }
}

public struct AgentEnvelope<T: Codable & Sendable>: Codable, Sendable {
    public let ok: Bool
    public let apiVersion: String
    public let data: T?
    public let error: AgentErrorBody?

    public init(ok: Bool, apiVersion: String = AgentProtocol.apiVersion, data: T? = nil, error: AgentErrorBody? = nil) {
        self.ok = ok
        self.apiVersion = apiVersion
        self.data = data
        self.error = error
    }

    public static func success(_ data: T) -> AgentEnvelope<T> {
        AgentEnvelope(ok: true, apiVersion: AgentProtocol.apiVersion, data: data, error: nil)
    }

    public static func failure(code: String, message: String, hint: String? = nil) -> AgentEnvelope<T> {
        AgentEnvelope(ok: false, apiVersion: AgentProtocol.apiVersion, data: nil, error: AgentErrorBody(code: code, message: message, hint: hint))
    }
}

public struct AgentEmptyPayload: Codable, Sendable, Equatable {
    public init() {}
}

// MARK: - Health & Capabilities

public struct AgentPermissionsDTO: Codable, Sendable, Equatable {
    public let enabled: Bool
    public let readOnly: Bool
    public let allowExport: Bool
    public let allowWrite: Bool

    public init(enabled: Bool, readOnly: Bool, allowExport: Bool, allowWrite: Bool) {
        self.enabled = enabled
        self.readOnly = readOnly
        self.allowExport = allowExport
        self.allowWrite = allowWrite
    }
}

public struct AgentLibraryStatsDTO: Codable, Sendable, Equatable {
    public let totalAssets: Int
    public let images: Int
    public let videos: Int
    public let links: Int
    public let other: Int
    public let folders: Int
    public let smartFolders: Int
    public let inspirationSites: Int
    public let trashedAssets: Int
    public let selectedAssets: Int

    public init(
        totalAssets: Int,
        images: Int,
        videos: Int,
        links: Int,
        other: Int,
        folders: Int,
        smartFolders: Int,
        inspirationSites: Int,
        trashedAssets: Int,
        selectedAssets: Int
    ) {
        self.totalAssets = totalAssets
        self.images = images
        self.videos = videos
        self.links = links
        self.other = other
        self.folders = folders
        self.smartFolders = smartFolders
        self.inspirationSites = inspirationSites
        self.trashedAssets = trashedAssets
        self.selectedAssets = selectedAssets
    }
}

public struct AgentToolAvailabilityDTO: Codable, Sendable, Equatable {
    public let avFoundation: Bool
    public let vision: Bool
    public let ffmpegAvailable: Bool
    public let ffprobeAvailable: Bool
    public let cliInstalled: Bool
    public let cliPath: String

    public init(
        avFoundation: Bool,
        vision: Bool,
        ffmpegAvailable: Bool,
        ffprobeAvailable: Bool,
        cliInstalled: Bool,
        cliPath: String
    ) {
        self.avFoundation = avFoundation
        self.vision = vision
        self.ffmpegAvailable = ffmpegAvailable
        self.ffprobeAvailable = ffprobeAvailable
        self.cliInstalled = cliInstalled
        self.cliPath = cliPath
    }
}

public struct AgentHealthDTO: Codable, Sendable, Equatable {
    public let app: String
    public let appVersion: String
    public let apiVersion: String
    public let `protocol`: String
    public let running: Bool
    public let pid: Int32
    public let bindHost: String
    public let port: UInt16
    public let libraryPath: String
    public let libraryExists: Bool
    public let storeExists: Bool
    public let permissions: AgentPermissionsDTO
    public let stats: AgentLibraryStatsDTO
    public let tools: AgentToolAvailabilityDTO

    public init(
        app: String,
        appVersion: String,
        apiVersion: String,
        protocol: String,
        running: Bool,
        pid: Int32,
        bindHost: String,
        port: UInt16,
        libraryPath: String,
        libraryExists: Bool,
        storeExists: Bool,
        permissions: AgentPermissionsDTO,
        stats: AgentLibraryStatsDTO,
        tools: AgentToolAvailabilityDTO
    ) {
        self.app = app
        self.appVersion = appVersion
        self.apiVersion = apiVersion
        self.protocol = `protocol`
        self.running = running
        self.pid = pid
        self.bindHost = bindHost
        self.port = port
        self.libraryPath = libraryPath
        self.libraryExists = libraryExists
        self.storeExists = storeExists
        self.permissions = permissions
        self.stats = stats
        self.tools = tools
    }
}

// MARK: - Folders & Smart Folders

public struct AgentFolderRefDTO: Codable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let path: String

    public init(id: String, name: String, path: String) {
        self.id = id
        self.name = name
        self.path = path
    }
}

public struct AgentFolderDTO: Codable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let parentId: String?
    public let depth: Int
    public let path: String
    public let itemCount: Int
    public let recursiveItemCount: Int
    public let symbolName: String
    public let colorHex: String
    public let sortIndex: Int
    public let palette: [String]
    public let createdAt: String

    public init(
        id: String,
        name: String,
        parentId: String?,
        depth: Int,
        path: String,
        itemCount: Int,
        recursiveItemCount: Int,
        symbolName: String,
        colorHex: String,
        sortIndex: Int,
        palette: [String],
        createdAt: String
    ) {
        self.id = id
        self.name = name
        self.parentId = parentId
        self.depth = depth
        self.path = path
        self.itemCount = itemCount
        self.recursiveItemCount = recursiveItemCount
        self.symbolName = symbolName
        self.colorHex = colorHex
        self.sortIndex = sortIndex
        self.palette = palette
        self.createdAt = createdAt
    }
}

public struct AgentSmartFolderDTO: Codable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let symbolName: String
    public let colorHex: String
    public let matchCount: Int
    public let keyword: String
    public let kind: String
    public let requiredTag: String
    public let minRating: Int

    public init(
        id: String,
        name: String,
        symbolName: String,
        colorHex: String,
        matchCount: Int,
        keyword: String,
        kind: String,
        requiredTag: String,
        minRating: Int
    ) {
        self.id = id
        self.name = name
        self.symbolName = symbolName
        self.colorHex = colorHex
        self.matchCount = matchCount
        self.keyword = keyword
        self.kind = kind
        self.requiredTag = requiredTag
        self.minRating = minRating
    }
}

public struct AgentFoldersResponseDTO: Codable, Sendable, Equatable {
    public let folders: [AgentFolderDTO]
    public let smartFolders: [AgentSmartFolderDTO]
    public let summary: AgentFoldersSummaryDTO

    public init(folders: [AgentFolderDTO], smartFolders: [AgentSmartFolderDTO], summary: AgentFoldersSummaryDTO) {
        self.folders = folders
        self.smartFolders = smartFolders
        self.summary = summary
    }
}

public struct AgentFoldersSummaryDTO: Codable, Sendable, Equatable {
    public let allItems: Int
    public let uncategorized: Int
    public let untagged: Int
    public let trash: Int
    public let inspirationSites: Int

    public init(allItems: Int, uncategorized: Int, untagged: Int, trash: Int, inspirationSites: Int) {
        self.allItems = allItems
        self.uncategorized = uncategorized
        self.untagged = untagged
        self.trash = trash
        self.inspirationSites = inspirationSites
    }
}

// MARK: - Assets

public struct AgentAssetDTO: Codable, Sendable, Equatable {
    public let id: String
    public let name: String
    public let displayName: String
    public let kind: String
    public let fileExtension: String
    public let filePath: String
    public let fileExists: Bool
    public let thumbnailPath: String?
    public let fileSize: Int64
    public let width: Int
    public let height: Int
    public let aspectRatio: Double?
    public let orientation: String
    public let durationSeconds: Double
    public let durationText: String?
    public let rating: Int
    public let tags: [String]
    public let note: String
    public let dominantColors: [String]
    public let visionLabels: [String]
    public let sourceUrl: String
    public let mediaUrl: String
    public let linkUrl: String
    public let linkDomain: String?
    public let platform: String
    public let sourceName: String?
    public let uploader: String
    public let folder: AgentFolderRefDTO?
    public let folders: [AgentFolderRefDTO]
    public let addedAt: String
    public let contentCreatedAt: String?
    public let contentModifiedAt: String?
    public let isTrashed: Bool

    public init(
        id: String,
        name: String,
        displayName: String,
        kind: String,
        fileExtension: String,
        filePath: String,
        fileExists: Bool,
        thumbnailPath: String?,
        fileSize: Int64,
        width: Int,
        height: Int,
        aspectRatio: Double?,
        orientation: String,
        durationSeconds: Double,
        durationText: String?,
        rating: Int,
        tags: [String],
        note: String,
        dominantColors: [String],
        visionLabels: [String],
        sourceUrl: String,
        mediaUrl: String,
        linkUrl: String,
        linkDomain: String?,
        platform: String,
        sourceName: String?,
        uploader: String,
        folder: AgentFolderRefDTO?,
        folders: [AgentFolderRefDTO],
        addedAt: String,
        contentCreatedAt: String?,
        contentModifiedAt: String?,
        isTrashed: Bool
    ) {
        self.id = id
        self.name = name
        self.displayName = displayName
        self.kind = kind
        self.fileExtension = fileExtension
        self.filePath = filePath
        self.fileExists = fileExists
        self.thumbnailPath = thumbnailPath
        self.fileSize = fileSize
        self.width = width
        self.height = height
        self.aspectRatio = aspectRatio
        self.orientation = orientation
        self.durationSeconds = durationSeconds
        self.durationText = durationText
        self.rating = rating
        self.tags = tags
        self.note = note
        self.dominantColors = dominantColors
        self.visionLabels = visionLabels
        self.sourceUrl = sourceUrl
        self.mediaUrl = mediaUrl
        self.linkUrl = linkUrl
        self.linkDomain = linkDomain
        self.platform = platform
        self.sourceName = sourceName
        self.uploader = uploader
        self.folder = folder
        self.folders = folders
        self.addedAt = addedAt
        self.contentCreatedAt = contentCreatedAt
        self.contentModifiedAt = contentModifiedAt
        self.isTrashed = isTrashed
    }
}

public struct AgentSearchResponseDTO: Codable, Sendable, Equatable {
    public let query: String
    public let total: Int
    public let offset: Int
    public let limit: Int
    public let hasMore: Bool
    public let items: [AgentAssetDTO]

    public init(query: String, total: Int, offset: Int, limit: Int, hasMore: Bool, items: [AgentAssetDTO]) {
        self.query = query
        self.total = total
        self.offset = offset
        self.limit = limit
        self.hasMore = hasMore
        self.items = items
    }
}

public struct AgentInspirationSiteDTO: Codable, Sendable, Equatable {
    public let id: String
    public let title: String
    public let url: String
    public let subtitle: String
    public let categoryTag: String
    public let note: String
    public let tags: [String]
    public let rating: Int
    public let isFavorite: Bool

    public init(
        id: String,
        title: String,
        url: String,
        subtitle: String,
        categoryTag: String,
        note: String,
        tags: [String],
        rating: Int,
        isFavorite: Bool
    ) {
        self.id = id
        self.title = title
        self.url = url
        self.subtitle = subtitle
        self.categoryTag = categoryTag
        self.note = note
        self.tags = tags
        self.rating = rating
        self.isFavorite = isFavorite
    }
}

public struct AgentSelectionResponseDTO: Codable, Sendable, Equatable {
    public let view: String
    public let activeFolder: AgentFolderRefDTO?
    public let searchText: String
    public let selectedCount: Int
    public let items: [AgentAssetDTO]
    public let selectedSite: AgentInspirationSiteDTO?

    public init(
        view: String,
        activeFolder: AgentFolderRefDTO?,
        searchText: String,
        selectedCount: Int,
        items: [AgentAssetDTO],
        selectedSite: AgentInspirationSiteDTO?
    ) {
        self.view = view
        self.activeFolder = activeFolder
        self.searchText = searchText
        self.selectedCount = selectedCount
        self.items = items
        self.selectedSite = selectedSite
    }
}

// MARK: - Similar Assets

public struct AgentSimilarItemDTO: Codable, Sendable, Equatable {
    public let score: Double
    public let reasons: [String]
    public let asset: AgentAssetDTO

    public init(score: Double, reasons: [String], asset: AgentAssetDTO) {
        self.score = score
        self.reasons = reasons
        self.asset = asset
    }
}

public struct AgentSimilarResponseDTO: Codable, Sendable, Equatable {
    public let sourceAssetId: String
    public let sourceName: String
    public let strategy: [String]
    public let count: Int
    public let items: [AgentSimilarItemDTO]

    public init(sourceAssetId: String, sourceName: String, strategy: [String], count: Int, items: [AgentSimilarItemDTO]) {
        self.sourceAssetId = sourceAssetId
        self.sourceName = sourceName
        self.strategy = strategy
        self.count = count
        self.items = items
    }
}

// MARK: - Video Keyframes

public struct AgentVideoKeyframeDTO: Codable, Sendable, Equatable {
    public let index: Int
    public let timestampSeconds: Double
    public let timestampText: String
    public let path: String
    public let width: Int
    public let height: Int
    public let mimeType: String
    public let bytes: Int
    public let base64: String?

    public init(
        index: Int,
        timestampSeconds: Double,
        timestampText: String,
        path: String,
        width: Int,
        height: Int,
        mimeType: String,
        bytes: Int,
        base64: String? = nil
    ) {
        self.index = index
        self.timestampSeconds = timestampSeconds
        self.timestampText = timestampText
        self.path = path
        self.width = width
        self.height = height
        self.mimeType = mimeType
        self.bytes = bytes
        self.base64 = base64
    }
}

public struct AgentKeyframesResponseDTO: Codable, Sendable, Equatable {
    public let assetId: String
    public let name: String
    public let durationSeconds: Double
    public let width: Int
    public let height: Int
    public let engine: String
    public let cacheDirectory: String
    public let frames: [AgentVideoKeyframeDTO]

    public init(
        assetId: String,
        name: String,
        durationSeconds: Double,
        width: Int,
        height: Int,
        engine: String,
        cacheDirectory: String,
        frames: [AgentVideoKeyframeDTO]
    ) {
        self.assetId = assetId
        self.name = name
        self.durationSeconds = durationSeconds
        self.width = width
        self.height = height
        self.engine = engine
        self.cacheDirectory = cacheDirectory
        self.frames = frames
    }
}

// MARK: - Export & Import

public struct AgentExportRequestDTO: Codable, Sendable, Equatable {
    public let assetIds: [String]?
    public let useSelection: Bool?
    public let destinationDir: String?
    public let preserveFilenames: Bool?
    public let includeMetadataJson: Bool?
    public let overwrite: Bool?

    public init(
        assetIds: [String]? = nil,
        useSelection: Bool? = nil,
        destinationDir: String? = nil,
        preserveFilenames: Bool? = nil,
        includeMetadataJson: Bool? = nil,
        overwrite: Bool? = nil
    ) {
        self.assetIds = assetIds
        self.useSelection = useSelection
        self.destinationDir = destinationDir
        self.preserveFilenames = preserveFilenames
        self.includeMetadataJson = includeMetadataJson
        self.overwrite = overwrite
    }
}

public struct AgentExportItemDTO: Codable, Sendable, Equatable {
    public let assetId: String
    public let name: String
    public let sourcePath: String?
    public let exportedPath: String?
    public let fileSize: Int64
    public let ok: Bool
    public let error: String?

    public init(
        assetId: String,
        name: String,
        sourcePath: String?,
        exportedPath: String?,
        fileSize: Int64,
        ok: Bool,
        error: String?
    ) {
        self.assetId = assetId
        self.name = name
        self.sourcePath = sourcePath
        self.exportedPath = exportedPath
        self.fileSize = fileSize
        self.ok = ok
        self.error = error
    }
}

public struct AgentExportResponseDTO: Codable, Sendable, Equatable {
    public let destinationDir: String
    public let exportedCount: Int
    public let skippedCount: Int
    public let manifestPath: String?
    public let items: [AgentExportItemDTO]

    public init(
        destinationDir: String,
        exportedCount: Int,
        skippedCount: Int,
        manifestPath: String?,
        items: [AgentExportItemDTO]
    ) {
        self.destinationDir = destinationDir
        self.exportedCount = exportedCount
        self.skippedCount = skippedCount
        self.manifestPath = manifestPath
        self.items = items
    }
}

public struct AgentImportRequestDTO: Codable, Sendable, Equatable {
    public let paths: [String]?
    public let imageUrl: String?
    public let pageUrl: String?
    public let linkUrl: String?
    public let title: String?
    public let folderId: String?
    public let folderName: String?
    public let tags: [String]?
    public let note: String?
    public let rating: Int?
    public let sourceUrl: String?

    public init(
        paths: [String]? = nil,
        imageUrl: String? = nil,
        pageUrl: String? = nil,
        linkUrl: String? = nil,
        title: String? = nil,
        folderId: String? = nil,
        folderName: String? = nil,
        tags: [String]? = nil,
        note: String? = nil,
        rating: Int? = nil,
        sourceUrl: String? = nil
    ) {
        self.paths = paths
        self.imageUrl = imageUrl
        self.pageUrl = pageUrl
        self.linkUrl = linkUrl
        self.title = title
        self.folderId = folderId
        self.folderName = folderName
        self.tags = tags
        self.note = note
        self.rating = rating
        self.sourceUrl = sourceUrl
    }
}

public struct AgentImportItemDTO: Codable, Sendable, Equatable {
    public let ok: Bool
    public let duplicate: Bool
    public let assetId: String?
    public let name: String?
    public let kind: String?
    public let folder: String?
    public let path: String?
    public let error: String?

    public init(
        ok: Bool,
        duplicate: Bool,
        assetId: String?,
        name: String?,
        kind: String?,
        folder: String?,
        path: String?,
        error: String?
    ) {
        self.ok = ok
        self.duplicate = duplicate
        self.assetId = assetId
        self.name = name
        self.kind = kind
        self.folder = folder
        self.path = path
        self.error = error
    }
}

public struct AgentImportResponseDTO: Codable, Sendable, Equatable {
    public let importedCount: Int
    public let duplicateCount: Int
    public let skippedCount: Int
    public let items: [AgentImportItemDTO]

    public init(importedCount: Int, duplicateCount: Int, skippedCount: Int, items: [AgentImportItemDTO]) {
        self.importedCount = importedCount
        self.duplicateCount = duplicateCount
        self.skippedCount = skippedCount
        self.items = items
    }
}
