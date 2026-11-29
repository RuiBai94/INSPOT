import AppKit
import Foundation
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

/// Writes to the library. Held by views and app-level capture services so mutations
/// stay in one place.
@MainActor
struct LibraryActions {
    let context: ModelContext
    let app: AppState

    /// Creates a category and optionally drops straight into inline rename, like Finder.
    @discardableResult
    func createCategory(
        name: String = String(localized: "New Collection"),
        parent: ShelfCategory? = nil,
        focusForRename: Bool = true
    ) -> ShelfCategory {
        let category = ShelfCategory(name: name)
        category.parent = parent
        context.insert(category)
        try? context.save()

        if focusForRename {
            if let parent {
                app.expandedCategoryIDs.insert(parent.id)
            }
            app.selection = .category(category.id)
            app.renamingCategoryID = category.id
        }
        return category
    }

    /// Categories every new library starts with. Seeded once, and never re-created
    /// if the user renames or deletes them.
    static var defaultCategoryNames: [String] {
        [
            String(localized: "Design Inspo"),
            String(localized: "Icons"),
            String(localized: "Websites"),
            String(localized: "Logos"),
            String(localized: "Motion & Video"),
            String(localized: "Typography")
        ]
    }

    private static let starterEnglishToLocalized: [String: String] = [
        "Design Inspo": String(localized: "Design Inspo"),
        "Icons": String(localized: "Icons"),
        "Websites": String(localized: "Websites"),
        "Logos": String(localized: "Logos"),
        "Motion & Video": String(localized: "Motion & Video"),
        "Typography": String(localized: "Typography")
    ]

    private static let seedKey = "didSeedDefaultCategories"
    private static let localizeStarterKey = "didLocalizeStarterCategoriesV1"

    func seedDefaultCategoriesIfNeeded() {
        let defaults = UserDefaults.standard
        if !defaults.bool(forKey: Self.seedKey) {
            defaults.set(true, forKey: Self.seedKey)

            let existing = (try? context.fetch(FetchDescriptor<ShelfCategory>())) ?? []
            let taken = Set(existing.map(\.name))

            for (index, name) in Self.defaultCategoryNames.enumerated() where !taken.contains(name) {
                let cat = ShelfCategory(name: name)
                cat.sortIndex = index
                context.insert(cat)
                do {
                    try context.save()
                } catch {
                    app.importError = "Could not create the default collection \(name)."
                    return
                }
            }
        }

        // One-time localization of untouched English starter folder names when running in Chinese.
        if !defaults.bool(forKey: Self.localizeStarterKey) {
            defaults.set(true, forKey: Self.localizeStarterKey)
            let preferred = Locale.preferredLanguages.first ?? ""
            if preferred.hasPrefix("zh"),
               let existing = try? context.fetch(FetchDescriptor<ShelfCategory>()) {
                var changed = false
                for cat in existing {
                    if let localized = Self.starterEnglishToLocalized[cat.name], localized != cat.name {
                        cat.name = localized
                        changed = true
                    }
                }
                if changed { try? context.save() }
            }
        }
    }

    /// Adds a link. The Open Graph fetch only happens when the user has turned link
    /// previews on, otherwise the card falls back to the domain and title.
    func addLink(_ urlString: String, title: String?, into category: ShelfCategory?) async {
        var trimmed = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        if !trimmed.lowercased().hasPrefix("http") {
            trimmed = "https://" + trimmed
        }
        guard let url = URL(string: trimmed), url.host() != nil else {
            app.importError = "That does not look like a valid web address."
            return
        }

        let host = url.host() ?? trimmed
        let asset = Asset(
            name: title?.isEmpty == false ? title! : host,
            kind: .link,
            bookmark: nil,
            originalPath: "",
            category: category
        )
        asset.linkURLString = url.absoluteString
        asset.sourceURLString = url.absoluteString
        context.insert(asset)
        try? context.save()

        guard case .done(let preview) = await LinkPreviewService.fetch(for: url) else { return }

        asset.previewFetchedAt = Date()
        if let fetchedTitle = preview.title, title?.isEmpty != false {
            asset.name = fetchedTitle
        }
        if let imageData = preview.imageData {
            ThumbnailCache.store(imageData, id: asset.id)
            asset.thumbnailRevision += 1
        }
        try? context.save()
    }

