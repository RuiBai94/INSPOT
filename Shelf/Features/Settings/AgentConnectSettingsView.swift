import AppKit
import InspoCore
import ShelfUI
import SwiftUI

/// Native macOS Settings tab for INSPOT Agent Connect (CLI + MCP stdio).
struct AgentConnectSettingsView: View {
    @State private var config = AgentConnectConfig.shared
    @State private var selectedTarget: AgentClientTarget = .claudeCode
    @State private var forceReadOnlySnippet = false
    @State private var copiedConfig = false
    @State private var copiedReport = false
    @State private var tokenRotated = false
    @State private var symlinkInstalled = AgentConnectInstaller.isCLISymlinkInstalled
    @State private var actionStatusMessage: String?
    @State private var actionIsError = false
    @State private var isRunningDiagnostics = false
    @State private var diagnosticReport: AgentDiagnosticReport?

    private var currentSnippet: String {
        AgentConnectInstaller.snippet(for: selectedTarget, readOnlyFlag: forceReadOnlySnippet)
    }

    private var binaryReady: Bool {
        FileManager.default.isExecutableFile(atPath: AgentConnectInstaller.resolvedAgentBinaryPath)
    }

    var body: some View {
        Form {
            serviceSection
            runtimeSection
            agentSetupSection
            diagnosticsSection
        }
        .formStyle(.grouped)
        .onAppear {
            symlinkInstalled = AgentConnectInstaller.isCLISymlinkInstalled
        }
    }

    // MARK: - Service & Permissions

