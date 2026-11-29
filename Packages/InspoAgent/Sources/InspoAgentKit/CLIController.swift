import Foundation
import InspoCore

public struct CLIOutput: Sendable, Equatable {
    public let exitCode: Int32
    public let stdout: String
    public let stderr: String

    public init(exitCode: Int32, stdout: String = "", stderr: String = "") {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
    }
}

public struct CLICommandEnvelope<T: Codable & Sendable>: Codable, Sendable {
    public let ok: Bool
    public let apiVersion: String
    public let command: String
    public let data: T?
    public let error: AgentErrorBody?

    public init(ok: Bool, command: String, data: T? = nil, error: AgentErrorBody? = nil) {
        self.ok = ok
        self.apiVersion = AgentProtocol.apiVersion
        self.command = command
        self.data = data
        self.error = error
    }
}

public struct CLIVersionDTO: Codable, Sendable, Equatable {
    public let binary: String
    public let version: String
    public let apiVersion: String
    public let mcpProtocolVersion: String
}

public struct CLIConfigSnippetDTO: Codable, Sendable, Equatable {
    public let agent: String
    public let binaryPath: String
    public let readOnly: Bool
    public let snippet: String
}

/// Shared CLI parser & executor built directly on `AgentClient` and `MCPServer`.
public enum CLIController {
    public static let version = "1.0.0"