    func setIcon(_ category: ShelfCategory, symbol: String) {
        category.symbolName = symbol
        category.customIconData = nil
        try? context.save()
    }

    func setCustomIcon(_ category: ShelfCategory, data: Data?) {
        category.customIconData = data
        try? context.save()
    }

    /// Fronts the category's card stack with this asset's preview.
    func setAsCover(_ asset: Asset) {
        guard let category = asset.category else { return }
        category.coverAssetID = asset.id
        try? context.save()
    }

    /// Runs the on device classifier gently over assets whose thumbnails are already
    /// cached on disk, capped per pass so launching a huge library stays idle and cool.
    func backfillVisionLabels() async {
        let descriptor = FetchDescriptor<Asset>(sortBy: [SortDescriptor(\.addedAt, order: .reverse)])
        let pending = ((try? context.fetch(descriptor)) ?? [])
            .filter { !$0.visionScanned && VisionTagger.supports($0.kind) && ThumbnailCache.hasCached(id: $0.id) }
            .prefix(40)

        var scanned = 0
        for asset in pending {
            guard let data = await ThumbnailCache.thumbnailData(
                id: asset.id, bookmark: asset.bookmark, originalPath: asset.originalPath
            ) else {
                continue
            }
            asset.visionLabels = await VisionTagger.labels(for: data)
            asset.visionScanned = true
            scanned += 1
            if scanned.isMultiple(of: 10) {
                try? context.save()
            }
            try? await Task.sleep(for: .milliseconds(120))
        }
        if scanned > 0 {
            try? context.save()
        }
    }

    func fetchLinkPreview(_ asset: Asset) async {
        guard asset.isLink, let url = asset.linkURL,
              case .done(let preview) = await LinkPreviewService.fetch(for: url)
        else { return }

        asset.previewFetchedAt = Date()
        if let imageData = preview.imageData {
            ThumbnailCache.store(imageData, id: asset.id)
            asset.thumbnailRevision += 1
        }
        if let title = preview.title, asset.name == asset.linkDomain || asset.name == asset.linkURL?.host() {
            asset.name = title
        }
        try? context.save()
    }

    func backfillLinkPreviews() async {
        guard LinkPreviewService.isEnabled else { return }

        let descriptor = FetchDescriptor<Asset>()
        let links = ((try? context.fetch(descriptor)) ?? [])
            .filter { $0.isLink && $0.previewFetchedAt == nil }

        for link in links {
            guard let url = link.linkURL,
                  case .done(let preview) = await LinkPreviewService.fetch(for: url)
            else { continue }

            link.previewFetchedAt = Date()
            if let imageData = preview.imageData {
                ThumbnailCache.store(imageData, id: link.id)
                link.thumbnailRevision += 1
            }
            if let title = preview.title, link.name == link.linkDomain || link.name == link.linkURL?.host() {
                link.name = title
            }
        }
        try? context.save()
    }

    func rename(_ category: ShelfCategory, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        category.name = trimmed.isEmpty ? "New Collection" : trimmed
        try? context.save()
    }

    func delete(_ category: ShelfCategory) {
        let deletedID = category.id
        let parent = category.parent
        for child in category.children {
            child.parent = parent
        }
        for asset in category.assets {
            asset.category = nil
        }
        // Also strip deletedID from any assets referencing it via extraCategoryIDs.
        if let allAssets = try? context.fetch(FetchDescriptor<Asset>()) {
            for asset in allAssets where asset.extraCategoryIDs.contains(deletedID) {
                asset.extraCategoryIDs.removeAll { $0 == deletedID }
            }
        }
        context.delete(category)
        try? context.save()

        if app.selection == .category(deletedID) {
            app.selection = .allItems
        }
    }