    private var serviceSection: some View {
        Section("Service & Security") {
            LabeledContent("Local Loopback API") {
                if config.isEnabled {
                    Label("Listening on 127.0.0.1:\(LocalAPIServer.shared.port)", systemImage: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.green)
                } else {
                    Label("Disabled", systemImage: "pause.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Toggle("Enable Agent Connect (Local Only)", isOn: $config.isEnabled)

            Toggle("Allow Asset Export", isOn: $config.allowExport)
                .disabled(!config.isEnabled)

            Toggle("Allow Agent Import (Write Access)", isOn: $config.allowWrite)
                .disabled(!config.isEnabled)

            Text("Read-only by default. Binds strictly to 127.0.0.1 with no public ports or cloud APIs. Enabling write access requires explicit authorization and a local 0600 token.")
                .font(.caption)
                .foregroundStyle(.secondary)

            LabeledContent("Write Authorization Token") {
                HStack(spacing: Spacing.s) {
                    Text(config.allowWrite ? String(localized: "Active (0600 local file)") : String(localized: "Read-only locked"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button(tokenRotated ? String(localized: "Rotated!") : String(localized: "Rotate Token")) {
                        _ = config.rotateWriteToken()
                        tokenRotated = true
                        Task {
                            try? await Task.sleep(for: .seconds(1.5))
                            tokenRotated = false
                        }
                    }
                    .controlSize(.small)
                }
            }
        }
    }

    // MARK: - CLI & MCP Runtime

    private var runtimeSection: some View {
        Section("CLI & MCP Binary") {
            LabeledContent("inspo-agent") {
                HStack(spacing: Spacing.s) {
                    if binaryReady {
                        Label("Ready", systemImage: "checkmark.circle.fill")
                            .font(.caption)
                            .foregroundStyle(.green)
                    } else {
                        Label("Not installed", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }

                    Button(symlinkInstalled ? String(localized: "Re-link ~/.local/bin") : String(localized: "Install CLI to ~/.local/bin")) {
                        do {
                            let path = try AgentConnectInstaller.installCLISymlink()
                            symlinkInstalled = true
                            showStatus(String(localized: "Linked CLI at \(path)"), isError: false)
                        } catch {
                            showStatus(error.localizedDescription, isError: true)
                        }
                    }
                    .controlSize(.small)
                    .disabled(!binaryReady)

                    Button("Reveal Files") {
                        LibraryLocation.ensureDirectories()
                        let dir = FileManager.default.fileExists(atPath: LibraryLocation.agentConnectDirectory.path)
                            ? LibraryLocation.agentConnectDirectory
                            : LibraryLocation.binDirectory
                        NSWorkspace.shared.activateFileViewerSelecting([dir])
                    }
                    .controlSize(.small)
                }
            }

            Text(AgentConnectInstaller.resolvedAgentBinaryPath)
                .font(.caption2.monospaced())
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
    }

    // MARK: - Mainstream Agents Setup

    private var agentSetupSection: some View {
        Section("Connect Your Agent") {
            Picker("Agent Client", selection: $selectedTarget) {
                ForEach(AgentClientTarget.allCases) { target in
                    Text(target.displayName).tag(target)
                }
            }
            .pickerStyle(.segmented)

            Toggle("Include --read-only lock in MCP command", isOn: $forceReadOnlySnippet)

            Text(selectedTarget.configLocationHint)
                .font(.caption2.monospaced())
                .foregroundStyle(.secondary)

            ScrollView(.horizontal, showsIndicators: true) {
                Text(currentSnippet)
                    .font(.system(size: 11, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(Spacing.s)
            }
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(0.05))
            )

            HStack(spacing: Spacing.s) {
                Button(copiedConfig ? String(localized: "Copied!") : String(localized: "Copy Config")) {
                    copyToPasteboard(currentSnippet)
                    copiedConfig = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        copiedConfig = false
                    }
                }
                .controlSize(.small)

                if selectedTarget.supportsOneClickMCPInstall {
                    Button("Install MCP Config") {
                        do {
                            let path = try AgentConnectInstaller.installMCPConfig(for: selectedTarget)
                            showStatus(String(localized: "Installed MCP config at \(path)"), isError: false)
                        } catch {
                            showStatus(error.localizedDescription, isError: true)
                        }
                    }
                    .controlSize(.small)
                    .disabled(!binaryReady)
                }

                if selectedTarget.supportsSkillInstall {
                    Button("Install SKILL.md") {
                        do {
                            let path = try AgentConnectInstaller.installSkill(for: selectedTarget)
                            showStatus(String(localized: "Installed SKILL.md at \(path)"), isError: false)
                        } catch {
                            showStatus(error.localizedDescription, isError: true)
                        }
                    }
                    .controlSize(.small)
                }

                Spacer()
            }

            if let msg = actionStatusMessage {
                HStack(spacing: Spacing.xs) {
                    Image(systemName: actionIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(actionIsError ? .orange : .green)
                    Text(msg)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            }
        }
    }

    // MARK: - Diagnostics

    private var diagnosticsSection: some View {
        Section("Connection Diagnostics") {
            HStack(spacing: Spacing.s) {
                Button {
                    runDiagnostics()
                } label: {
                    if isRunningDiagnostics {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text("Running Diagnostics…")
                        }
                    } else {
                        Label("Run Diagnostics", systemImage: "stethoscope")
                    }
                }
                .disabled(isRunningDiagnostics)
                .controlSize(.small)

                if let report = diagnosticReport {
                    Button(copiedReport ? String(localized: "Copied!") : String(localized: "Copy Report")) {
                        copyToPasteboard(report.plainTextSummary)
                        copiedReport = true
                        Task {
                            try? await Task.sleep(for: .seconds(1.5))
                            copiedReport = false
                        }
                    }
                    .controlSize(.small)

                    Spacer()

                    Label(
                        report.allPassed ? String(localized: "All checks passed") : String(localized: "Action needed"),
                        systemImage: report.allPassed ? "checkmark.seal.fill" : "exclamationmark.triangle.fill"
                    )
                    .font(.caption)
                    .foregroundStyle(report.allPassed ? .green : .orange)
                }
            }

            if let report = diagnosticReport {
                ForEach(report.checks) { check in
                    HStack(alignment: .top, spacing: Spacing.s) {
                        Image(systemName: iconName(for: check.status))
                            .foregroundStyle(iconColor(for: check.status))
                            .frame(width: 14)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(check.title)
                                .font(.caption.weight(.medium))
                            Text(check.detail)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Helpers

    private func runDiagnostics() {
        isRunningDiagnostics = true
        Task {
            let report = await AgentConnectInstaller.runDiagnostics()
            diagnosticReport = report
            isRunningDiagnostics = false
        }
    }

    private func showStatus(_ message: String, isError: Bool) {
        actionStatusMessage = message
        actionIsError = isError
    }

    private func copyToPasteboard(_ text: String) {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(text, forType: .string)
    }

    private func iconName(for status: AgentDiagnosticCheck.Status) -> String {
        switch status {
        case .pass: "checkmark.circle.fill"
        case .warn: "exclamationmark.triangle.fill"
        case .fail: "xmark.circle.fill"
        }
    }

    private func iconColor(for status: AgentDiagnosticCheck.Status) -> Color {
        switch status {
        case .pass: .green
        case .warn: .orange
        case .fail: .red
        }
    }
}
