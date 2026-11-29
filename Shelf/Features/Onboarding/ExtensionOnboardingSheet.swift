import AppKit
import ShelfUI
import SwiftUI

/// Guides the user through loading the unpacked Chrome extension for INSPOT.
struct ExtensionOnboardingSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var copiedURL = false

    private var extensionDir: URL { LibraryLocation.chromeExtensionDirectory }
    private var extensionInstalled: Bool {
        FileManager.default.fileExists(atPath: extensionDir.appending(path: "manifest.json").path)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            VStack(alignment: .leading, spacing: Spacing.xs) {
                Text("Chrome Extension Setup")
                    .font(.title3.weight(.semibold))
                Text("Drag images from Pinterest, Behance, Dribbble, or any website straight into your folders, and save inspiring sites in one click.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            VStack(alignment: .leading, spacing: Spacing.m) {
                step(1, "Open chrome://extensions in Google Chrome.")
                step(2, "Turn on Developer Mode in the top-right corner.")
                step(3, "Click Load unpacked and select the INSPOT ChromeExtension folder.")
            }

            HStack(spacing: Spacing.m) {
                Button("Reveal Extension Folder") {
                    LibraryLocation.ensureDirectories()
                    NSWorkspace.shared.activateFileViewerSelecting([extensionDir])
                }
                .buttonStyle(.shelfPrimary)

                Button(copiedURL ? "Copied!" : "Copy chrome://extensions") {
                    let pb = NSPasteboard.general
                    pb.clearContents()
                    pb.setString("chrome://extensions", forType: .string)
                    copiedURL = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        copiedURL = false
                    }
                }
                .buttonStyle(.shelfSecondary)
            }

            if !extensionInstalled {
                Text("Tip: Run scripts/install.sh or point Chrome to the project's ChromeExtension folder.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .buttonStyle(.shelfPrimary)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(Spacing.xl)
        .frame(width: 480)
        .onAppear {
            UserDefaults.standard.set(true, forKey: "didOpenExtensionGuide")
        }
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Spacing.m) {
            Text("\(number)")
                .font(.shelfNumeric(12))
                .foregroundStyle(.secondary)
                .frame(width: 22, height: 22)
                .background(Color.shelfWell, in: .circle)

            Text(text)
                .font(.callout)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
