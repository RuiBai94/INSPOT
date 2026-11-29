import Foundation
import InspoCore
import Network

/// Minimal HTTP/1.1 loopback API server (`127.0.0.1:41597`) for the Chrome extension and local tooling.
final class LocalAPIServer: @unchecked Sendable {
    static let shared = LocalAPIServer()
    static let defaultPort: UInt16 = 41597

    private let queue = DispatchQueue(label: "app.inspot.LocalAPIServer", qos: .userInitiated)
    private var listener: NWListener?
    private let maxBodyBytes = 5 * 1024 * 1024

    private init() {}

    var port: UInt16 {
        if let env = ProcessInfo.processInfo.environment["INSPO_API_PORT"],
           let parsed = UInt16(env), parsed > 0 {
            return parsed
        }
        return Self.defaultPort
    }

    func start() {
        queue.async { [self] in
            guard listener == nil else { return }
            guard let nwPort = NWEndpoint.Port(rawValue: port) else { return }

            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            params.requiredLocalEndpoint = NWEndpoint.hostPort(
                host: .ipv4(.loopback),
                port: nwPort
            )

            do {
                let listener = try NWListener(using: params)
                listener.stateUpdateHandler = { state in
                    if case .failed(let error) = state {
                        NSLog("[LocalAPIServer] Listener failed: %@", error.localizedDescription)
                    }
                }
                listener.newConnectionHandler = { [weak self] connection in
                    self?.handleConnection(connection)
                }
                listener.start(queue: queue)
                self.listener = listener
            } catch {
                NSLog("[LocalAPIServer] Could not bind 127.0.0.1:%d: %@", port, error.localizedDescription)
            }
        }
    }

    func stop() {
        queue.async { [self] in
            listener?.cancel()
            listener = nil
        }
    }

    // MARK: - HTTP Connection Handling

    private func handleConnection(_ connection: NWConnection) {
        connection.start(queue: queue)
        receiveRequest(on: connection, buffer: Data())
    }

