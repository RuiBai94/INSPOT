import Foundation
import InspoCore
import Observation
import Security

/// Manages local Agent Connect permissions, local write-authorization token, and
/// the `0600` discovery file (`~/Library/Application Support/INSPOT/agent-connect.json`).
@MainActor
@Observable
final class AgentConnectConfig {
    static let shared = AgentConnectConfig()

    enum Keys {
        static let enabled = "agentConnectEnabled"
        static let allowExport = "agentConnectAllowExport"
        static let allowWrite = "agentConnectAllowWrite"
        static let writeToken = "agentConnectWriteToken"
    }

    private let defaults = UserDefaults.standard

    var isEnabled: Bool {
        didSet {
            defaults.set(isEnabled, forKey: Keys.enabled)
            syncDiscoveryFile()
        }
    }

    var allowExport: Bool {
        didSet {
            defaults.set(allowExport, forKey: Keys.allowExport)
            syncDiscoveryFile()
        }
    }

    /// Default `false` (read-only). Must be explicitly authorized by the user in Settings.
    var allowWrite: Bool {
        didSet {
            defaults.set(allowWrite, forKey: Keys.allowWrite)
            syncDiscoveryFile()
        }
    }

    private(set) var writeToken: String {
        didSet {
            defaults.set(writeToken, forKey: Keys.writeToken)
            syncDiscoveryFile()
        }
    }

    /// Only allow env-var write override when running against an isolated custom test library.
    var effectiveAllowWrite: Bool {
        if allowWrite { return true }
        let env = ProcessInfo.processInfo.environment
        if let customLib = env["INSPO_LIBRARY_PATH"], !customLib.isEmpty,
           env["INSPO_AGENT_TEST_ALLOW_WRITE"] == "1" {
            return true
        }
        return false
    }

    private init() {
        defaults.register(defaults: [
            Keys.enabled: true,
            Keys.allowExport: true,
            Keys.allowWrite: false
        ])

        self.isEnabled = defaults.bool(forKey: Keys.enabled)
        self.allowExport = defaults.bool(forKey: Keys.allowExport)
        self.allowWrite = defaults.bool(forKey: Keys.allowWrite)

        if let existing = defaults.string(forKey: Keys.writeToken), existing.count >= 32 {
            self.writeToken = existing
        } else {
            let generated = Self.generateToken()
            defaults.set(generated, forKey: Keys.writeToken)
            self.writeToken = generated
        }
    }

    func bootstrap() {
        LibraryLocation.ensureDirectories()
        syncDiscoveryFile()
    }

    @discardableResult
    func rotateWriteToken() -> String {
        let fresh = Self.generateToken()
        writeToken = fresh
        return fresh
    }

    func permissionsDTO() -> AgentPermissionsDTO {
        AgentPermissionsDTO(
            enabled: isEnabled,
            readOnly: !effectiveAllowWrite,
            allowExport: isEnabled && allowExport,
            allowWrite: isEnabled && effectiveAllowWrite
        )
    }

    /// Validates that write/import access is explicitly authorized and accompanied by the local token.
    func validateWriteAuthorization(bearerToken: String?) -> (status: String, error: AgentErrorBody)? {
        guard isEnabled else {
            return (
                "403 Forbidden",
                AgentErrorBody(
                    code: "AGENT_DISABLED",
                    message: "Agent Connect is currently disabled in INSPOT Settings.",
                    hint: "Open INSPOT Settings -> Agent Connect and enable Agent Connect."
                )
            )
        }
        guard effectiveAllowWrite else {
            return (
                "403 Forbidden",
                AgentErrorBody(
                    code: "WRITE_NOT_AUTHORIZED",
                    message: "INSPOT is running in read-only mode. Write/import access requires explicit authorization.",
                    hint: "Open INSPOT Settings -> Agent Connect and turn on 'Allow Agent Import (Write Access)'."
                )
            )
        }
        guard let candidate = bearerToken, !candidate.isEmpty,
              Self.constantTimeEquals(candidate, writeToken)
        else {
            return (
                "401 Unauthorized",
                AgentErrorBody(
                    code: "INVALID_WRITE_TOKEN",
                    message: "Missing or invalid local write authorization token.",
                    hint: "Use the inspo-agent CLI/MCP server or pass the local token from \(LibraryLocation.agentConfigURL.path)."
                )
            )
        }
        return nil
    }

    func syncDiscoveryFile() {
        LibraryLocation.ensureDirectories()
        let config = AgentDiscoveryConfig(
            apiVersion: AgentProtocol.apiVersion,
            host: AgentProtocol.defaultHost,
            port: LocalAPIServer.shared.port,
            enabled: isEnabled,
            allowExport: allowExport,
            allowWrite: effectiveAllowWrite,
            writeToken: writeToken,
            libraryPath: LibraryLocation.rootURL.path,
            updatedAt: ISO8601DateFormatter().string(from: Date())
        )

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(config) else { return }

        let target = LibraryLocation.agentConfigURL
        let fm = FileManager.default
        try? fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
        do {
            try data.write(to: target, options: .atomic)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
        } catch {
            NSLog("[AgentConnectConfig] Failed to write discovery file: %@", error.localizedDescription)
        }
    }

    /// Rejects sensitive system directories so agent exports cannot write into OS paths.
    static func isSafeExportDirectory(_ url: URL) -> Bool {
        let standardized = url.standardizedFileURL.path
        guard standardized.hasPrefix("/"), standardized != "/" else { return false }
        let blockedPrefixes = [
            "/System", "/Library", "/usr", "/bin", "/sbin", "/etc",
            "/private/etc", "/private/var/root", "/Applications", "/dev", "/cores"
        ]
        for prefix in blockedPrefixes {
            if standardized == prefix || standardized.hasPrefix(prefix + "/") {
                return false
            }
        }
        return true
    }

    private static func generateToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if status != errSecSuccess {
            for i in 0..<bytes.count {
                bytes[i] = UInt8.random(in: 0...255)
            }
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    private static func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs.utf8)
        let b = Array(rhs.utf8)
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<a.count {
            diff |= a[i] ^ b[i]
        }
        return diff == 0
    }
}