    public static func run(
        arguments: [String],
        transportOverride: (any AgentHTTPTransport)? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) async -> CLIOutput {
        // Strip executable name if present.
        let args = Array(arguments.dropFirst())
        let pretty = args.contains("--pretty") || (isatty(STDOUT_FILENO) != 0 && !args.contains("--compact"))
        let readOnlyFlag = args.contains("--read-only")
        let cleanArgs = args.filter { $0 != "--pretty" && $0 != "--compact" && $0 != "--read-only" }

        guard let subcommand = cleanArgs.first?.lowercased() else {
            return CLIOutput(exitCode: 0, stdout: helpText)
        }

        if subcommand == "-h" || subcommand == "--help" || subcommand == "help" {
            return CLIOutput(exitCode: 0, stdout: helpText)
        }

        if subcommand == "-v" || subcommand == "--version" || subcommand == "version" {
            let dto = CLIVersionDTO(
                binary: AgentProtocol.binaryName,
                version: version,
                apiVersion: AgentProtocol.apiVersion,
                mcpProtocolVersion: AgentProtocol.mcpProtocolVersion
            )
            return success(command: "version", data: dto, pretty: pretty)
        }

        let rest = Array(cleanArgs.dropFirst())

        if subcommand == "config" {
            let agent = rest.first?.lowercased() ?? "generic"
            let bin = resolvedBinaryPath(argv0: arguments.first)
            let snippet = configSnippet(agent: agent, binaryPath: bin, readOnly: readOnlyFlag)
            let dto = CLIConfigSnippetDTO(agent: agent, binaryPath: bin, readOnly: readOnlyFlag, snippet: snippet)
            return success(command: "config", data: dto, pretty: pretty)
        }

        let settings: AgentConnectionSettings
        do {
            settings = try AgentConnectionSettings.discover(readOnlyFlag: readOnlyFlag, environment: environment)
        } catch let err as AgentClientError {
            return failure(command: subcommand, error: err, pretty: pretty)
        } catch {
            return failure(command: subcommand, error: .invalidResponse(error.localizedDescription), pretty: pretty)
        }

        let client = AgentClient(settings: settings, transport: transportOverride)

        if subcommand == "mcp" {
            let server = MCPServer(client: client, serverVersion: version)
            await server.runStdio()
            return CLIOutput(exitCode: 0)
        }

        do {
            switch subcommand {
            case "doctor":
                let report = await client.doctor()
                let out = encodeEnvelope(
                    CLICommandEnvelope(ok: report.healthy, command: "doctor", data: report),
                    pretty: pretty
                )
                return CLIOutput(exitCode: report.healthy ? 0 : 1, stdout: out)

            case "health":
                return success(command: "health", data: try await client.health(), pretty: pretty)

            case "folders":
                let includeSmart = !rest.contains("--no-smart")
                return success(command: "folders", data: try await client.listFolders(includeSmartFolders: includeSmart), pretty: pretty)

            case "selection":
                return success(command: "selection", data: try await client.getSelection(), pretty: pretty)

            case "search":
                let parsed = parseFlags(rest)
                let queryFromPositionals = parsed.positionals.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
                let query = parsed.value("query", "q") ?? (queryFromPositionals.isEmpty ? nil : queryFromPositionals)
                let tags = (parsed.value("tags", "tag") ?? "")
                    .split(separator: ",")
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                let params = AgentSearchParams(
                    query: query,
                    kind: parsed.value("kind"),
                    folder: parsed.value("folder", "folder-id"),
                    includeSubfolders: parsed.hasFlag("no-subfolders") ? false : nil,
                    tags: tags,
                    color: parsed.value("color"),
                    platform: parsed.value("platform"),
                    format: parsed.value("format"),
                    orientation: parsed.value("orientation"),
                    minRating: parsed.intValue("min-rating"),
                    sort: parsed.value("sort"),
                    order: parsed.value("order"),
                    limit: parsed.intValue("limit"),
                    offset: parsed.intValue("offset"),
                    includeTrashed: parsed.hasFlag("include-trashed") ? true : nil
                )
                return success(command: "search", data: try await client.searchAssets(params), pretty: pretty)

            case "asset":
                let parsed = parseFlags(rest)
                guard let id = parsed.positionals.first ?? parsed.value("id") else {
                    throw AgentClientError.usage("Usage: inspo-agent asset <id> [--ensure-thumbnail]")
                }
                let ensureThumb = parsed.hasFlag("ensure-thumbnail")
                return success(command: "asset", data: try await client.getAsset(id: id, ensureThumbnail: ensureThumb), pretty: pretty)

            case "similar":
                let parsed = parseFlags(rest)
                guard let id = parsed.positionals.first ?? parsed.value("id") else {
                    throw AgentClientError.usage("Usage: inspo-agent similar <id> [--limit N] [--kind all|same|image|video]")
                }
                let limit = parsed.intValue("limit") ?? 10
                let kind = parsed.value("kind") ?? "all"
                return success(command: "similar", data: try await client.findSimilar(id: id, limit: limit, kind: kind), pretty: pretty)

            case "keyframes":
                let parsed = parseFlags(rest)
                guard let id = parsed.positionals.first ?? parsed.value("id") else {
                    throw AgentClientError.usage("Usage: inspo-agent keyframes <id> [--count N] [--timestamps t1,t2] [--max-width N] [--format jpeg|png] [--include-base64]")
                }
                let count = parsed.intValue("count") ?? 6
                let maxWidth = parsed.intValue("max-width") ?? 640
                let format = parsed.value("format") ?? "jpeg"
                let includeBase64 = parsed.hasFlag("include-base64")
                let timestamps: [Double]? = parsed.value("timestamps")?
                    .split(separator: ",")
                    .compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
                let dto = try await client.getVideoKeyframes(
                    id: id,
                    count: count,
                    timestamps: timestamps,
                    maxWidth: maxWidth,
                    format: format,
                    includeBase64: includeBase64
                )
                return success(command: "keyframes", data: dto, pretty: pretty)

            case "export":
                let parsed = parseFlags(rest)
                var ids: [String] = []
                if let rawIDs = parsed.value("ids", "id") {
                    ids.append(contentsOf: rawIDs.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) })
                }
                ids.append(contentsOf: parsed.positionals)
                let useSelection = parsed.hasFlag("selection")
                guard useSelection || !ids.isEmpty else {
                    throw AgentClientError.usage("Usage: inspo-agent export [--ids id1,id2 | --selection] [--dest /path] [--with-metadata] [--overwrite]")
                }
                let req = AgentExportRequestDTO(
                    assetIds: ids.isEmpty ? nil : ids,
                    useSelection: useSelection,
                    destinationDir: parsed.value("dest", "destination"),
                    preserveFilenames: parsed.hasFlag("uuid-names") ? false : true,
                    includeMetadataJson: parsed.hasFlag("with-metadata"),
                    overwrite: parsed.hasFlag("overwrite")
                )
                return success(command: "export", data: try await client.exportAssets(req), pretty: pretty)

            case "import":
                let parsed = parseFlags(rest)
                var paths: [String] = []
                if let rawPaths = parsed.value("paths", "path") {
                    paths.append(contentsOf: rawPaths.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) })
                }
                paths.append(contentsOf: parsed.positionals)
                let tags = (parsed.value("tags", "tag") ?? "")
                    .split(separator: ",")
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                let req = AgentImportRequestDTO(
                    paths: paths.isEmpty ? nil : paths,
                    imageUrl: parsed.value("image-url"),
                    pageUrl: parsed.value("page-url"),
                    linkUrl: parsed.value("link-url"),
                    title: parsed.value("title"),
                    folderId: parsed.value("folder-id"),
                    folderName: parsed.value("folder"),
                    tags: tags.isEmpty ? nil : tags,
                    note: parsed.value("note"),
                    rating: parsed.intValue("rating"),
                    sourceUrl: parsed.value("source-url")
                )
                return success(command: "import", data: try await client.importAssets(req), pretty: pretty)

            default:
                throw AgentClientError.usage("Unknown command '\(subcommand)'. Run 'inspo-agent --help' for usage.")
            }
        } catch let err as AgentClientError {
            return failure(command: subcommand, error: err, pretty: pretty)
        } catch {
            return failure(command: subcommand, error: .invalidResponse(error.localizedDescription), pretty: pretty)
        }
    }

    // MARK: - Formatting & Parsing Helpers

    private static func success<T: Codable & Sendable>(command: String, data: T, pretty: Bool) -> CLIOutput {
        let out = encodeEnvelope(CLICommandEnvelope(ok: true, command: command, data: data), pretty: pretty)
        return CLIOutput(exitCode: 0, stdout: out)
    }

    private static func failure(command: String, error: AgentClientError, pretty: Bool) -> CLIOutput {
        let out = encodeEnvelope(
            CLICommandEnvelope<AgentEmptyPayload>(ok: false, command: command, data: nil, error: error.errorBody),
            pretty: pretty
        )
        return CLIOutput(exitCode: error.exitCode, stdout: out)
    }

    private static func encodeEnvelope<T: Codable & Sendable>(_ envelope: CLICommandEnvelope<T>, pretty: Bool) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = pretty ? [.prettyPrinted, .sortedKeys] : [.sortedKeys]
        guard let data = try? encoder.encode(envelope),
              let str = String(data: data, encoding: .utf8)
        else { return "{\"ok\":false}\n" }
        return str + "\n"
    }

    private struct ParsedFlags {
        var values: [String: String] = [:]
        var flags: Set<String> = []
        var positionals: [String] = []

        func value(_ names: String...) -> String? {
            for name in names {
                if let val = values[name], !val.isEmpty { return val }
            }
            return nil
        }

        func intValue(_ names: String...) -> Int? {
            for name in names {
                if let val = values[name], let parsed = Int(val) { return parsed }
            }
            return nil
        }

        func hasFlag(_ name: String) -> Bool {
            flags.contains(name)
        }
    }

    private static func parseFlags(_ args: [String]) -> ParsedFlags {
        var result = ParsedFlags()
        let booleanFlags: Set<String> = [
            "no-smart", "no-subfolders", "include-trashed", "ensure-thumbnail",
            "include-base64", "selection", "with-metadata", "overwrite", "uuid-names"
        ]

        var i = 0
        while i < args.count {
            let arg = args[i]
            if arg.hasPrefix("--") {
                let raw = String(arg.dropFirst(2))
                if let eq = raw.firstIndex(of: "=") {
                    let key = String(raw[..<eq]).lowercased()
                    let val = String(raw[raw.index(after: eq)...])
                    result.values[key] = val
                } else {
                    let key = raw.lowercased()
                    if booleanFlags.contains(key) {
                        result.flags.insert(key)
                    } else if i + 1 < args.count, !args[i + 1].hasPrefix("--") {
                        result.values[key] = args[i + 1]
                        i += 1
                    } else {
                        result.flags.insert(key)
                    }
                }
            } else if arg.hasPrefix("-") && arg.count == 2 {
                let key = String(arg.dropFirst()).lowercased()
                if i + 1 < args.count, !args[i + 1].hasPrefix("-") {
                    result.values[key] = args[i + 1]
                    i += 1
                } else {
                    result.flags.insert(key)
                }
            } else {
                result.positionals.append(arg)
            }
            i += 1
        }
        return result
    }

    private static func resolvedBinaryPath(argv0: String?) -> String {
        let appSupportBin = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appending(path: "INSPOT/bin/inspo-agent").path
        if let appSupportBin, FileManager.default.isExecutableFile(atPath: appSupportBin) {
            return appSupportBin
        }
        if let argv0, argv0.hasPrefix("/") {
            return argv0
        }
        return appSupportBin ?? "/Applications/INSPOT.app/Contents/Resources/bin/inspo-agent"
    }

    public static func configSnippet(agent: String, binaryPath: String, readOnly: Bool) -> String {
        let args = readOnly ? ["mcp", "--read-only"] : ["mcp"]
        let argsJSON = args.map { "\"\($0)\"" }.joined(separator: ", ")

        switch agent.lowercased() {
        case "claude", "claude-code":
            let flag = readOnly ? " --read-only" : ""
            return "claude mcp add --transport stdio inspot -- \"\(binaryPath)\" mcp\(flag)"
        case "codex":
            return """
            [mcp_servers.inspot]
            command = "\(binaryPath)"
            args = [\(argsJSON)]
            """
        case "antigravity", "workbuddy", "generic", "mcp":
            return """
            {
              "mcpServers": {
                "inspot": {
                  "command": "\(binaryPath)",
                  "args": [\(argsJSON)]
                }
              }
            }
            """
        default:
            return """
            {
              "mcpServers": {
                "inspot": {
                  "command": "\(binaryPath)",
                  "args": [\(argsJSON)]
                }
              }
            }
            """
        }
    }

    public static let helpText = """
    inspo-agent \(version) — INSPOT Agent Connect CLI & MCP stdio Server (API v\(AgentProtocol.apiVersion))

    USAGE:
      inspo-agent <command> [options]

    COMMANDS:
      doctor                         Run full local connection & permission diagnostics
      health                         Query INSPOT health, stats, and permission policy
      folders [--no-smart]           List nested folders, smart folders, and library counts
      search [query] [filters...]    Search assets (--kind --folder --tag --color --platform --format --orientation --min-rating --sort --order --limit --offset)
      selection                      Read assets/site currently selected in INSPOT UI
      asset <id> [--ensure-thumbnail] Get full asset metadata and local file paths
      similar <id> [--limit N] [--kind all|same|image|video]
                                     Find visually & semantically similar assets (local Vision + palette + tags)
      keyframes <id> [--count N] [--timestamps t1,t2] [--max-width N] [--format jpeg|png] [--include-base64]
                                     Extract keyframes from a video asset
      export [--ids id1,id2 | --selection] [--dest DIR] [--with-metadata] [--overwrite]
                                     Export asset copies to a local folder
      import [--paths p1,p2 | --image-url URL | --link-url URL] [--folder NAME_OR_ID] [--tags a,b] [--note TEXT] [--rating N]
                                     Import assets (requires explicit Write Authorization in INSPOT Settings)
      mcp [--read-only]              Start standard MCP Server over stdio (JSON-RPC 2.0)
      config <claude-code|codex|antigravity|workbuddy|generic>
                                     Print ready-to-use MCP configuration snippet
      version                        Print version and protocol info

    GLOBAL FLAGS:
      --pretty       Pretty-print JSON output
      --compact      Compact single-line JSON output
      --read-only    Force client-side read-only mode (blocks import)
    """
}
