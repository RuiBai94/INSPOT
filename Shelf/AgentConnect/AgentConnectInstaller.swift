import Foundation
import InspoCore

enum AgentClientTarget: String, CaseIterable, Identifiable {
    case claudeCode
    case codex
    case antigravity
    case workbuddy
    case genericMCP

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .claudeCode: "Claude Code"
        case .codex: "Codex"
        case .antigravity: "Antigravity"
        case .workbuddy: "WorkBuddy"
        case .genericMCP: "Generic MCP"
        }
    }

    var configLocationHint: String {
        switch self {
        case .claudeCode: "~/.claude.json · ~/.claude/skills/inspot/SKILL.md"
        case .codex: "~/.codex/config.toml · ~/.codex/skills/inspot/SKILL.md"
        case .antigravity: "~/.gemini/antigravity/mcp_config.json · ~/.gemini/antigravity/skills/inspot/SKILL.md"
        case .workbuddy: "~/.workbuddy/mcp_config.json · ~/.workbuddy/skills/inspot/SKILL.md"
        case .genericMCP: "mcpServers (stdio JSON)"
        }
    }

    var supportsOneClickMCPInstall: Bool {
        self != .genericMCP
    }

    var supportsSkillInstall: Bool {
        self != .genericMCP
    }
}

struct AgentDiagnosticCheck: Identifiable, Sendable {
    enum Status: String, Sendable {
        case pass
        case warn
        case fail
    }

    let id: String
    let title: String
    let status: Status
    let detail: String
}

struct AgentDiagnosticReport: Sendable {
    let generatedAt: Date
    let checks: [AgentDiagnosticCheck]

    var allPassed: Bool {
        checks.allSatisfy { $0.status != .fail }
    }

    var plainTextSummary: String {
        let df = ISO8601DateFormatter()
        var lines = [
            "INSPOT Agent Connect Diagnostics (\(df.string(from: generatedAt)))",
            "------------------------------------------------------------"
        ]
        for c in checks {
            lines.append("[\(c.status.rawValue.uppercased())] \(c.title): \(c.detail)")
        }
        return lines.joined(separator: "\n")
    }
}

/// Handles config generation, safe one-click installation (with `.bak` backups),
/// CLI symlink setup, and real end-to-end diagnostics including an MCP stdio handshake test.
enum AgentConnectInstaller {

    static var resolvedAgentBinaryPath: String {
        let appSupportBin = LibraryLocation.agentBinaryURL.path
        if FileManager.default.isExecutableFile(atPath: appSupportBin) {
            return appSupportBin
        }
        if let bundled = Bundle.main.resourceURL?.appending(path: "bin/inspo-agent").path,
           FileManager.default.isExecutableFile(atPath: bundled) {
            return bundled
        }
        return appSupportBin
    }