    /// Eagle-style import: copies files into `Items/<UUID>/` and creates SwiftData assets.
    /// Plain folders recursively import their supported media into a new collection named after the folder.
    @discardableResult
    func importFiles(_ urls: [URL], into category: ShelfCategory?) async -> [Asset] {
        var created: [Asset] = []
        var regularURLs: [URL] = []
        var folderURLs: [URL] = []

        for url in urls {
            let values = try? url.resourceValues(forKeys: [.contentTypeKey, .isDirectoryKey])
            if values?.contentType?.conforms(to: .folder) == true {
                folderURLs.append(url)
            } else {
                regularURLs.append(url)
            }
        }

        if !regularURLs.isEmpty {
            let copied = await copyAndPrepare(urls: regularURLs)
            for file in copied {
                created.append(insertAsset(from: file, into: category))
            }
        }

        for folder in folderURLs {
            let discovered = await Task.detached(priority: .userInitiated) {
                ImportService.discoverSupportedFiles(in: folder)
            }.value
            guard !discovered.isEmpty else { continue }

            let folderCategory = ShelfCategory(name: folder.lastPathComponent)
            folderCategory.parent = category
            context.insert(folderCategory)

            let copied = await copyAndPrepare(urls: discovered)
            for file in copied {
                created.append(insertAsset(from: file, into: folderCategory))
            }
        }

        if created.isEmpty {
            app.importError = "Those files are not types INSPOT collects."
            return []
        }

        try? context.save()
        return created
    }

