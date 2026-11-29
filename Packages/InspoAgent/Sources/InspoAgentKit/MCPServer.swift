import Foundation
import InspoCore

/// Standard Model Context Protocol (MCP) JSON-RPC 2.0 server over stdio.
/// Strictly writes ONLY newline-delimited JSON-RPC responses to stdout; diagnostics go to stderr.
public final class MCPServer: @unchecked Sendable {
    private let client: AgentClient
    private let serverVersion: String

    public init(client: AgentClient, serverVersion: String = "1.0.0") {
        self.client = client
        self.serverVersion = serverVersion
    }

    /// Runs the stdio JSON-RPC loop until stdin reaches EOF.
    public func runStdio() async {
        // Ensure unbuffered stdout so MCP clients receive responses immediately.
        setbuf(stdout, nil)

        while let line = readLine(strippingNewline: true) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { continue }

            guard let data = trimmed.data(using: .utf8) else { continue }
            if let responseData = await handleMessageData(data),
               let output = String(data: responseData, encoding: .utf8) {
                FileHandle.standardOutput.write(Data((output + "\n").utf8))
            }
        }
    }

    /// Processes a single JSON-RPC 2.0 request/notification payload and returns the JSON response
    /// (or `nil` for notifications that expect no reply). Public for direct unit testing.
    public func handleMessageData(_ data: Data) async -> Data? {
        guard let rawObject = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return makeErrorResponse(id: NSNull(), code: -32700, message: "Parse error: invalid JSON")
        }

        let method = rawObject["method"] as? String ?? ""
        let idValue = rawObject["id"] // nil => JSON-RPC notification
        let params = (rawObject["params"] as? [String: Any]) ?? [:]

        // Notifications have no `id` and MUST NOT receive a response.
        if idValue == nil {
            return nil
        }
        let id: Any = idValue ?? NSNull()

        switch method {
        case "initialize":
            let requestedVersion = params["protocolVersion"] as? String ?? AgentProtocol.mcpProtocolVersion
            let negotiatedVersion = AgentProtocol.supportedMCPProtocolVersions.contains(requestedVersion)
                ? requestedVersion
                : AgentProtocol.mcpProtocolVersion

            let result: [String: Any] = [
                "protocolVersion": negotiatedVersion,
                "capabilities": [
                    "tools": ["listChanged": false],
                    "resources": ["listChanged": false]
                ],
                "serverInfo": [
                    "name": "inspot",
                    "version": serverVersion
                ],
                "instructions": """
                INSPOT local visual asset library (macOS, loopback-only 127.0.0.1).
                Start with `inspot_get_selection` when the user refers to "this/selected" assets, or `inspot_search_assets` / `inspot_list_folders` to explore the library.
                Default mode is read-only. Only call `inspot_import_assets` when the user explicitly asks to import items into INSPOT.
                """
            ]
            return makeSuccessResponse(id: id, result: result)

        case "ping":
            return makeSuccessResponse(id: id, result: [:])

        case "tools/list":
            return makeSuccessResponse(id: id, result: ["tools": toolDefinitions()])

        case "tools/call":
            guard let toolName = params["name"] as? String, !toolName.isEmpty else {
                return makeErrorResponse(id: id, code: -32602, message: "Missing tool 'name' parameter")
            }
            let arguments = (params["arguments"] as? [String: Any]) ?? [:]
            let result = await callTool(name: toolName, arguments: arguments)
            return makeSuccessResponse(id: id, result: result)

        case "resources/list":
            return makeSuccessResponse(id: id, result: ["resources": resourceDefinitions()])

        case "resources/read":
            guard let uri = params["uri"] as? String, !uri.isEmpty else {
                return makeErrorResponse(id: id, code: -32602, message: "Missing resource 'uri' parameter")
            }
            return await readResource(id: id, uri: uri)

        default:
            return makeErrorResponse(id: id, code: -32601, message: "Method not found: \(method)")
        }
    }

    // MARK: - Tool Catalog

    public func toolDefinitions() -> [[String: Any]] {
        var tools: [[String: Any]] = [
            [
                "name": "inspot_health",
                "description": "Check INSPOT connection health, API version, library path, item counts, and active permission policy (read-only vs write-authorized).",
                "inputSchema": [
                    "type": "object",
                    "properties": [:],
                    "additionalProperties": false
                ],
                "annotations": [
                    "readOnlyHint": true,
                    "destructiveHint": false,
                    "idempotentHint": true,
                    "openWorldHint": false
                ]
            ],
            [
                "name": "inspot_list_folders",
                "description": "List INSPOT nested folders, smart folders, dominant folder color palettes, and library summary counts.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "includeSmartFolders": [
                            "type": "boolean",
                            "description": "Include smart folders and their match counts (default: true)."
                        ]
                    ],
                    "additionalProperties": false
                ],
                "annotations": [
                    "readOnlyHint": true,
                    "destructiveHint": false,
                    "idempotentHint": true,
                    "openWorldHint": false
                ]
            ],
            [
                "name": "inspot_search_assets",
                "description": "Search INSPOT local assets across names, notes, tags, Apple Vision labels, dominant colors (English/Chinese/hex), platforms, formats, ratings, orientations, and folders.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "query": ["type": "string", "description": "Multi-word AND query (names, notes, tags, Vision labels, color names/hex, ratings like '5star')."],
                        "kind": ["type": "string", "enum": ["all", "image", "svg", "video", "link", "design", "font"], "description": "Asset kind filter."],
                        "folder": ["type": "string", "description": "Folder UUID, folder name, or folder path (e.g. 'Design Inspo / UI')."],
                        "includeSubfolders": ["type": "boolean", "description": "When filtering by folder, include descendant subfolders (default: true)."],
                        "tags": ["type": "array", "items": ["type": "string"], "description": "Require all listed tags (case-insensitive)."],
                        "color": ["type": "string", "description": "Hex color (e.g. '#FF5500') or color name (e.g. 'blue', '红色')."],
                        "platform": ["type": "string", "description": "Source platform/domain filter (e.g. 'pinterest', 'behance', 'dribbble', 'unsplash')."],
                        "format": ["type": "string", "description": "File extension filter (e.g. 'png', 'jpg', 'mp4', 'webp', 'svg')."],
                        "orientation": ["type": "string", "enum": ["all", "landscape", "portrait", "square"]],
                        "minRating": ["type": "integer", "minimum": 0, "maximum": 5],
                        "sort": ["type": "string", "enum": ["dateAdded", "name", "size", "rating"]],
                        "order": ["type": "string", "enum": ["desc", "asc"]],
                        "limit": ["type": "integer", "minimum": 1, "maximum": 200, "description": "Max items per page (default: 30)."],
                        "offset": ["type": "integer", "minimum": 0],
                        "includeTrashed": ["type": "boolean", "description": "Include items in Trash (default: false)."]
                    ],
                    "additionalProperties": false
                ],
                "annotations": [
                    "readOnlyHint": true,
                    "destructiveHint": false,
                    "idempotentHint": true,
                    "openWorldHint": false
                ]
            ],
            [
                "name": "inspot_get_selection",
                "description": "Read the assets (or inspiration site) currently selected by the user in the INSPOT window, plus active sidebar view and search text.",
                "inputSchema": [
                    "type": "object",
                    "properties": [:],
                    "additionalProperties": false
                ],
                "annotations": [
                    "readOnlyHint": true,
                    "destructiveHint": false,
                    "idempotentHint": true,
                    "openWorldHint": false
                ]
            ],
            [
                "name": "inspot_get_asset",
                "description": "Get complete metadata, resolved local file path, thumbnail path, dominant colors, Vision labels, source URL, and folder memberships for a specific asset ID.",
                "inputSchema": [
                    "type": "object",
                    "required": ["id"],
                    "properties": [
                        "id": ["type": "string", "description": "Asset UUID (or unambiguous UUID prefix)."],
                        "ensureThumbnail": ["type": "boolean", "description": "Generate and cache thumbnail on disk if not yet cached (default: false)."]
                    ],
                    "additionalProperties": false
                ],
                "annotations": [
                    "readOnlyHint": true,
                    "destructiveHint": false,
                    "idempotentHint": true,
                    "openWorldHint": false
                ]
            ],
            [
                "name": "inspot_find_similar",
                "description": "Find visually and semantically similar assets in the local library using on-device Apple Vision feature prints, dominant color palette proximity, Vision labels, tags, and folder context.",
                "inputSchema": [
                    "type": "object",
                    "required": ["id"],
                    "properties": [
                        "id": ["type": "string", "description": "Source asset UUID."],
                        "limit": ["type": "integer", "minimum": 1, "maximum": 50, "description": "Maximum similar results (default: 10)."],
                        "kind": ["type": "string", "enum": ["all", "same", "image", "video", "svg", "design"], "description": "Restrict similar candidates by kind (default: all)."]
                    ],
                    "additionalProperties": false
                ],
                "annotations": [
                    "readOnlyHint": true,
                    "destructiveHint": false,
                    "idempotentHint": true,
                    "openWorldHint": false
                ]
            ],
            [
                "name": "inspot_get_video_keyframes",
                "description": "Extract keyframes from a local video asset using native AVFoundation (with ffmpeg fallback). Returns local image file paths and optionally inline MCP image blocks for visual inspection.",
                "inputSchema": [
                    "type": "object",
                    "required": ["id"],
                    "properties": [
                        "id": ["type": "string", "description": "Video asset UUID."],
                        "count": ["type": "integer", "minimum": 1, "maximum": 16, "description": "Number of evenly spaced keyframes to extract (default: 6)."],
                        "timestamps": ["type": "array", "items": ["type": "number"], "description": "Optional explicit timestamps in seconds (overrides count)."],
                        "maxWidth": ["type": "integer", "minimum": 160, "maximum": 1920, "description": "Max frame width in pixels (default: 640)."],
                        "format": ["type": "string", "enum": ["jpeg", "png"], "description": "Image format (default: jpeg)."],
                        "includeImages": ["type": "boolean", "description": "Also return inline MCP image content blocks so multimodal models can view frames directly (default: false)."]
                    ],
                    "additionalProperties": false
                ],
                "annotations": [
                    "readOnlyHint": true,
                    "destructiveHint": false,
                    "idempotentHint": true,
                    "openWorldHint": false
                ]
            ],
            [
                "name": "inspot_export_assets",
                "description": "Non-destructively copy one or more assets (or the current selection) to a local directory, optionally alongside a manifest.json metadata file.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "assetIds": ["type": "array", "items": ["type": "string"], "description": "List of asset UUIDs to export."],
                        "useSelection": ["type": "boolean", "description": "Export currently selected assets in INSPOT."],
                        "destinationDir": ["type": "string", "description": "Target local directory path (defaults to ~/Library/Application Support/INSPOT/AgentExports/export-<timestamp>)."],
                        "preserveFilenames": ["type": "boolean", "description": "Keep human-readable asset filenames (default: true)."],
                        "includeMetadataJson": ["type": "boolean", "description": "Write manifest.json with full asset metadata into destinationDir (default: false)."],
                        "overwrite": ["type": "boolean", "description": "Overwrite existing files instead of appending numeric suffixes (default: false)."]
                    ],
                    "additionalProperties": false
                ],
                "annotations": [
                    "readOnlyHint": false,
                    "destructiveHint": false,
                    "idempotentHint": false,
                    "openWorldHint": false
                ]
            ]
        ]

        if !client.settings.readOnlyMode {
            tools.append([
                "name": "inspot_import_assets",
                "description": "Import local files, a web image URL, or a link bookmark into INSPOT. REQUIRES explicit Write Authorization in INSPOT Settings -> Agent Connect (disabled by default).",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "paths": ["type": "array", "items": ["type": "string"], "description": "Local file paths to copy and import into the library."],
                        "imageUrl": ["type": "string", "description": "Web image URL to download (auto-upgraded for Pinterest/Behance) and import."],
                        "pageUrl": ["type": "string", "description": "Optional source webpage URL for imageUrl."],
                        "linkUrl": ["type": "string", "description": "Webpage URL to save as a link asset."],
                        "title": ["type": "string", "description": "Optional preferred title/name."],
                        "folderId": ["type": "string", "description": "Optional destination folder UUID."],
                        "folderName": ["type": "string", "description": "Optional destination folder name or path."],
                        "tags": ["type": "array", "items": ["type": "string"], "description": "Optional tags to apply."],
                        "note": ["type": "string", "description": "Optional note text."],
                        "rating": ["type": "integer", "minimum": 0, "maximum": 5],
                        "sourceUrl": ["type": "string", "description": "Optional provenance source URL."]
                    ],
                    "additionalProperties": false
                ],
                "annotations": [
                    "readOnlyHint": false,
                    "destructiveHint": false,
                    "idempotentHint": false,
                    "openWorldHint": false
                ]
            ])
        }

        return tools
    }

    // MARK: - Tool Execution (shared AgentClient logic; supports both inspot_* and legacy insposhelf_* names)

    private func callTool(name: String, arguments: [String: Any]) async -> [String: Any] {
        do {
            switch name {
            case "inspot_health", "insposhelf_health":
                let dto = try await client.health()
                return toolSuccess(dto)

            case "inspot_list_folders", "insposhelf_list_folders":
                let includeSmart = (arguments["includeSmartFolders"] as? Bool) ?? true
                let dto = try await client.listFolders(includeSmartFolders: includeSmart)
                return toolSuccess(dto)

            case "inspot_search_assets", "insposhelf_search_assets":
                let params = AgentSearchParams(
                    query: arguments["query"] as? String,
                    kind: arguments["kind"] as? String,
                    folder: arguments["folder"] as? String,
                    includeSubfolders: arguments["includeSubfolders"] as? Bool,
                    tags: (arguments["tags"] as? [String]) ?? [],
                    color: arguments["color"] as? String,
                    platform: arguments["platform"] as? String,
                    format: arguments["format"] as? String,
                    orientation: arguments["orientation"] as? String,
                    minRating: intArg(arguments["minRating"]),
                    sort: arguments["sort"] as? String,
                    order: arguments["order"] as? String,
                    limit: intArg(arguments["limit"]),
                    offset: intArg(arguments["offset"]),
                    includeTrashed: arguments["includeTrashed"] as? Bool
                )
                let dto = try await client.searchAssets(params)
                return toolSuccess(dto)

            case "inspot_get_selection", "insposhelf_get_selection":
                let dto = try await client.getSelection()
                return toolSuccess(dto)

            case "inspot_get_asset", "insposhelf_get_asset":
                guard let id = arguments["id"] as? String, !id.isEmpty else {
                    return toolError(AgentErrorBody(code: "INVALID_ARGUMENT", message: "Missing required parameter 'id'."))
                }
                let ensureThumb = (arguments["ensureThumbnail"] as? Bool) ?? false
                let dto = try await client.getAsset(id: id, ensureThumbnail: ensureThumb)
                return toolSuccess(dto)

            case "inspot_find_similar", "insposhelf_find_similar":
                guard let id = arguments["id"] as? String, !id.isEmpty else {
                    return toolError(AgentErrorBody(code: "INVALID_ARGUMENT", message: "Missing required parameter 'id'."))
                }
                let limit = intArg(arguments["limit"]) ?? 10
                let kind = (arguments["kind"] as? String) ?? "all"
                let dto = try await client.findSimilar(id: id, limit: limit, kind: kind)
                return toolSuccess(dto)

            case "inspot_get_video_keyframes", "insposhelf_get_video_keyframes":
                guard let id = arguments["id"] as? String, !id.isEmpty else {
                    return toolError(AgentErrorBody(code: "INVALID_ARGUMENT", message: "Missing required parameter 'id'."))
                }
                let count = intArg(arguments["count"]) ?? 6
                let maxWidth = intArg(arguments["maxWidth"]) ?? 640
                let format = (arguments["format"] as? String) ?? "jpeg"
                let includeImages = (arguments["includeImages"] as? Bool) ?? false
                let timestamps: [Double]? = (arguments["timestamps"] as? [Any])?.compactMap { val in
                    if let d = val as? Double { return d }
                    if let i = val as? Int { return Double(i) }
                    return nil
                }

                let dto = try await client.getVideoKeyframes(
                    id: id,
                    count: count,
                    timestamps: timestamps,
                    maxWidth: maxWidth,
                    format: format,
                    includeBase64: includeImages
                )

                // Strip base64 from the JSON text summary so the text block stays clean and concise.
                let strippedFrames = dto.frames.map { f in
                    AgentVideoKeyframeDTO(
                        index: f.index,
                        timestampSeconds: f.timestampSeconds,
                        timestampText: f.timestampText,
                        path: f.path,
                        width: f.width,
                        height: f.height,
                        mimeType: f.mimeType,
                        bytes: f.bytes,
                        base64: nil
                    )
                }
                let cleanDTO = AgentKeyframesResponseDTO(
                    assetId: dto.assetId,
                    name: dto.name,
                    durationSeconds: dto.durationSeconds,
                    width: dto.width,
                    height: dto.height,
                    engine: dto.engine,
                    cacheDirectory: dto.cacheDirectory,
                    frames: strippedFrames
                )

                var content: [[String: Any]] = [
                    ["type": "text", "text": encodeJSONString(cleanDTO)]
                ]
                if includeImages {
                    for frame in dto.frames {
                        if let b64 = frame.base64, !b64.isEmpty {
                            content.append([
                                "type": "image",
                                "data": b64,
                                "mimeType": frame.mimeType
                            ])
                        }
                    }
                }
                var out: [String: Any] = ["content": content, "isError": false]
                if let structured = toJSONObject(cleanDTO) {
                    out["structuredContent"] = structured
                }
                return out

            case "inspot_export_assets", "insposhelf_export_assets":
                let req = AgentExportRequestDTO(
                    assetIds: arguments["assetIds"] as? [String],
                    useSelection: arguments["useSelection"] as? Bool,
                    destinationDir: arguments["destinationDir"] as? String,
                    preserveFilenames: arguments["preserveFilenames"] as? Bool,
                    includeMetadataJson: arguments["includeMetadataJson"] as? Bool,
                    overwrite: arguments["overwrite"] as? Bool
                )
                let dto = try await client.exportAssets(req)
                return toolSuccess(dto)

            case "inspot_import_assets", "insposhelf_import_assets":
                let req = AgentImportRequestDTO(
                    paths: arguments["paths"] as? [String],
                    imageUrl: arguments["imageUrl"] as? String,
                    pageUrl: arguments["pageUrl"] as? String,
                    linkUrl: arguments["linkUrl"] as? String,
                    title: arguments["title"] as? String,
                    folderId: arguments["folderId"] as? String,
                    folderName: arguments["folderName"] as? String,
                    tags: arguments["tags"] as? [String],
                    note: arguments["note"] as? String,
                    rating: intArg(arguments["rating"]),
                    sourceUrl: arguments["sourceUrl"] as? String
                )
                let dto = try await client.importAssets(req)
                return toolSuccess(dto)

            default:
                return toolError(AgentErrorBody(code: "UNKNOWN_TOOL", message: "Unknown tool: \(name)"))
            }
        } catch let err as AgentClientError {
            return toolError(err.errorBody)
        } catch {
            return toolError(AgentErrorBody(code: "INTERNAL_ERROR", message: error.localizedDescription))
        }
    }

    // MARK: - Resources

    private func resourceDefinitions() -> [[String: Any]] {
        [
            [
                "uri": "inspot://health",
                "name": "INSPOT Health & Permissions",
                "description": "Live status, library stats, and permission policy of the local INSPOT instance.",
                "mimeType": "application/json"
            ],
            [
                "uri": "inspot://folders",
                "name": "INSPOT Folder Tree",
                "description": "All nested folders, smart folders, and library summary counts.",
                "mimeType": "application/json"
            ],
            [
                "uri": "inspot://selection",
                "name": "INSPOT Current Selection",
                "description": "Currently selected assets and active view in the INSPOT app window.",
                "mimeType": "application/json"
            ]
        ]
    }

    private func readResource(id: Any, uri: String) async -> Data? {
        do {
            let jsonText: String
            switch uri {
            case "inspot://health", "insposhelf://health":
                jsonText = encodeJSONString(try await client.health())
            case "inspot://folders", "insposhelf://folders":
                jsonText = encodeJSONString(try await client.listFolders())
            case "inspot://selection", "insposhelf://selection":
                jsonText = encodeJSONString(try await client.getSelection())
            default:
                return makeErrorResponse(id: id, code: -32602, message: "Unknown resource URI: \(uri)")
            }

            let result: [String: Any] = [
                "contents": [
                    [
                        "uri": uri,
                        "mimeType": "application/json",
                        "text": jsonText
                    ]
                ]
            ]
            return makeSuccessResponse(id: id, result: result)
        } catch let err as AgentClientError {
            return makeErrorResponse(id: id, code: -32000, message: err.errorBody.message)
        } catch {
            return makeErrorResponse(id: id, code: -32000, message: error.localizedDescription)
        }
    }

    // MARK: - JSON-RPC Framing Helpers

    private func toolSuccess<T: Encodable>(_ value: T) -> [String: Any] {
        var result: [String: Any] = [
            "content": [
                ["type": "text", "text": encodeJSONString(value)]
            ],
            "isError": false
        ]
        if let structured = toJSONObject(value) {
            result["structuredContent"] = structured
        }
        return result
    }

    private func toolError(_ error: AgentErrorBody) -> [String: Any] {
        let payload = AgentEnvelope<AgentEmptyPayload>.failure(
            code: error.code,
            message: error.message,
            hint: error.hint
        )
        return [
            "content": [
                ["type": "text", "text": encodeJSONString(payload)]
            ],
            "isError": true
        ]
    }

    private func encodeJSONString<T: Encodable>(_ value: T) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(value),
              let text = String(data: data, encoding: .utf8)
        else { return "{}" }
        return text
    }

    private func toJSONObject<T: Encodable>(_ value: T) -> Any? {
        guard let data = try? JSONEncoder().encode(value) else { return nil }
        return try? JSONSerialization.jsonObject(with: data)
    }

    private func intArg(_ value: Any?) -> Int? {
        if let i = value as? Int { return i }
        if let d = value as? Double { return Int(d) }
        if let s = value as? String { return Int(s) }
        return nil
    }

    private func makeSuccessResponse(id: Any, result: [String: Any]) -> Data? {
        let body: [String: Any] = [
            "jsonrpc": "2.0",
            "id": id,
            "result": result
        ]
        return try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
    }

    private func makeErrorResponse(id: Any, code: Int, message: String) -> Data? {
        let body: [String: Any] = [
            "jsonrpc": "2.0",
            "id": id,
            "error": [
                "code": code,
                "message": message
            ]
        ]
        return try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
    }
}