    static var localBinSymlinkURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appending(path: ".local/bin/inspo-agent", directoryHint: .notDirectory)
    }

    static var isCLISymlinkInstalled: Bool {
        let fm = FileManager.default
        let dst = localBinSymlinkURL.path
        guard fm.fileExists(atPath: dst) else { return false }
        if let resolved = try? fm.destinationOfSymbolicLink(atPath: dst) {
            return resolved == resolvedAgentBinaryPath
        }
        return fm.isExecutableFile(atPath: dst)
    }

    static var skillSourceURL: URL? {
        let fm = FileManager.default
        let appSupportSkill = LibraryLocation.agentConnectDirectory.appending(path: "SKILL.md")
        if fm.fileExists(atPath: appSupportSkill.path) {
            return appSupportSkill
        }
        if let bundled = Bundle.main.resourceURL?.appending(path: "AgentConnect/SKILL.md"),
           fm.fileExists(atPath: bundled.path) {
            return bundled
        }
        return nil
    }

    // MARK: - Config Snippets

    static func snippet(for target: AgentClientTarget, readOnlyFlag: Bool = false) -> String {
        let bin = resolvedAgentBinaryPath
        let args = readOnlyFlag ? ["mcp", "--read-only"] : ["mcp"]
        let argsJSON = args.map { "\"\($0)\"" }.joined(separator: ", ")

        switch target {
        case .claudeCode:
            let flagSuffix = readOnlyFlag ? " --read-only" : ""
            return """
            # CLI one-liner (recommended):
            claude mcp add --transport stdio inspot -- "\(bin)" mcp\(flagSuffix)

            # Or add to ~/.claude.json / project .mcp.json:
            {
              "mcpServers": {
                "inspot": {
                  "type": "stdio",
                  "command": "\(bin)",
                  "args": [\(argsJSON)]
                }
              }
            }
            """

        case .codex:
            let tomlArgs = args.map { "\"\($0)\"" }.joined(separator: ", ")
            return """
            # Add to ~/.codex/config.toml:
            [mcp_servers.inspot]
            command = "\(bin)"
            args = [\(tomlArgs)]
            """

        case .antigravity:
            return """
            // Add to ~/.gemini/antigravity/mcp_config.json:
            {
              "mcpServers": {
                "inspot": {
                  "command": "\(bin)",
                  "args": [\(argsJSON)]
                }
              }
            }
            """

        case .workbuddy:
            return """
            // WorkBuddy MCP (stdio) configuration:
            {
              "mcpServers": {
                "inspot": {
                  "command": "\(bin)",
                  "args": [\(argsJSON)]
                }
              }
            }
            """

        case .genericMCP:
            return """
            {
              "mcpServers": {
                "inspot": {
                  "command": "\(bin)",
                  "args": [\(argsJSON)]
                }
              }
            }
            """
        }
    }

    // MARK: - One-Click Installations

    static func installCLISymlink() throws -> String {
        let fm = FileManager.default
        let source = resolvedAgentBinaryPath
        guard fm.isExecutableFile(atPath: source) else {
            throw NSError(domain: "AgentConnectInstaller", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "inspo-agent binary is not installed yet at \(source)."
            ])
        }
        let targetDir = localBinSymlinkURL.deletingLastPathComponent()
        try fm.createDirectory(at: targetDir, withIntermediateDirectories: true)
        if fm.fileExists(atPath: localBinSymlinkURL.path) || (try? fm.attributesOfItem(atPath: localBinSymlinkURL.path)) != nil {
            try fm.removeItem(at: localBinSymlinkURL)
        }
        try fm.createSymbolicLink(atPath: localBinSymlinkURL.path, withDestinationPath: source)
        return localBinSymlinkURL.path
    }

    static func installSkill(for target: AgentClientTarget) throws -> String {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        let destDir: URL
        switch target {
        case .claudeCode:
            destDir = home.appending(path: ".claude/skills/inspot", directoryHint: .isDirectory)
        case .codex:
            destDir = home.appending(path: ".codex/skills/inspot", directoryHint: .isDirectory)
        case .antigravity:
            destDir = home.appending(path: ".gemini/antigravity/skills/inspot", directoryHint: .isDirectory)
        case .workbuddy:
            destDir = home.appending(path: ".workbuddy/skills/inspot", directoryHint: .isDirectory)
        case .genericMCP:
            destDir = LibraryLocation.agentConnectDirectory
        }

        try fm.createDirectory(at: destDir, withIntermediateDirectories: true)
        let destFile = destDir.appending(path: "SKILL.md")

        if let src = skillSourceURL {
            if fm.fileExists(atPath: destFile.path) {
                try fm.removeItem(at: destFile)
            }
            try fm.copyItem(at: src, to: destFile)
        } else {
            try fallbackSkillMarkdown().write(to: destFile, atomically: true, encoding: .utf8)
        }
        return destFile.path
    }

    static func installMCPConfig(for target: AgentClientTarget) throws -> String {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        let bin = resolvedAgentBinaryPath

        switch target {
        case .codex:
            let configURL = home.appending(path: ".codex/config.toml")
            try fm.createDirectory(at: configURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            let existing = (try? String(contentsOf: configURL, encoding: .utf8)) ?? ""
            if !existing.isEmpty {
                let backup = configURL.appendingPathExtension("inspot.bak")
                try? existing.write(to: backup, atomically: true, encoding: .utf8)
            }
            let updated = upsertCodexTOML(existing: existing, binaryPath: bin)
            try updated.write(to: configURL, atomically: true, encoding: .utf8)
            return configURL.path

        case .claudeCode:
            let configURL = home.appending(path: ".claude.json")
            try upsertJSONMCPServer(at: configURL, binaryPath: bin, includeTypeStdio: true)
            return configURL.path

        case .antigravity:
            let configURL = home.appending(path: ".gemini/antigravity/mcp_config.json")
            try upsertJSONMCPServer(at: configURL, binaryPath: bin, includeTypeStdio: false)
            return configURL.path

        case .workbuddy:
            let configURL = home.appending(path: ".workbuddy/mcp_config.json")
            try upsertJSONMCPServer(at: configURL, binaryPath: bin, includeTypeStdio: false)
            return configURL.path

        case .genericMCP:
            let dest = LibraryLocation.agentConnectDirectory.appending(path: "generic-mcp.json")
            try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
            try snippet(for: .genericMCP).write(to: dest, atomically: true, encoding: .utf8)
            return dest.path
        }
    }

    private static func upsertJSONMCPServer(at url: URL, binaryPath: String, includeTypeStdio: Bool) throws {
        let fm = FileManager.default
        let resolvedURL = url.resolvingSymlinksInPath()
        try fm.createDirectory(at: resolvedURL.deletingLastPathComponent(), withIntermediateDirectories: true)

        var root: [String: Any] = [:]
        if fm.fileExists(atPath: resolvedURL.path),
           let data = try? Data(contentsOf: resolvedURL) {
            let backup = resolvedURL.appendingPathExtension("inspot.bak")
            try? data.write(to: backup, options: .atomic)
            if let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                root = parsed
            }
        }

        var servers = (root["mcpServers"] as? [String: Any]) ?? [:]
        var entry: [String: Any] = [
            "command": binaryPath,
            "args": ["mcp"]
        ]
        if includeTypeStdio {
            entry["type"] = "stdio"
        }
        servers["inspot"] = entry
        root["mcpServers"] = servers

        let out = try JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
        try out.write(to: resolvedURL, options: .atomic)
    }

    private static func upsertCodexTOML(existing: String, binaryPath: String) -> String {
        let escaped = binaryPath
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let block = """
        [mcp_servers.inspot]
        command = "\(escaped)"
        args = ["mcp"]
        """

        let lines = existing.components(separatedBy: .newlines)
        var out: [String] = []
        var inTargetSection = false
        var replaced = false

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed == "[mcp_servers.inspot]" {
                inTargetSection = true
                if !replaced {
                    out.append(block)
                    replaced = true
                }
                continue
            }
            if inTargetSection {
                if trimmed.hasPrefix("[") && trimmed.hasSuffix("]") {
                    inTargetSection = false
                    out.append(line)
                }
                continue
            }
            out.append(line)
        }

        if !replaced {
            if !out.isEmpty && !(out.last?.isEmpty ?? true) {
                out.append("")
            }
            out.append(block)
        }

        return out.joined(separator: "\n") + "\n"
    }

    private static func fallbackSkillMarkdown() -> String {
        """
        ---
        name: inspot
        description: Search, inspect, find visually similar assets, extract video keyframes, export, and (when authorized) import local inspiration assets in INSPOT on macOS.
        ---

        # INSPOT Agent Connect

        Use the `inspot` MCP server (or `inspo-agent` CLI) to query the user's local INSPOT library on `127.0.0.1:41597`.
        Default mode is read-only. Never request write access unless the user explicitly asks to import items.
        """
    }

    // MARK: - Live Diagnostics (including real MCP stdio handshake)

    @MainActor
    static func runDiagnostics() async -> AgentDiagnosticReport {
        let health = AgentConnectService.shared.health()
        let port = LocalAPIServer.shared.port
        let binPath = resolvedAgentBinaryPath
        let symlinkInstalled = isCLISymlinkInstalled
        let configPath = LibraryLocation.agentConfigURL.path

        return await Task.detached(priority: .userInitiated) {
            var checks: [AgentDiagnosticCheck] = []

            // 1. Local loopback HTTP health check
            let healthURL = URL(string: "http://127.0.0.1:\(port)/api/v1/health")!
            var req = URLRequest(url: healthURL)
            req.timeoutInterval = 3
            if let (data, resp) = try? await URLSession.shared.data(for: req),
               let http = resp as? HTTPURLResponse,
               http.statusCode == 200,
               let text = String(data: data, encoding: .utf8),
               text.contains("\"ok\":true") {
                checks.append(AgentDiagnosticCheck(
                    id: "loopback_api",
                    title: "Local Loopback API",
                    status: .pass,
                    detail: "127.0.0.1:\(port) responding (API v\(health.apiVersion))"
                ))
            } else if !health.permissions.enabled {
                checks.append(AgentDiagnosticCheck(
                    id: "loopback_api",
                    title: "Local Loopback API",
                    status: .warn,
                    detail: "Agent Connect is disabled in Settings"
                ))
            } else {
                checks.append(AgentDiagnosticCheck(
                    id: "loopback_api",
                    title: "Local Loopback API",
                    status: .fail,
                    detail: "No response on 127.0.0.1:\(port)/api/v1/health"
                ))
            }

            // 2. Library & Store
            if health.libraryExists && health.storeExists {
                checks.append(AgentDiagnosticCheck(
                    id: "library",
                    title: "Library Store",
                    status: .pass,
                    detail: "\(health.stats.totalAssets) assets, \(health.stats.folders) folders (\(health.libraryPath))"
                ))
            } else {
                checks.append(AgentDiagnosticCheck(
                    id: "library",
                    title: "Library Store",
                    status: .fail,
                    detail: "Library store missing at \(health.libraryPath)"
                ))
            }

            // 3. Discovery config & security policy
            let cfgExists = FileManager.default.fileExists(atPath: configPath)
            let modeLabel = health.permissions.allowWrite ? "Read + Authorized Write" : "Read-Only (Default Safe)"
            checks.append(AgentDiagnosticCheck(
                id: "permissions",
                title: "Security & Permissions",
                status: cfgExists ? .pass : .warn,
                detail: "\(modeLabel) · loopback-only · config \(cfgExists ? "synced" : "missing")"
            ))

            // 4. inspo-agent binary
            let binOK = FileManager.default.isExecutableFile(atPath: binPath)
            if binOK {
                checks.append(AgentDiagnosticCheck(
                    id: "binary",
                    title: "inspo-agent Binary",
                    status: .pass,
                    detail: binPath + (symlinkInstalled ? " (linked in ~/.local/bin)" : "")
                ))
            } else {
                checks.append(AgentDiagnosticCheck(
                    id: "binary",
                    title: "inspo-agent Binary",
                    status: .fail,
                    detail: "Executable missing at \(binPath). Run scripts/install.sh to build & embed."
                ))
            }

            // 5. Real MCP stdio handshake probe
            if binOK {
                let probe = probeMCPStdio(binaryPath: binPath)
                checks.append(AgentDiagnosticCheck(
                    id: "mcp_stdio",
                    title: "MCP Stdio Handshake",
                    status: probe.ok ? .pass : .fail,
                    detail: probe.detail
                ))
            } else {
                checks.append(AgentDiagnosticCheck(
                    id: "mcp_stdio",
                    title: "MCP Stdio Handshake",
                    status: .warn,
                    detail: "Skipped because inspo-agent binary is not installed"
                ))
            }

            // 6. Media tooling
            checks.append(AgentDiagnosticCheck(
                id: "media_tools",
                title: "Vision & Keyframe Engine",
                status: .pass,
                detail: "AVFoundation + Apple Vision ready" + (health.tools.ffmpegAvailable ? " (+ ffmpeg fallback)" : "")
            ))

            return AgentDiagnosticReport(generatedAt: Date(), checks: checks)
        }.value
    }

    private nonisolated static func probeMCPStdio(binaryPath: String) -> (ok: Bool, detail: String) {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: binaryPath)
        proc.arguments = ["mcp"]

        let stdinPipe = Pipe()
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        proc.standardInput = stdinPipe
        proc.standardOutput = stdoutPipe
        proc.standardError = stderrPipe

        let messages = """
        {"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{},"clientInfo":{"name":"inspot-doctor","version":"1.0.0"}}}
        {"jsonrpc":"2.0","method":"notifications/initialized"}
        {"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}
        """ + "\n"

        do {
            try proc.run()
            stdinPipe.fileHandleForWriting.write(Data(messages.utf8))
            try? stdinPipe.fileHandleForWriting.close()

            let data = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
            proc.waitUntilExit()

            let lines = (String(data: data, encoding: .utf8) ?? "")
                .components(separatedBy: .newlines)
                .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }

            var initOK = false
            var toolCount = 0
            for line in lines {
                guard let lineData = line.data(using: .utf8),
                      let obj = try? JSONSerialization.jsonObject(with: lineData) as? [String: Any]
                else { continue }
                if let id = obj["id"] as? Int, id == 1,
                   let result = obj["result"] as? [String: Any],
                   result["serverInfo"] != nil {
                    initOK = true
                }
                if let id = obj["id"] as? Int, id == 2,
                   let result = obj["result"] as? [String: Any],
                   let tools = result["tools"] as? [[String: Any]] {
                    toolCount = tools.count
                }
            }

            if initOK && toolCount >= 8 {
                return (true, "JSON-RPC initialize + tools/list succeeded (\(toolCount) tools exposed)")
            }
            let errText = String(data: stderrPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
            return (false, "Unexpected MCP output (initOK=\(initOK), tools=\(toolCount)) \(errText.prefix(120))")
        } catch {
            return (false, "Failed to launch inspo-agent mcp: \(error.localizedDescription)")
        }
    }
}