    /// Imports a file that has ALREADY been moved/copied into `LibraryLocation.itemsDirectory`.
    @discardableResult
    func importIngestedFile(
        _ ingestedURL: URL,
        into category: ShelfCategory?,
        preferredName: String? = nil,
        sourceURL: String = "",
        mediaURL: String = "",
        platform: String = "",
        uploader: String = "",
        durationOverride: Double = 0,
        tags: [String] = []
    ) async -> Asset? {
        guard let file = await ImportService.prepare(url: ingestedURL) else {
            return nil
        }
        let asset = insertAsset(from: file, into: category)
        if let preferredName, !preferredName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            asset.name = preferredName
        }
        asset.sourceURLString = sourceURL
        if !sourceURL.isEmpty {
            asset.linkURLString = sourceURL
        }
        asset.mediaURLString = mediaURL
        asset.platform = platform
        asset.uploader = uploader
        if durationOverride > 0 {
            asset.durationSeconds = durationOverride
        }
        if !tags.isEmpty {
            asset.tags = tags
        }
        try? context.save()
        return asset
    }

    private func copyAndPrepare(urls: [URL]) async -> [ImportedFile] {
        await Task.detached(priority: .userInitiated) {
            var ingested: [URL] = []
            for url in urls {
                guard !ImportExclusions.excludes(url) else { continue }
                let type = try? url.resourceValues(forKeys: [.contentTypeKey]).contentType
                guard let type, ItemKind.matching(type) != nil else { continue }
                if let copyURL = try? LibraryStorage.ingest(url, mode: .copy) {
                    ingested.append(copyURL)
                }
            }
            return await ImportService.prepare(urls: ingested)
        }.value
    }

    private func insertAsset(from file: ImportedFile, into category: ShelfCategory?) -> Asset {
        let asset = Asset(
            name: file.name,
            kind: file.kind,
            bookmark: file.bookmark,
            originalPath: file.originalPath,
            fileSize: file.fileSize,
            pixelWidth: file.pixelWidth,
            pixelHeight: file.pixelHeight,
            contentCreatedAt: file.createdAt,
            contentModifiedAt: file.modifiedAt,
            dominantColors: file.dominantColors,
            category: category
        )
        asset.durationSeconds = file.durationSeconds
        context.insert(asset)
        return asset
    }

    /// Handles inspo://add from browser extensions.
    func addFromWeb(imageURL: URL, pageURL: URL?, title: String?) async {
        let result = await CaptureService.shared.collectImage(
            imageURL: imageURL,
            pageURL: pageURL,
            title: title
        )
        if !result.ok, let err = result.error {
            app.importError = err
        }
    }

    func move(_ assets: [Asset], to category: ShelfCategory?) {
        for asset in assets {
            asset.category = category
            if let id = category?.id {
                asset.extraCategoryIDs.removeAll { $0 == id }
            } else {
                asset.extraCategoryIDs.removeAll()
            }
        }
        try? context.save()
    }

    /// Adds assets to an additional folder without removing them from existing folders (Eagle multi-folder).
    func addToCategory(_ assets: [Asset], category: ShelfCategory) {
        for asset in assets {
            if asset.category == nil {
                asset.category = category
            } else if asset.category?.id != category.id && !asset.extraCategoryIDs.contains(category.id) {
                asset.extraCategoryIDs.append(category.id)
            }
        }
        try? context.save()
    }

    /// Removes one folder membership from an asset.
    func removeFromCategory(_ asset: Asset, categoryID: UUID) {
        if asset.category?.id == categoryID {
            asset.category = nil
            // Promote first extra folder to primary if available.
            if let nextID = asset.extraCategoryIDs.first {
                asset.extraCategoryIDs.removeFirst()
                let cats = (try? context.fetch(FetchDescriptor<ShelfCategory>())) ?? []
                asset.category = cats.first { $0.id == nextID }
            }
        } else {
            asset.extraCategoryIDs.removeAll { $0 == categoryID }
        }
        try? context.save()
    }

    func renameAsset(_ asset: Asset, to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != asset.name else { return }
        asset.name = trimmed
        try? context.save()
    }

    func move(ids: [UUID], to category: ShelfCategory?) {
        let descriptor = FetchDescriptor<Asset>()
        guard let all = try? context.fetch(descriptor) else { return }
        move(all.filter { ids.contains($0.id) }, to: category)
    }

    /// Moves a collection under `newParent` (or top-level if nil), guarding against cycles.
    @discardableResult
    func reparent(_ category: ShelfCategory, under newParent: ShelfCategory?) -> Bool {
        if let newParent, category.id == newParent.id || category.isAncestor(of: newParent) {
            return false
        }
        category.parent = newParent
        if let newParent {
            app.expandedCategoryIDs.insert(newParent.id)
        }
        try? context.save()
        return true
    }

    func setRating(_ assets: [Asset], rating: Int) {
        let clamped = max(0, min(5, rating))
        for asset in assets {
            asset.rating = clamped
        }
        try? context.save()
    }

    /// Soft-deletes assets into the in-app Trash (Eagle-style) so they can be viewed and restored.
    func moveToTrash(_ assets: [Asset]) {
        let now = Date()
        let active = assets.filter { !$0.isTrashed }
        guard !active.isEmpty else { return }
        for asset in active {
            asset.trashedAt = now
        }
        try? context.save()
        let ids = Set(active.map(\.id))
        app.selectedAssetIDs.subtract(ids)
        if let expanded = app.expandedAssetID, ids.contains(expanded) {
            app.expandedAssetID = nil
        }
        app.showToast(
            active.count == 1
                ? String(localized: "Moved to Trash")
                : String(localized: "Moved \(active.count) items to Trash")
        )
    }

    func moveToTrash(ids: [UUID]) {
        let descriptor = FetchDescriptor<Asset>()
        guard let all = try? context.fetch(descriptor) else { return }
        moveToTrash(all.filter { ids.contains($0.id) })
    }

    /// Restores soft-deleted assets from Trash back to their original collections.
    func restoreFromTrash(_ assets: [Asset]) {
        let trashed = assets.filter(\.isTrashed)
        guard !trashed.isEmpty else { return }
        for asset in trashed {
            asset.trashedAt = nil
        }
        try? context.save()
        app.selectedAssetIDs.subtract(Set(trashed.map(\.id)))
        app.showToast(
            trashed.count == 1
                ? String(localized: "Restored item")
                : String(localized: "Restored \(trashed.count) items")
        )
    }

    /// Permanently deletes assets from the library and moves their library-managed copies to macOS Trash.
    func permanentlyDelete(_ assets: [Asset]) {
        guard !assets.isEmpty else { return }
        let ids = Set(assets.map(\.id))
        for asset in assets {
            if !asset.isLink {
                LibraryStorage.trash(originalPath: asset.originalPath)
            }
            ThumbnailCache.removeCached(id: asset.id)
            context.delete(asset)
        }
        try? context.save()
        app.selectedAssetIDs.subtract(ids)
        if let expanded = app.expandedAssetID, ids.contains(expanded) {
            app.expandedAssetID = nil
        }
    }

    /// Permanently deletes every asset and inspiration website currently in the in-app Trash.
    func emptyTrash() {
        let descriptor = FetchDescriptor<Asset>()
        if let all = try? context.fetch(descriptor) {
            let trashed = all.filter(\.isTrashed)
            permanentlyDelete(trashed)
        }
        if let allSites = try? context.fetch(FetchDescriptor<InspirationSite>()) {
            for site in allSites where site.isTrashed {
                SiteSnapshotService.shared.removeSnapshot(for: site.id)
                context.delete(site)
            }
            try? context.save()
        }
        app.showToast(String(localized: "Trash emptied"))
    }

    /// Compatibility alias: moves assets to the in-app Trash.
    func remove(_ assets: [Asset]) {
        moveToTrash(assets)
    }

    func revealInFinder(_ asset: Asset) {
        handingOff(asset) { NSWorkspace.shared.activateFileViewerSelecting([$0]) }
    }

    func open(_ asset: Asset) {
        handingOff(asset) { NSWorkspace.shared.open($0) }
    }

    func quickLook(_ asset: Asset) {
        handingOff(asset) { app.quickLookURL = $0 }
    }

    func copy(_ asset: Asset) {
        AssetPasteboard.copy(asset)
    }

    /// Batch-exports selected media files into a user-chosen folder (copies original files safely).
    func exportAssets(_ assets: [Asset]) {
        let fileAssets = assets.filter { !$0.isLink }
        guard !fileAssets.isEmpty else { return }

        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "Export Here")

        guard panel.runModal() == .OK, let destDir = panel.url else { return }

        let fm = FileManager.default
        var exported = 0
        for asset in fileAssets {
            guard let src = BookmarkStore.resolveURL(asset.bookmark, fallbackPath: asset.originalPath),
                  fm.fileExists(atPath: src.path) else { continue }
            let rawName = asset.displayName
                .replacingOccurrences(of: "/", with: "-")
                .replacingOccurrences(of: ":", with: "-")
            let base = (rawName as NSString).deletingPathExtension
            let ext = src.pathExtension
            var candidate = destDir.appending(path: ext.isEmpty ? base : "\(base).\(ext)")
            var suffix = 2
            while fm.fileExists(atPath: candidate.path) {
                candidate = destDir.appending(path: ext.isEmpty ? "\(base) \(suffix)" : "\(base) \(suffix).\(ext)")
                suffix += 1
            }
            if (try? fm.copyItem(at: src, to: candidate)) != nil {
                exported += 1
            }
        }

        if exported > 0 {
            app.showToast(String(localized: "Exported \(exported) item(s)"))
            NSWorkspace.shared.activateFileViewerSelecting([destDir])
        }
    }

    private func handingOff(_ asset: Asset, _ body: (URL) -> Void) {
        if asset.isLink {
            if let url = asset.linkURL { body(url) }
            return
        }

        guard let url = BookmarkStore.resolveURL(asset.bookmark, fallbackPath: asset.originalPath) else {
            return
        }
        body(url)
    }
}
