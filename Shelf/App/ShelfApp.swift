import AppKit
import SwiftData
import SwiftUI
import ShelfUI

@main
struct ShelfApp: App {
    @NSApplicationDelegateAdaptor(ShelfAppDelegate.self) private var delegate
    @Environment(\.openWindow) private var openWindow
    @AppStorage("showMenuBarIcon") private var showMenuBarIcon = true
    @State private var app: AppState

    init() {
        LibraryLocation.ensureDirectories()
        let state = AppState()
        _app = State(initialValue: state)
        QuickShelfController.shared.appState = state
        ShelfServicesProvider.shared.appState = state
        CaptureService.shared.appState = state

        UserDefaults.standard.register(defaults: [
            LinkPreviewService.settingKey: true,
            "showMenuBarIcon": true,
            "quickShelfEnabled": true
        ])

        if UserDefaults.standard.bool(forKey: "quickShelfEnabled") {
            QuickShelfController.shared.install()
        }
        if let raw = UserDefaults.standard.string(forKey: AppAppearance.storageKey),
           let appearance = AppAppearance(rawValue: raw) {
            appearance.applyToApplication()
        }
        ResourceBootstrap.bootstrapAtLaunch()
        AgentConnectConfig.shared.bootstrap()
        LocalAPIServer.shared.start()
    }

    var body: some Scene {
        Window("INSPOT", id: "main") {
            RootView()
                .environment(app)
                .tint(.shelfAccent)
                .onAppear {
                    delegate.openMainWindow = { [openWindow] in
                        openWindow(id: "main")
                    }
                }
        }
        .defaultSize(width: 1180, height: 760)
        .modelContainer(Store.container)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button("About INSPOT") {
                    NSApp.orderFrontStandardAboutPanel(options: [
                        .applicationName: "INSPOT",
                        .credits: NSAttributedString(
                            string: "INSPOT · Visual Inspiration Library (MIT License)",
                            attributes: [
                                .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
                                .foregroundColor: NSColor.secondaryLabelColor
                            ]
                        )
                    ])
                }
            }
            CommandGroup(replacing: .newItem) {
                Button("New Collection") { app.newCategoryRequested = true }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
                Button("Add Items...") { app.requestImport() }
                    .keyboardShortcut("i", modifiers: .command)
                Button("Capture Screenshot...") { app.captureScreenshotRequested = true }
                    .keyboardShortcut("x", modifiers: [.command, .shift])
                Divider()
                Button("Import External Library...") { app.isPresentingEagleImport = true }
            }
            CommandGroup(after: .pasteboard) {
                Button("Copy Selected Item") { app.copyRequested = true }
                    .keyboardShortcut("c", modifiers: .command)
                Button("Paste to Library") { app.pasteRequested = true }
                    .keyboardShortcut("v", modifiers: .command)
                Button("Select All Items") { app.selectAllRequested = true }
                    .keyboardShortcut("a", modifiers: .command)
            }
            CommandGroup(after: .sidebar) {
                Button("Show Inspector") { app.inspectorPresented.toggle() }
                    .keyboardShortcut("i", modifiers: [.command, .option])
                Button("Toggle Filter Bar") { app.isFilterBarPresented.toggle() }
                    .keyboardShortcut("f", modifiers: [.command, .shift])
                Divider()
                Button("Larger Thumbnails") { app.zoomGridIn() }
                    .keyboardShortcut("+", modifiers: .command)
                Button("Smaller Thumbnails") { app.zoomGridOut() }
                    .keyboardShortcut("-", modifiers: .command)
            }
            CommandGroup(after: .help) {
                Button("Welcome to INSPOT...") {
                    app.isPresentingWelcome = true
                }
                Button("Set Up Browser Extension...") {
                    app.isPresentingExtensionOnboarding = true
                }
            }
        }

        MenuBarExtra(isInserted: $showMenuBarIcon) {
            MenuBarContent(app: app) {
                openWindow(id: "main")
                NSApp.activate(ignoringOtherApps: true)
            }
        } label: {
            Image("MenuBarIcon")
                .renderingMode(.original)
        }

        Settings {
            SettingsView()
                .tint(.shelfAccent)
        }
    }
}

private struct MenuBarContent: View {
    let app: AppState
    let openMain: () -> Void

    var body: some View {

        Button("Open INSPOT") {
            openMain()
        }

        Button("Capture Screenshot...") {
            app.captureScreenshotRequested = true
        }


        Button("Paste & Collect") {
            app.pasteRequested = true
            openMain()
        }

        Divider()

        Button("Quit INSPOT") {
            NSApp.terminate(nil)
        }
        .keyboardShortcut("q", modifiers: .command)
    }
}
