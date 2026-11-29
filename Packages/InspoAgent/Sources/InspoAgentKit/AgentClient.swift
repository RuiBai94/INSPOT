import Foundation
import InspoCore

public enum AgentClientError: Error, Sendable, Equatable {
    case nonLoopbackHost(String)
    case appUnreachable(host: String, port: UInt16, underlying: String)
    case readOnlyBlocked(message: String)
    case apiError(statusCode: Int, body: AgentErrorBody)
    case invalidResponse(String)
    case usage(String)

    public var errorBody: AgentErrorBody {
        switch self {
        case .nonLoopbackHost(let host):
            return AgentErrorBody(
                code: "NON_LOOPBACK_HOST",
                message: "Refusing to connect to non-loopback host '\(host)'. INSPOT Agent Connect only communicates over 127.0.0.1 / localhost.",
                hint: "Unset INSPO_API_HOST or set it to 127.0.0.1."
            )
        case .appUnreachable(let host, let port, let underlying):
            return AgentErrorBody(
                code: "APP_UNREACHABLE",
                message: "Could not reach INSPOT at http://\(host):\(port) (\(underlying)).",
                hint: "Make sure INSPOT.app is running (open -a INSPOT) and Agent Connect is enabled in Settings."
            )
        case .readOnlyBlocked(let message):
            return AgentErrorBody(
                code: "READ_ONLY_MODE",
                message: message,
                hint: "Remove --read-only / INSPO_READ_ONLY and enable 'Allow Agent Import (Write Access)' in INSPOT Settings -> Agent Connect."
            )
        case .apiError(_, let body):
            return body
        case .invalidResponse(let detail):
            return AgentErrorBody(code: "INVALID_RESPONSE", message: detail)
        case .usage(let detail):
            return AgentErrorBody(code: "INVALID_ARGUMENT", message: detail)
        }
    }

    public var exitCode: Int32 {
        switch self {
        case .usage: return 2
        case .readOnlyBlocked: return 3
        case .apiError(let code, _) where code == 401 || code == 403: return 3
        case .appUnreachable: return 4
        case .nonLoopbackHost: return 3
        case .apiError, .invalidResponse: return 1
        }
    }
}

public struct AgentConnectionSettings: Sendable, Equatable {
    public let host: String
    public let port: UInt16
    public let writeToken: String?
    public let readOnlyMode: Bool
    public let configFilePath: String
    public let configFileFound: Bool

    public init(
        host: String = AgentProtocol.defaultHost,
        port: UInt16 = AgentProtocol.defaultPort,
        writeToken: String? = nil,
        readOnlyMode: Bool = false,
        configFilePath: String = "",
        configFileFound: Bool = false
    ) {
        self.host = host
        self.port = port
        self.writeToken = writeToken
        self.readOnlyMode = readOnlyMode
        self.configFilePath = configFilePath
        self.configFileFound = configFileFound
    }

    public static func discover(
        readOnlyFlag: Bool = false,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) throws -> AgentConnectionSettings {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Application Support")
        let defaultConfigPath = appSupport
            .appending(path: "INSPOT", directoryHint: .isDirectory)
            .appending(path: AgentProtocol.configFileName, directoryHint: .notDirectory)
            .path

        let configPath: String
        if let envCfg = environment["INSPO_AGENT_CONFIG"], !envCfg.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            configPath = (envCfg as NSString).expandingTildeInPath
        } else {
            configPath = defaultConfigPath
        }

        var discovery: AgentDiscoveryConfig? = nil
        var found = false
        if let data = try? Data(contentsOf: URL(fileURLWithPath: configPath)),
           let decoded = try? JSONDecoder().decode(AgentDiscoveryConfig.self, from: data) {
            discovery = decoded
            found = true
        }

        let host = environment["INSPO_API_HOST"]?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            ?? discovery?.host
            ?? AgentProtocol.defaultHost

        guard AgentProtocol.isLoopbackHost(host) else {
            throw AgentClientError.nonLoopbackHost(host)
        }

        let port: UInt16
        if let envPort = environment["INSPO_API_PORT"], let parsed = UInt16(envPort), parsed > 0 {
            port = parsed
        } else if let cfgPort = discovery?.port, cfgPort > 0 {
            port = cfgPort
        } else {
            port = AgentProtocol.defaultPort
        }

        let token = environment["INSPO_AGENT_TOKEN"]?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            ?? discovery?.writeToken.nilIfEmpty

        let envRO = environment["INSPO_READ_ONLY"]?.lowercased()
        let isReadOnly = readOnlyFlag || envRO == "1" || envRO == "true" || envRO == "yes"

