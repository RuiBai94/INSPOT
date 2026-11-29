import Foundation
import InspoCore
import Observation
import SwiftData

struct EagleImportSummary: Sendable {
    let foldersCreated: Int
    let itemsImported: Int
    let itemsSkipped: Int
}

/// Imports an Eagle `.library` bundle into INSPOT (nested folders + batched copy-ingest).
@MainActor
@Observable
final class EagleImporter {
    var isRunning = false
    var processed = 0
    var total = 0
    var statusText = ""
    var summary: EagleImportSummary?
    var errorMessage: String?

    func run(libraryURL: URL) async {
        isRunning = true
        processed = 0
        total = 0
        summary = nil
        errorMessage = nil
        statusText = "Reading Eagle library…"

        defer { isRunning = false }

        let parsed: ParsedEagleLibrary
        do {
            parsed = try await Task.detached(priority: .userInitiated) {
                try EagleLibrary.parse(at: libraryURL)
            }.value
        } catch {
            errorMessage = error.localizedDescription
            return
        }

        let context = Store.container.mainContext
        var folderMap: [String: ShelfCategory] = [:]
        var foldersCreated = 0

        func createFolders(_ nodes: [EagleFolder], parent: ShelfCategory?) {
            for (idx, node) in nodes.enumerated() {
                let category = ShelfCategory(name: node.name)
                category.parent = parent
                category.sortIndex = idx
                context.insert(category)
                folderMap[node.id] = category
                foldersCreated += 1
                createFolders(node.children, parent: category)
            }
        }
        createFolders(parsed.folders, parent: nil)
        try? context.save()

        let activeItems = parsed.items.filter { !$0.isDeleted }
        let deletedSkipped = parsed.items.count - activeItems.count
        total = activeItems.count

        var importedCount = 0
        var skippedCount = deletedSkipped
        let batchSize = 50

        for start in stride(from: 0, to: activeItems.count, by: batchSize) {
            let end = min(start + batchSize, activeItems.count)
            let slice = Array(activeItems[start..<end])
            statusText = "Importing \(end) of \(activeItems.count)…"

            let preparedBatch: [(item: EagleItem, file: ImportedFile?)] = await Task.detached(priority: .userInitiated) {
                var results: [(EagleItem, ImportedFile?)] = []
                for item in slice {
                    guard let srcURL = item.fileURL,
                          FileManager.default.fileExists(atPath: srcURL.path)
                    else {
                        results.append((item, nil))
                        continue
                    }
                    guard let ingested = try? LibraryStorage.ingest(srcURL, mode: .copy, preferredName: item.name) else {
                        results.append((item, nil))
                        continue
                    }
                    let prepared = await ImportService.prepare(url: ingested)
                    if prepared == nil {
                        LibraryStorage.trash(originalPath: ingested.path)
                    }
                    results.append((item, prepared))
                }
                return results
            }.value

            for (item, prepared) in preparedBatch {
                processed += 1
                guard let file = prepared else {
                    skippedCount += 1
                    continue
                }

                let category = item.folders.first.flatMap { folderMap[$0] }
                let colors = item.dominantColors.isEmpty ? file.dominantColors : item.dominantColors
                let asset = Asset(
                    name: item.name.isEmpty ? file.name : item.name,
                    kind: file.kind,
                    bookmark: file.bookmark,
                    originalPath: file.originalPath,
                    fileSize: file.fileSize,
                    pixelWidth: file.pixelWidth > 0 ? file.pixelWidth : item.width,
                    pixelHeight: file.pixelHeight > 0 ? file.pixelHeight : item.height,
                    contentCreatedAt: file.createdAt,
                    contentModifiedAt: file.modifiedAt,
                    dominantColors: colors,
                    category: category
                )
                asset.durationSeconds = file.durationSeconds
                asset.tags = item.tags
                asset.note = item.annotation
                asset.rating = max(0, min(5, item.star))
                if !item.url.isEmpty {
                    asset.sourceURLString = item.url
                    asset.linkURLString = item.url
                    if let parsedURL = URL(string: item.url) {
                        asset.platform = MediaSite.detect(parsedURL).rawValue
                    }
                }
                context.insert(asset)
                importedCount += 1
            }

            try? context.save()
        }

        statusText = "Done"
        summary = EagleImportSummary(
            foldersCreated: foldersCreated,
            itemsImported: importedCount,
            itemsSkipped: skippedCount
        )
    }
}
