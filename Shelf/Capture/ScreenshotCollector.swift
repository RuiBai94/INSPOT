import AppKit
import Foundation

/// Lightweight Eagle-style screenshot capture using macOS's native interactive `screencapture` CLI.
/// Zero third-party dependencies, crisp Retina DPI, saves straight into the INSPOT library.
enum ScreenshotCollector {
    @MainActor
    static func captureRegion(into category: ShelfCategory?, actions: LibraryActions, app: AppState) {
        let tempURL = FileManager.default.temporaryDirectory
            .appending(path: "INSPOT-Screenshot-\(UUID().uuidString).png")

        Task { @MainActor in
            let captured = await Task.detached(priority: .userInitiated) {
                Self.runInteractiveCapture(to: tempURL)
            }.value

            guard captured else {
                try? FileManager.default.removeItem(at: tempURL)
                return
            }

            let formatter = DateFormatter()
            formatter.dateFormat = "yyyy-MM-dd HH.mm.ss"
            let name = "\(String(localized: "Screenshot")) \(formatter.string(from: Date()))"

            do {
                let ingested = try LibraryStorage.ingest(tempURL, mode: .move, preferredName: name)
                if let asset = await actions.importIngestedFile(ingested, into: category, preferredName: name) {
                    app.selectedAssetIDs = [asset.id]
                    app.showToast(String(localized: "Captured screenshot"))
                }
            } catch {
                try? FileManager.default.removeItem(at: tempURL)
                app.importError = error.localizedDescription
            }
        }
    }

    private nonisolated static func runInteractiveCapture(to outputURL: URL) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = ["-i", "-s", outputURL.path]
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            return false
        }
        return process.terminationStatus == 0 && FileManager.default.fileExists(atPath: outputURL.path)
    }
}
