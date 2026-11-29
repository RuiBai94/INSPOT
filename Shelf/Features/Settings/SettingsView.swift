import AppKit
import ServiceManagement
import ShelfUI
import SwiftUI

struct SettingsView: View {
    @AppStorage(AppAppearance.storageKey) private var appearanceRaw = AppAppearance.system.rawValue
    @AppStorage(LinkPreviewService.settingKey) private var linkPreviews = true
    @AppStorage("showMenuBarIcon") private var showMenuBarIcon = true
    @AppStorage("quickShelfEnabled") private var quickShelfEnabled = true

    private var appearance: AppAppearance {
        AppAppearance(rawValue: appearanceRaw) ?? .system
    }

    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var languageChoice: AppLanguageChoice = AppLanguageChoice.current
    @State private var needsRestart = false
    @State private var libraryPathDisplay = LibraryLocation.rootURL.path
    @State private var isPresentingEagleImport = false
    @State private var copiedExtensionsURL = false

    var body: some View {
        TabView {
            generalTab
                .tabItem { Label("General", systemImage: "gearshape") }


            extensionTab
                .tabItem { Label("Browser Extension", systemImage: "puzzlepiece.extension") }

            AgentConnectSettingsView()
                .tabItem { Label("Agent Connect", systemImage: "cable.connector") }

            importTab
                .tabItem { Label("Import", systemImage: "square.and.arrow.down") }
        }
        .frame(width: 580, height: 520)
        .preferredColorScheme(appearance.colorScheme)
        .onChange(of: appearanceRaw) { _, _ in
            appearance.applyToApplication()
        }
        .sheet(isPresented: $isPresentingEagleImport) {
            EagleImportSheet()
        }
    }

    // MARK: - General

    private var generalTab: some View {
        Form {
            Section("Library") {
                LabeledContent("Location") {
                    HStack(spacing: Spacing.s) {
                        Text(libraryPathDisplay)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Button("Reveal") {
                            NSWorkspace.shared.activateFileViewerSelecting([LibraryLocation.rootURL])
                        }
                        Button("Change...") {
                            chooseLibraryLocation()
                        }
                    }
                }
            }

            Section("Appearance") {
                Picker("Theme", selection: $appearanceRaw) {
                    ForEach(AppAppearance.allCases) { mode in
                        Label(mode.title, systemImage: mode.symbol).tag(mode.rawValue)
                    }
                }
                .pickerStyle(.segmented)
            }

            Section("Language") {
                Picker("Interface language", selection: $languageChoice) {
                    Text("Follow System").tag(AppLanguageChoice.system)
                    Text("简体中文").tag(AppLanguageChoice.zhHans)
                    Text("English").tag(AppLanguageChoice.en)
                }
                .onChange(of: languageChoice) { _, newValue in
                    newValue.apply()
                    needsRestart = true
                }

                if needsRestart {
                    HStack {
                        Text("Restart INSPOT to apply the changes.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Restart Now") {
                            relaunchApp()
                        }
                        .buttonStyle(.shelfPrimary)
                        .controlSize(.small)
                    }
                }
            }

            Section("Behavior") {
                Toggle("Launch at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, enabled in
                        do {
                            if enabled {
                                try SMAppService.mainApp.register()
                            } else {
                                try SMAppService.mainApp.unregister()
                            }
                        } catch {
                            launchAtLogin = SMAppService.mainApp.status == .enabled
                        }
                    }

                Toggle("Show menu bar icon", isOn: $showMenuBarIcon)
                Toggle("Enable Quick Shelf (⌥Space)", isOn: $quickShelfEnabled)
                    .onChange(of: quickShelfEnabled) { _, enabled in
                        if enabled {
                            QuickShelfController.shared.install()
                        } else {
                            QuickShelfController.shared.uninstall()
                        }
                    }
                Toggle("Fetch link previews", isOn: $linkPreviews)
            }
        }
        .formStyle(.grouped)
    }


    // MARK: - Browser Extension

    private var extensionTab: some View {
        Form {
            Section("Chrome Extension") {
                LabeledContent("Local API") {
                    Label("Listening on 127.0.0.1:\(LocalAPIServer.shared.port)", systemImage: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.green)
                }

                LabeledContent("Extension folder") {
                    HStack(spacing: Spacing.s) {
                        Button("Reveal Folder") {
                            LibraryLocation.ensureDirectories()
                            NSWorkspace.shared.activateFileViewerSelecting([LibraryLocation.chromeExtensionDirectory])
                        }
                        Button(copiedExtensionsURL ? String(localized: "Copied!") : String(localized: "Copy chrome://extensions")) {
                            let pb = NSPasteboard.general
                            pb.clearContents()
                            pb.setString("chrome://extensions", forType: .string)
                            copiedExtensionsURL = true
                            Task {
                                try? await Task.sleep(for: .seconds(1.5))
                                copiedExtensionsURL = false
                            }
                        }
                    }
                }
            }

            Section("Setup Steps") {
                Text("1. Open chrome://extensions in Google Chrome.\n2. Enable Developer Mode in the top-right corner.\n3. Click Load unpacked and choose the revealed ChromeExtension folder.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - Import

    private var importTab: some View {
        Form {
            Section("Library Import") {
                LabeledContent("Import External Library") {
                    Button("Choose .library Folder...") {
                        isPresentingEagleImport = true
                    }
                }
                Text("Copies assets, nested folders, tags, notes, star ratings, palettes, and source URLs from any .library folder into INSPOT.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    // MARK: - Helpers

    private func chooseLibraryLocation() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "Use Library Folder")

        if panel.runModal() == .OK, let url = panel.url {
            UserDefaults.standard.set(url.path, forKey: LibraryLocation.libraryPathKey)
            libraryPathDisplay = url.path
            needsRestart = true
        }
    }

    private func relaunchApp() {
        let bundleURL = Bundle.main.bundleURL
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        task.arguments = ["-n", bundleURL.path]
        try? task.run()
        NSApp.terminate(nil)
    }
}

private enum AppLanguageChoice: String, CaseIterable {
    case system
    case zhHans = "zh-Hans"
    case en

    static var current: AppLanguageChoice {
        guard let langs = UserDefaults.standard.array(forKey: "AppleLanguages") as? [String],
              let first = langs.first
        else { return .system }
        if first.hasPrefix("zh") { return .zhHans }
        if first.hasPrefix("en") { return .en }
        return .system
    }

    func apply() {
        switch self {
        case .system:
            UserDefaults.standard.removeObject(forKey: "AppleLanguages")
        case .zhHans:
            UserDefaults.standard.set(["zh-Hans"], forKey: "AppleLanguages")
        case .en:
            UserDefaults.standard.set(["en"], forKey: "AppleLanguages")
        }
    }
}

