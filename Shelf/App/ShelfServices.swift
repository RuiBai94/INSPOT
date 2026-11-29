import AppKit
import SwiftData

/// Receives "Add to INSPOT" from Finder's context menu.
@MainActor
final class ShelfServicesProvider: NSObject {
    static let shared = ShelfServicesProvider()

    weak var appState: AppState?

    @objc func addToShelf(
        _ pasteboard: NSPasteboard,
        userData: String?,
        error: AutoreleasingUnsafeMutablePointer<NSString>
    ) {
        guard let urls = pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL], !urls.isEmpty else {
            error.pointee = "No files to add."
            return
        }

        guard let appState else {
            error.pointee = "INSPOT is still starting."
            return
        }

        let actions = LibraryActions(context: Store.container.mainContext, app: appState)

        Task { @MainActor in
            let created = await actions.importFiles(urls, into: nil)

            if let first = created.first {
                appState.selection = .allItems
                appState.selectedAssetIDs = [first.id]
            }
            NSApp.activate(ignoringOtherApps: true)
            if let window = NSApp.windows.first(where: { !($0 is NSPanel) && $0.canBecomeMain }) {
                window.makeKeyAndOrderFront(nil)
            }
        }
    }
}

/// AppKit delegate: keeps the app alive after the main window closes so the local API
/// server and background video downloads keep running, and reopens the main window on Dock click.
@MainActor
final class ShelfAppDelegate: NSObject, NSApplicationDelegate {
    var openMainWindow: (() -> Void)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        LibraryLocation.ensureDirectories()
        NSApp.servicesProvider = ShelfServicesProvider.shared
        NSUpdateDynamicServices()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            CaptureService.shared.handleURLScheme(url)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            openMainWindow?()
        }
        NSApp.activate(ignoringOtherApps: true)
        if let window = NSApp.windows.first(where: { !($0 is NSPanel) && $0.canBecomeMain }) {
            window.makeKeyAndOrderFront(nil)
        }
        return true
    }
}
