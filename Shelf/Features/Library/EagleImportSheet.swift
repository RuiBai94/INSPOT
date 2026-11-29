import AppKit
import ShelfUI
import SwiftUI

/// Guided sheet to import an existing `.library` package into INSPOT.
struct EagleImportSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var importer = EagleImporter()
    @State private var selectedURL: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            VStack(alignment: .leading, spacing: Spacing.xs) {
                Text("Import External Library")
                    .font(.title3.weight(.semibold))
                Text("Copies assets, nested folders, tags, notes, ratings, and source URLs from a .library folder into INSPOT without modifying the original.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if importer.isRunning {
                VStack(alignment: .leading, spacing: Spacing.s) {
                    ProgressView(value: importer.total > 0 ? Double(importer.processed) / Double(importer.total) : 0)
                    HStack {
                        Text(importer.statusText)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Spacer()
                        if importer.total > 0 {
                            Text("\(importer.processed) / \(importer.total)")
                                .font(.shelfNumeric(12))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            } else if let summary = importer.summary {
                VStack(alignment: .leading, spacing: Spacing.s) {
                    Label("Import Complete", systemImage: "checkmark.circle.fill")
                        .font(.headline)
                        .foregroundStyle(.green)
                    Text("Imported \(summary.itemsImported) item(s) and \(summary.foldersCreated) folder(s). Skipped \(summary.itemsSkipped).")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .padding(Spacing.m)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.shelfWell, in: RoundedRectangle.shelf(Radius.small))
            } else {
                HStack(spacing: Spacing.m) {
                    Button("Choose .library Folder...") {
                        pickEagleLibrary()
                    }
                    .buttonStyle(.shelfPrimary)

                    if let selectedURL {
                        Text(selectedURL.lastPathComponent)
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            }

            if let error = importer.errorMessage {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            HStack {
                Spacer()
                if importer.summary != nil {
                    Button("Done") { dismiss() }
                        .buttonStyle(.shelfPrimary)
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button("Cancel") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                        .disabled(importer.isRunning)

                    if let selectedURL, !importer.isRunning {
                        Button("Start Import") {
                            Task { await importer.run(libraryURL: selectedURL) }
                        }
                        .buttonStyle(.glassProminent)
                        .keyboardShortcut(.defaultAction)
                    }
                }
            }
        }
        .padding(Spacing.xl)
        .frame(width: 480)
    }

    private func pickEagleLibrary() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.treatsFilePackagesAsDirectories = true
        panel.prompt = String(localized: "Select Library")
        panel.message = String(localized: "Choose a .library folder to import into INSPOT")

        let pictures = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask)[0]
        let eagleSource = pictures.appending(path: "Eagle_Source", directoryHint: .isDirectory)
        panel.directoryURL = FileManager.default.fileExists(atPath: eagleSource.path) ? eagleSource : pictures

        if panel.runModal() == .OK, let url = panel.url {
            selectedURL = url
        }
    }
}