    private func receiveRequest(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if error != nil {
                connection.cancel()
                return
            }

            var accumulated = buffer
            if let data { accumulated.append(data) }

            if accumulated.count > self.maxBodyBytes + 32_768 {
                self.sendResponse(on: connection, status: "413 Payload Too Large", body: Data("{\"ok\":false,\"error\":\"Body too large\"}".utf8))
                return
            }

            let separator = Data("\r\n\r\n".utf8)
            guard let headerEndRange = accumulated.range(of: separator) else {
                if isComplete {
                    connection.cancel()
                } else {
                    self.receiveRequest(on: connection, buffer: accumulated)
                }
                return
            }

            let headerData = accumulated[..<headerEndRange.lowerBound]
            guard let headerString = String(data: headerData, encoding: .utf8) else {
                self.sendResponse(on: connection, status: "400 Bad Request", body: Data("{\"ok\":false}".utf8))
                return
            }

            let parsed = self.parseHeaders(headerString)
            let bodyStart = headerEndRange.upperBound
            let currentBodyLength = accumulated.count - bodyStart

            if currentBodyLength < parsed.contentLength {
                if isComplete {
                    self.sendResponse(on: connection, status: "400 Bad Request", body: Data("{\"ok\":false,\"error\":\"Incomplete body\"}".utf8))
                } else {
                    self.receiveRequest(on: connection, buffer: accumulated)
                }
                return
            }

            let body = Data(accumulated[bodyStart..<(bodyStart + parsed.contentLength)])
            self.route(method: parsed.method, target: parsed.target, headers: parsed.headers, body: body, connection: connection)
        }
    }

    private func parseHeaders(_ raw: String) -> (method: String, target: String, headers: [String: String], contentLength: Int) {
        let lines = raw.components(separatedBy: "\r\n")
        let requestLine = lines.first?.split(separator: " ") ?? []
        let method = requestLine.count >= 1 ? String(requestLine[0]).uppercased() : "GET"
        let target = requestLine.count >= 2 ? String(requestLine[1]) : "/"

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let val = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[key] = val
        }
        let contentLength = max(0, min(maxBodyBytes, Int(headers["content-length"] ?? "") ?? 0))
        return (method, target, headers, contentLength)
    }

    private func route(
        method: String,
        target: String,
        headers: [String: String],
        body: Data,
        connection: NWConnection
    ) {
        let comps = URLComponents(string: "http://127.0.0.1\(target)")
        let path = comps?.path ?? target
        let queryItems = comps?.queryItems ?? []

        if path.hasPrefix("/api/v1/") {
            // Strict loopback security for Agent Connect v1:
            // 1. Block DNS rebinding via Host header check.
            if let host = headers["host"], !host.isEmpty, !AgentProtocol.isLoopbackHost(host) {
                let err = encodeEnvelope(AgentEnvelope<AgentEmptyPayload>.failure(
                    code: "INVALID_HOST",
                    message: "Only loopback Host headers (127.0.0.1 / localhost) are accepted."
                ))
                sendResponse(on: connection, status: "403 Forbidden", body: err, allowCORS: false)
                return
            }
            // 2. Reject any browser Origin header on Agent Connect endpoints (including extensions).
            if let origin = headers["origin"], !origin.isEmpty {
                let err = encodeEnvelope(AgentEnvelope<AgentEmptyPayload>.failure(
                    code: "ORIGIN_NOT_ALLOWED",
                    message: "Cross-origin browser requests are not allowed on /api/v1/*."
                ))
                sendResponse(on: connection, status: "403 Forbidden", body: err, allowCORS: false)
                return
            }

            Task { @MainActor in
                let response = await self.dispatchAgentV1(
                    method: method,
                    path: path,
                    queryItems: queryItems,
                    headers: headers,
                    body: body
                )
                self.sendResponse(on: connection, status: response.status, body: response.body, allowCORS: false)
            }
            return
        }

        // Legacy Chrome extension routes: reject browser web origins other than chrome-extension://
        if let origin = headers["origin"], !origin.isEmpty, !origin.hasPrefix("chrome-extension://") {
            sendResponse(
                on: connection,
                status: "403 Forbidden",
                body: Data("{\"ok\":false,\"error\":\"Origin not allowed\"}".utf8)
            )
            return
        }

        if method == "OPTIONS" {
            sendResponse(on: connection, status: "204 No Content", body: Data())
            return
        }

        Task { @MainActor in
            let response = await self.dispatch(method: method, path: path, queryItems: queryItems, body: body)
            self.sendResponse(on: connection, status: response.status, body: response.body)
        }
    }

    @MainActor
    private func dispatch(
        method: String,
        path: String,
        queryItems: [URLQueryItem],
        body: Data
    ) async -> (status: String, body: Data) {
        let encoder = JSONEncoder()

        switch (method, path) {
        case ("GET", "/api/ping"):
            let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
            let payload: [String: String] = ["app": "INSPOT", "version": version]
            return ("200 OK", (try? encoder.encode(payload)) ?? Data())

        case ("GET", "/api/collections"):
            let cols = CaptureService.shared.collections()
            return ("200 OK", (try? encoder.encode(cols)) ?? Data("[]".utf8))

        case ("GET", "/api/assets"):
            let limit = queryItems.first(where: { $0.name == "limit" })?.value.flatMap(Int.init) ?? 50
            let list = CaptureService.shared.recentAssets(limit: limit)
            return ("200 OK", (try? encoder.encode(list)) ?? Data("[]".utf8))


        case ("POST", "/api/collect-image"):
            guard let req = try? JSONDecoder().decode(CollectImageRequest.self, from: body),
                  let imageURL = URL(string: req.url)
            else {
                return ("400 Bad Request", Data("{\"ok\":false,\"error\":\"Invalid url\"}".utf8))
            }
            let result = await CaptureService.shared.collectImage(
                imageURL: imageURL,
                srcset: req.srcset,
                alt: req.alt,
                pageURL: req.pageUrl.flatMap(URL.init(string:)),
                linkURL: req.linkUrl.flatMap(URL.init(string:)),
                title: req.title,
                collectionID: req.collectionId.flatMap(UUID.init(uuidString:))
            )
            return (result.ok ? "200 OK" : "422 Unprocessable Entity", (try? encoder.encode(result)) ?? Data())

        case ("POST", "/api/collect-site"):
            guard let req = try? JSONDecoder().decode(CollectSiteRequest.self, from: body),
                  !req.url.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            else {
                return ("400 Bad Request", Data("{\"ok\":false,\"error\":\"Invalid url\"}".utf8))
            }
            let result = CaptureService.shared.collectSite(
                urlString: req.url,
                title: req.title,
                subtitle: req.subtitle,
                categoryTag: req.categoryTag,
                screenshotDataURL: req.screenshotDataUrl
            )
            return (result.ok ? "200 OK" : "422 Unprocessable Entity", (try? encoder.encode(result)) ?? Data())


        case ("POST", "/api/import-paths") where ProcessInfo.processInfo.environment["INSPO_DEBUG"] == "1":
            guard let req = try? JSONDecoder().decode(ImportPathsRequest.self, from: body) else {
                return ("400 Bad Request", Data("{\"ok\":false,\"error\":\"Invalid paths\"}".utf8))
            }
            let count = await CaptureService.shared.importLocalPaths(
                req.paths,
                collectionID: req.collectionId.flatMap(UUID.init(uuidString:))
            )
            let resp = ImportPathsResponse(ok: true, imported: count)
            return ("200 OK", (try? encoder.encode(resp)) ?? Data())

        case ("POST", "/api/import-eagle") where ProcessInfo.processInfo.environment["INSPO_DEBUG"] == "1":
            guard let req = try? JSONDecoder().decode(ImportEagleRequest.self, from: body) else {
                return ("400 Bad Request", Data("{\"ok\":false,\"error\":\"Invalid path\"}".utf8))
            }
            let importer = EagleImporter()
            await importer.run(libraryURL: URL(fileURLWithPath: req.path))
            if let summary = importer.summary {
                let resp = ImportEagleResponse(
                    ok: true,
                    foldersCreated: summary.foldersCreated,
                    itemsImported: summary.itemsImported,
                    itemsSkipped: summary.itemsSkipped,
                    error: nil
                )
                return ("200 OK", (try? encoder.encode(resp)) ?? Data())
            }
            let resp = ImportEagleResponse(
                ok: false,
                foldersCreated: 0,
                itemsImported: 0,
                itemsSkipped: 0,
                error: importer.errorMessage ?? "Import failed"
            )
            return ("422 Unprocessable Entity", (try? encoder.encode(resp)) ?? Data())

        default:
            return ("404 Not Found", Data("{\"ok\":false,\"error\":\"Not found\"}".utf8))
        }
    }

    // MARK: - Versioned Agent Connect API (/api/v1/*)

    @MainActor
    private func dispatchAgentV1(
        method: String,
        path: String,
        queryItems: [URLQueryItem],
        headers: [String: String],
        body: Data
    ) async -> (status: String, body: Data) {
        let service = AgentConnectService.shared

        // Health is always readable locally so diagnostics can report disabled state cleanly.
        if method == "GET" && path == "/api/v1/health" {
            return ("200 OK", encodeEnvelope(AgentEnvelope.success(service.health())))
        }

        guard AgentConnectConfig.shared.isEnabled else {
            return (
                "403 Forbidden",
                encodeEnvelope(AgentEnvelope<AgentEmptyPayload>.failure(
                    code: "AGENT_DISABLED",
                    message: "Agent Connect is disabled in INSPOT Settings.",
                    hint: "Enable Agent Connect in INSPOT Settings -> Agent Connect."
                ))
            )
        }

        if method == "GET" && path == "/api/v1/folders" {
            let includeSmart = queryItems.first(where: { $0.name == "includeSmartFolders" })?.value?.lowercased() != "false"
            return ("200 OK", encodeEnvelope(AgentEnvelope.success(service.listFolders(includeSmartFolders: includeSmart))))
        }

        if method == "GET" && path == "/api/v1/selection" {
            return ("200 OK", encodeEnvelope(AgentEnvelope.success(service.selection())))
        }

        if method == "GET" && path == "/api/v1/assets/search" {
            return ("200 OK", encodeEnvelope(AgentEnvelope.success(service.searchAssets(queryItems: queryItems))))
        }

        if method == "POST" && path == "/api/v1/assets/export" {
            let decoder = JSONDecoder()
            guard let req = try? decoder.decode(AgentExportRequestDTO.self, from: body) else {
                return (
                    "400 Bad Request",
                    encodeEnvelope(AgentEnvelope<AgentEmptyPayload>.failure(
                        code: "INVALID_JSON",
                        message: "Invalid JSON body for /api/v1/assets/export."
                    ))
                )
            }
            switch service.exportAssets(req) {
            case .success(let payload):
                return ("200 OK", encodeEnvelope(AgentEnvelope.success(payload)))
            case .failure(let err):
                return (err.status, encodeEnvelope(AgentEnvelope<AgentEmptyPayload>.failure(
                    code: err.body.code, message: err.body.message, hint: err.body.hint
                )))
            }
        }

        if method == "POST" && path == "/api/v1/assets/import" {
            let decoder = JSONDecoder()
            guard let req = try? decoder.decode(AgentImportRequestDTO.self, from: body) else {
                return (
                    "400 Bad Request",
                    encodeEnvelope(AgentEnvelope<AgentEmptyPayload>.failure(
                        code: "INVALID_JSON",
                        message: "Invalid JSON body for /api/v1/assets/import."
                    ))
                )
            }
            let bearer = extractBearerToken(from: headers)
            switch await service.importAssets(req, bearerToken: bearer) {
            case .success(let payload):
                return ("200 OK", encodeEnvelope(AgentEnvelope.success(payload)))
            case .failure(let err):
                return (err.status, encodeEnvelope(AgentEnvelope<AgentEmptyPayload>.failure(
                    code: err.body.code, message: err.body.message, hint: err.body.hint
                )))
            }
        }

        // Dynamic asset routes:
        // GET /api/v1/assets/{id}
        // GET /api/v1/assets/{id}/similar
        // GET /api/v1/assets/{id}/keyframes
        let prefix = "/api/v1/assets/"
        if method == "GET" && path.hasPrefix(prefix) {
            let remainder = String(path.dropFirst(prefix.count))
            let parts = remainder.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
            if parts.count == 1 {
                let ensureThumb = queryItems.first(where: { $0.name == "ensureThumbnail" })?.value?.lowercased() == "true"
                switch await service.assetDetail(idString: parts[0], ensureThumbnail: ensureThumb) {
                case .success(let payload):
                    return ("200 OK", encodeEnvelope(AgentEnvelope.success(payload)))
                case .failure(let err):
                    return (err.status, encodeEnvelope(AgentEnvelope<AgentEmptyPayload>.failure(
                        code: err.body.code, message: err.body.message, hint: err.body.hint
                    )))
                }
            } else if parts.count == 2 && parts[1] == "similar" {
                let limit = queryItems.first(where: { $0.name == "limit" })?.value.flatMap(Int.init) ?? 10
                let kind = queryItems.first(where: { $0.name == "kind" })?.value ?? "all"
                switch await service.findSimilar(idString: parts[0], limit: limit, kindFilter: kind) {
                case .success(let payload):
                    return ("200 OK", encodeEnvelope(AgentEnvelope.success(payload)))
                case .failure(let err):
                    return (err.status, encodeEnvelope(AgentEnvelope<AgentEmptyPayload>.failure(
                        code: err.body.code, message: err.body.message, hint: err.body.hint
                    )))
                }
            } else if parts.count == 2 && parts[1] == "keyframes" {
                let count = queryItems.first(where: { $0.name == "count" })?.value.flatMap(Int.init) ?? 6
                let maxWidth = queryItems.first(where: { $0.name == "maxWidth" })?.value.flatMap(Int.init) ?? 640
                let format = queryItems.first(where: { $0.name == "format" })?.value ?? "jpeg"
                let includeBase64 = queryItems.first(where: { $0.name == "includeBase64" })?.value?.lowercased() == "true"
                let timestamps: [Double]? = queryItems.first(where: { $0.name == "timestamps" })?.value?
                    .split(separator: ",")
                    .compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }

                switch await service.videoKeyframes(
                    idString: parts[0],
                    count: count,
                    timestamps: timestamps,
                    maxWidth: maxWidth,
                    format: format,
                    includeBase64: includeBase64
                ) {
                case .success(let payload):
                    return ("200 OK", encodeEnvelope(AgentEnvelope.success(payload)))
                case .failure(let err):
                    return (err.status, encodeEnvelope(AgentEnvelope<AgentEmptyPayload>.failure(
                        code: err.body.code, message: err.body.message, hint: err.body.hint
                    )))
                }
            }
        }

        return (
            "404 Not Found",
            encodeEnvelope(AgentEnvelope<AgentEmptyPayload>.failure(
                code: "ENDPOINT_NOT_FOUND",
                message: "Unknown Agent Connect v1 endpoint: \(method) \(path)"
            ))
        )
    }

    private func extractBearerToken(from headers: [String: String]) -> String? {
        if let auth = headers["authorization"] {
            let trimmed = auth.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.lowercased().hasPrefix("bearer ") {
                return String(trimmed.dropFirst(7)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        if let token = headers["x-inspo-token"] {
            return token.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return nil
    }

    private func encodeEnvelope<T: Codable & Sendable>(_ envelope: AgentEnvelope<T>) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(envelope)) ?? Data("{\"ok\":false,\"apiVersion\":\"1.0\"}".utf8)
    }

    private func sendResponse(on connection: NWConnection, status: String, body: Data, allowCORS: Bool = true) {
        var header = "HTTP/1.1 \(status)\r\n"
        header += "Content-Type: application/json; charset=utf-8\r\n"
        header += "Content-Length: \(body.count)\r\n"
        if allowCORS {
            header += "Access-Control-Allow-Origin: *\r\n"
            header += "Access-Control-Allow-Methods: GET, POST, OPTIONS\r\n"
            header += "Access-Control-Allow-Headers: content-type\r\n"
            header += "Access-Control-Allow-Private-Network: true\r\n"
        }
        header += "X-INSPOT-API-Version: \(AgentProtocol.apiVersion)\r\n"
        header += "X-InspoShelf-API-Version: \(AgentProtocol.apiVersion)\r\n"
        header += "Connection: close\r\n"
        header += "\r\n"

        var responseData = Data(header.utf8)
        responseData.append(body)

        connection.send(content: responseData, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    // MARK: - Request/Response DTOs

    private struct CollectImageRequest: Decodable {
        let url: String
        let srcset: String?
        let alt: String?
        let pageUrl: String?
        let linkUrl: String?
        let title: String?
        let collectionId: String?
    }

    private struct CollectSiteRequest: Decodable {
        let url: String
        let title: String?
        let subtitle: String?
        let categoryTag: String?
        let screenshotDataUrl: String?
    }


    private struct ImportPathsRequest: Decodable {
        let paths: [String]
        let collectionId: String?
    }

    private struct ImportPathsResponse: Encodable {
        let ok: Bool
        let imported: Int
    }

    private struct ImportEagleRequest: Decodable {
        let path: String
    }

    private struct ImportEagleResponse: Encodable {
        let ok: Bool
        let foldersCreated: Int
        let itemsImported: Int
        let itemsSkipped: Int
        let error: String?
    }
}