        return AgentConnectionSettings(
            host: host,
            port: port,
            writeToken: token,
            readOnlyMode: isReadOnly,
            configFilePath: configPath,
            configFileFound: found
        )
    }
}

public struct AgentSearchParams: Sendable, Equatable {
    public var query: String?
    public var kind: String?
    public var folder: String?
    public var includeSubfolders: Bool?
    public var tags: [String]
    public var color: String?
    public var platform: String?
    public var format: String?
    public var orientation: String?
    public var minRating: Int?
    public var sort: String?
    public var order: String?
    public var limit: Int?
    public var offset: Int?
    public var includeTrashed: Bool?

    public init(
        query: String? = nil,
        kind: String? = nil,
        folder: String? = nil,
        includeSubfolders: Bool? = nil,
        tags: [String] = [],
        color: String? = nil,
        platform: String? = nil,
        format: String? = nil,
        orientation: String? = nil,
        minRating: Int? = nil,
        sort: String? = nil,
        order: String? = nil,
        limit: Int? = nil,
        offset: Int? = nil,
        includeTrashed: Bool? = nil
    ) {
        self.query = query
        self.kind = kind
        self.folder = folder
        self.includeSubfolders = includeSubfolders
        self.tags = tags
        self.color = color
        self.platform = platform
        self.format = format
        self.orientation = orientation
        self.minRating = minRating
        self.sort = sort
        self.order = order
        self.limit = limit
        self.offset = offset
        self.includeTrashed = includeTrashed
    }
}

public struct AgentDoctorCheckDTO: Codable, Sendable, Equatable {
    public let name: String
    public let status: String
    public let detail: String

    public init(name: String, status: String, detail: String) {
        self.name = name
        self.status = status
        self.detail = detail
    }
}

public struct AgentDoctorReportDTO: Codable, Sendable, Equatable {
    public let healthy: Bool
    public let apiVersion: String
    public let endpoint: String
    public let readOnlyClient: Bool
    public let checks: [AgentDoctorCheckDTO]
    public let health: AgentHealthDTO?

    public init(
        healthy: Bool,
        apiVersion: String,
        endpoint: String,
        readOnlyClient: Bool,
        checks: [AgentDoctorCheckDTO],
        health: AgentHealthDTO?
    ) {
        self.healthy = healthy
        self.apiVersion = apiVersion
        self.endpoint = endpoint
        self.readOnlyClient = readOnlyClient
        self.checks = checks
        self.health = health
    }
}

/// Abstract transport so `AgentClient` and `MCPServer` can be cleanly unit-tested without live sockets.
public protocol AgentHTTPTransport: Sendable {
    func send(
        method: String,
        path: String,
        queryItems: [URLQueryItem],
        headers: [String: String],
        body: Data?
    ) async throws -> (statusCode: Int, data: Data)
}

public struct LoopbackURLSessionTransport: AgentHTTPTransport {
    public let host: String
    public let port: UInt16
    private let timeoutSeconds: TimeInterval

    public init(host: String, port: UInt16, timeoutSeconds: TimeInterval = 45) {
        self.host = host
        self.port = port
        self.timeoutSeconds = timeoutSeconds
    }

    public func send(
        method: String,
        path: String,
        queryItems: [URLQueryItem],
        headers: [String: String],
        body: Data?
    ) async throws -> (statusCode: Int, data: Data) {
        guard AgentProtocol.isLoopbackHost(host) else {
            throw AgentClientError.nonLoopbackHost(host)
        }

        var components = URLComponents()
        components.scheme = "http"
        components.host = host
        components.port = Int(port)
        components.path = path
        if !queryItems.isEmpty {
            components.queryItems = queryItems
        }

        guard let url = components.url else {
            throw AgentClientError.usage("Could not construct URL for path \(path)")
        }

        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = timeoutSeconds
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        for (k, v) in headers {
            request.setValue(v, forHTTPHeaderField: k)
        }
        if let body {
            request.httpBody = body
            request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
        }

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = timeoutSeconds
        config.timeoutIntervalForResource = max(60, timeoutSeconds * 2)
        // Never route loopback requests through system HTTP/SOCKS proxies.
        config.connectionProxyDictionary = [:]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw AgentClientError.invalidResponse("Non-HTTP response from loopback server.")
            }
            return (http.statusCode, data)
        } catch let error as AgentClientError {
            throw error
        } catch {
            throw AgentClientError.appUnreachable(host: host, port: port, underlying: error.localizedDescription)
        }
    }
}

/// Shared business client used by BOTH the `inspo-agent` CLI and the `inspo-agent mcp` stdio server.
public struct AgentClient: Sendable {
    public let settings: AgentConnectionSettings
    private let transport: any AgentHTTPTransport

