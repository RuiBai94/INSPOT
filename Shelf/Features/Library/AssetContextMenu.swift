import InspoCore
import SwiftData
import SwiftUI

/// Right-click actions on an asset — automatically multi-select aware (Eagle / Finder style).
struct AssetContextMenu: View {
    let asset: Asset
    let actions: LibraryActions

    @Environment(AppState.self) private var app
    @Query private var allAssets: [Asset]
    @Query(sort: \ShelfCategory.createdAt) private var categories: [ShelfCategory]

    /// If the right-clicked asset is part of a multi-selection, apply batch operations to all selected items.
    private var targetAssets: [Asset] {
        if app.selectedAssetIDs.count > 1 && app.selectedAssetIDs.contains(asset.id) {
            let matches = allAssets.filter { app.selectedAssetIDs.contains($0.id) }
            return matches.isEmpty ? [asset] : matches
        }
        return [asset]
    }

    private var isBatch: Bool { targetAssets.count > 1 }

    var body: some View {
        if asset.isTrashed {
            Button(isBatch ? String(localized: "Restore \(targetAssets.count) Items") : String(localized: "Restore")) {
                actions.restoreFromTrash(targetAssets)
            }
            Divider()
            Button(
                isBatch ? String(localized: "Delete \(targetAssets.count) Items Permanently") : String(localized: "Delete Permanently"),
                role: .destructive
            ) {
                if !isBatch { app.selectedAssetIDs = [asset.id] }
                app.isConfirmingPermanentDelete = true
            }
        } else if isBatch {
            // Multi-selection batch context menu (Eagle style)
            Button("Quick Classify (\(targetAssets.count) Items)...") {
                app.isPresentingQuickClassify = true
            }

            Menu("Move \(targetAssets.count) Items to Collection") {
                ForEach(categories) { category in
                    Button(category.name) {
                        actions.move(targetAssets, to: category)
                        app.showToast(String(localized: "Collected into \"\(category.name)\""))
                    }
                }
                if !categories.isEmpty { Divider() }
                Button("No Collection") { actions.move(targetAssets, to: nil) }
            }

            Menu("Rate \(targetAssets.count) Items") {
                ForEach((1...5).reversed(), id: \.self) { stars in
                    Button(String(repeating: "★", count: stars)) {
                        actions.setRating(targetAssets, rating: stars)
                    }
                }
                Divider()
                Button("Clear Rating") { actions.setRating(targetAssets, rating: 0) }
            }

            Button("Export \(targetAssets.count) Items to Folder...") {
                actions.exportAssets(targetAssets)
            }

            Divider()

            Button("Move \(targetAssets.count) Items to Trash", role: .destructive) {
                actions.moveToTrash(targetAssets)
            }
        } else {
            Button("Open") { actions.open(asset) }
            Button("Quick Look") {
                if asset.isLink {
                    actions.quickLook(asset)
                } else {
                    app.selectedAssetIDs = [asset.id]
                    app.expandedAssetID = asset.id
                }
            }
            if asset.isLink {
                Button("Fetch Preview") {
                    Task { await actions.fetchLinkPreview(asset) }
                }
            } else {
                Button("Reveal in Finder") { actions.revealInFinder(asset) }
            }
            Button("Copy") { actions.copy(asset) }

            Divider()

            Button("Quick Classify...") {
                app.selectedAssetIDs = [asset.id]
                app.isPresentingQuickClassify = true
            }

            Menu("Move to Collection") {
                ForEach(categories) { category in
                    Button(category.name) { actions.move([asset], to: category) }
                }
                if !categories.isEmpty {
                    Divider()
                }
                Button("No Collection") { actions.move([asset], to: nil) }
            }

            if asset.category != nil {
                Button("Set as Collection Cover") { actions.setAsCover(asset) }
            }

            Button("Get Info") {
                app.selectedAssetIDs = [asset.id]
                app.inspectorPresented = true
            }

            Divider()

            Button("Move to Trash", role: .destructive) {
                actions.moveToTrash([asset])
            }
        }
    }
}