    public init(settings: AgentConnectionSettings, transport: (any AgentHTTPTransport)? = nil) {
        self.settings = settings
        self.transport = transport ?? LoopbackURLSessionTransport(host: settings.host, port: settings.port)
    }

    public func health() async throws -> AgentHealthDTO {
        try await request("GET", path: "/api/v1/health")
    }

    public func listFolders(includeSmartFolders: Bool = true) async throws -> AgentFoldersResponseDTO {
        var items: [URLQueryItem] = []
        if !includeSmartFolders {
            items.append(URLQueryItem(name: "includeSmartFolders", value: "false"))
        }
        return try await request("GET", path: "/api/v1/folders", queryItems: items)
    }

    public func searchAssets(_ params: AgentSearchParams) async throws -> AgentSearchResponseDTO {
        var items: [URLQueryItem] = []
        if let q = params.query?.nilIfEmpty { items.append(URLQueryItem(name: "q", value: q)) }
        if let kind = params.kind?.nilIfEmpty { items.append(URLQueryItem(name: "kind", value: kind)) }
        if let folder = params.folder?.nilIfEmpty { items.append(URLQueryItem(name: "folder", value: folder)) }
        if let includeSub = params.includeSubfolders { items.append(URLQueryItem(name: "includeSubfolders", value: includeSub ? "true" : "false")) }
        if !params.tags.isEmpty { items.append(URLQueryItem(name: "tags", value: params.tags.joined(separator: ","))) }
        if let color = params.color?.nilIfEmpty { items.append(URLQueryItem(name: "color", value: color)) }
        if let platform = params.platform?.nilIfEmpty { items.append(URLQueryItem(name: "platform", value: platform)) }
        if let format = params.format?.nilIfEmpty { items.append(URLQueryItem(name: "format", value: format)) }
        if let orientation = params.orientation?.nilIfEmpty { items.append(URLQueryItem(name: "orientation", value: orientation)) }
        if let minRating = params.minRating, minRating > 0 { items.append(URLQueryItem(name: "minRating", value: String(minRating))) }
        if let sort = params.sort?.nilIfEmpty { items.append(URLQueryItem(name: "sort", value: sort)) }
        if let order = params.order?.nilIfEmpty { items.append(URLQueryItem(name: "order", value: order)) }
        if let limit = params.limit { items.append(URLQueryItem(name: "limit", value: String(limit))) }
        if let offset = params.offset, offset > 0 { items.append(URLQueryItem(name: "offset", value: String(offset))) }
        if params.includeTrashed == true { items.append(URLQueryItem(name: "includeTrashed", value: "true")) }
        return try await request("GET", path: "/api/v1/assets/search", queryItems: items)
    }

    public func getSelection() async throws -> AgentSelectionResponseDTO {
        try await request("GET", path: "/api/v1/selection")
    }

    public func getAsset(id: String, ensureThumbnail: Bool = false) async throws -> AgentAssetDTO {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw AgentClientError.usage("Asset ID is required.") }
        let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? trimmed
        var items: [URLQueryItem] = []
        if ensureThumbnail { items.append(URLQueryItem(name: "ensureThumbnail", value: "true")) }
        return try await request("GET", path: "/api/v1/assets/\(encoded)", queryItems: items)
    }

    public func findSimilar(id: String, limit: Int = 10, kind: String = "all") async throws -> AgentSimilarResponseDTO {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw AgentClientError.usage("Asset ID is required.") }
        let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? trimmed
        let items = [
            URLQueryItem(name: "limit", value: String(limit)),
            URLQueryItem(name: "kind", value: kind)
        ]
        return try await request("GET", path: "/api/v1/assets/\(encoded)/similar", queryItems: items)
    }

    public func getVideoKeyframes(
        id: String,
        count: Int = 6,
        timestamps: [Double]? = nil,
        maxWidth: Int = 640,
        format: String = "jpeg",
        includeBase64: Bool = false
    ) async throws -> AgentKeyframesResponseDTO {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw AgentClientError.usage("Asset ID is required.") }
        let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? trimmed
        var items = [
            URLQueryItem(name: "count", value: String(count)),
            URLQueryItem(name: "maxWidth", value: String(maxWidth)),
            URLQueryItem(name: "format", value: format),
            URLQueryItem(name: "includeBase64", value: includeBase64 ? "true" : "false")
        ]
        if let timestamps, !timestamps.isEmpty {
            items.append(URLQueryItem(
                name: "timestamps",
                value: timestamps.map { String(format: "%.3f", $0) }.joined(separator: ",")
            ))
        }
        return try await request("GET", path: "/api/v1/assets/\(encoded)/keyframes", queryItems: items)
    }

    public func exportAssets(_ payload: AgentExportRequestDTO) async throws -> AgentExportResponseDTO {
        let body = try JSONEncoder().encode(payload)
        return try await request("POST", path: "/api/v1/assets/export", body: body)
    }

    public func importAssets(_ payload: AgentImportRequestDTO) async throws -> AgentImportResponseDTO {
        if settings.readOnlyMode {
            throw AgentClientError.readOnlyBlocked(
                message: "Client is running in strict --read-only mode; import is blocked."
            )
        }
        var headers: [String: String] = [:]
        if let token = settings.writeToken, !token.isEmpty {
            headers["Authorization"] = "Bearer \(token)"
        }
        let body = try JSONEncoder().encode(payload)
        return try await request("POST", path: "/api/v1/assets/import", headers: headers, body: body)
    }

    public func doctor() async -> AgentDoctorReportDTO {
        var checks: [AgentDoctorCheckDTO] = []
        let fm = FileManager.default

        let inspotInstalled = fm.fileExists(atPath: "/Applications/INSPOT.app")
        checks.append(AgentDoctorCheckDTO(
            name: "app_installed",
            status: inspotInstalled ? "pass" : "warn",
            detail: inspotInstalled
                ? "/Applications/INSPOT.app found"
                : "INSPOT.app not found in /Applications (may be running from a dev build)"
        ))

        checks.append(AgentDoctorCheckDTO(
            name: "discovery_config",
            status: settings.configFileFound ? "pass" : "warn",
            detail: settings.configFileFound ? "Loaded \(settings.configFilePath)" : "Not found at \(settings.configFilePath); using defaults"
        ))

        var healthDTO: AgentHealthDTO? = nil
        var allOK = true
        do {
            let h = try await health()
            healthDTO = h
            checks.append(AgentDoctorCheckDTO(
                name: "loopback_api",
                status: h.permissions.enabled ? "pass" : "warn",
                detail: "Connected to \(h.app) \(h.appVersion) (API v\(h.apiVersion)) at http://\(h.bindHost):\(h.port)"
            ))
            checks.append(AgentDoctorCheckDTO(
                name: "library",
                status: (h.libraryExists && h.storeExists) ? "pass" : "fail",
                detail: "\(h.stats.totalAssets) assets, \(h.stats.folders) folders at \(h.libraryPath)"
            ))
            checks.append(AgentDoctorCheckDTO(
                name: "permissions",
                status: "pass",
                detail: "enabled=\(h.permissions.enabled), readOnly=\(h.permissions.readOnly), allowExport=\(h.permissions.allowExport), allowWrite=\(h.permissions.allowWrite)"
            ))
            if !(h.libraryExists && h.storeExists) || !h.permissions.enabled {
                allOK = false
            }
        } catch let err as AgentClientError {
            allOK = false
            checks.append(AgentDoctorCheckDTO(
                name: "loopback_api",
                status: "fail",
                detail: err.errorBody.message
            ))
        } catch {
            allOK = false
            checks.append(AgentDoctorCheckDTO(
                name: "loopback_api",
                status: "fail",
                detail: error.localizedDescription
            ))
        }

        return AgentDoctorReportDTO(
            healthy: allOK,
            apiVersion: AgentProtocol.apiVersion,
            endpoint: "http://\(settings.host):\(settings.port)",
            readOnlyClient: settings.readOnlyMode,
            checks: checks,
            health: healthDTO
        )
    }

    // MARK: - Internal Envelope Decoding

    private func request<T: Codable & Sendable>(
        _ method: String,
        path: String,
        queryItems: [URLQueryItem] = [],
        headers: [String: String] = [:],
        body: Data? = nil
    ) async throws -> T {
        let (status, data) = try await transport.send(
            method: method,
            path: path,
            queryItems: queryItems,
            headers: headers,
            body: body
        )

        let decoder = JSONDecoder()
        if let envelope = try? decoder.decode(AgentEnvelope<T>.self, from: data) {
            if envelope.ok, let payload = envelope.data {
                return payload
            }
            if let err = envelope.error {
                throw AgentClientError.apiError(statusCode: status, body: err)
            }
        }

        if let errEnvelope = try? decoder.decode(AgentEnvelope<AgentEmptyPayload>.self, from: data),
           let err = errEnvelope.error {
            throw AgentClientError.apiError(statusCode: status, body: err)
        }

        let preview = String(data: data.prefix(240), encoding: .utf8) ?? "<binary>"
        throw AgentClientError.invalidResponse("HTTP \(status): \(preview)")
    }
}

private extension String {
    var nilIfEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
