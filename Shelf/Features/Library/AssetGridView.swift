import AppKit
import SwiftUI
import ShelfUI

/// Preference key reporting every rendered masonry tile's frame in `"assetGridSpace"`
/// so rubber-band marquee selection hits tiles pixel-accurately regardless of scroll offset.
struct AssetTileFramesPreferenceKey: PreferenceKey {
    static let defaultValue: [UUID: CGRect] = [:]
    static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

/// Preview-first masonry grid with:
/// - Isolated per-tile video hover preview (moving cursor never invalidates sibling tiles)
/// - Full real-file drag-out (`AssetDragHelper`)
/// - Tile frame reporting for smooth rubber-band marquee box-selection
struct AssetGridView: View {
    let assets: [Asset]
    let actions: LibraryActions

    @Environment(AppState.self) private var app
    @FocusState private var gridFocused: Bool

    /// Chunked into lazy sections so libraries with thousands of assets only
    /// lay out and decode thumbnails near the viewport while preserving masonry columns.
    private var chunks: [[Asset]] {
        let size = 60
        guard assets.count > size else { return assets.isEmpty ? [] : [assets] }
        return stride(from: 0, to: assets.count, by: size).map {
            Array(assets[$0..<min($0 + size, assets.count)])
        }
    }

    var body: some View {
        LazyVStack(alignment: .leading, spacing: Spacing.l) {
            ForEach(Array(chunks.enumerated()), id: \.offset) { _, chunk in
                MasonryLayout(columnWidth: app.gridSize, spacing: Spacing.l) {
                    ForEach(chunk) { asset in
                        AssetGridTileView(
                            asset: asset,
                            isSelected: app.selectedAssetIDs.contains(asset.id),
                            actions: actions,
                            onSelect: { select(asset) },
                            onOpenLightbox: {
                                if asset.isLink {
                                    actions.open(asset)
                                } else {
                                    app.selectedAssetIDs = [asset.id]
                                    app.expandedAssetID = asset.id
                                }
                            },
                            dragProvider: {
                                AssetDragHelper.itemProvider(for: asset, selectedIDs: app.selectedAssetIDs)
                            }
                        )
                    }
                }
            }
        }
        .focusable()
        .focusEffectDisabled()
        .focused($gridFocused)
    }

    private func select(_ asset: Asset) {
        if let window = NSApp.keyWindow, window.firstResponder is NSText {
            window.makeFirstResponder(nil)
        }
        gridFocused = true

        if NSEvent.modifierFlags.contains(.command) {
            if app.selectedAssetIDs.contains(asset.id) {
                app.selectedAssetIDs.remove(asset.id)
            } else {
                app.selectedAssetIDs.insert(asset.id)
            }
        } else if NSEvent.modifierFlags.contains(.shift), !app.selectedAssetIDs.isEmpty {
            extendSelection(to: asset)
        } else {
            app.selectedAssetIDs = [asset.id]
        }
    }

    private func extendSelection(to asset: Asset) {
        guard let target = assets.firstIndex(where: { $0.id == asset.id }),
              let anchor = assets.firstIndex(where: { app.selectedAssetIDs.contains($0.id) })
        else {
            app.selectedAssetIDs = [asset.id]
            return
        }

        let range = anchor <= target ? anchor...target : target...anchor
        app.selectedAssetIDs.formUnion(assets[range].map(\.id))
    }
}

/// Isolated tile wrapper so hover state changes on a single video card NEVER force
/// the parent `AssetGridView` (or 59 sibling tiles) to re-evaluate `body`.
private struct AssetGridTileView: View {
    let asset: Asset
    let isSelected: Bool
    let actions: LibraryActions
    let onSelect: () -> Void
    let onOpenLightbox: () -> Void
    let dragProvider: () -> NSItemProvider

    @State private var isHoveringVideo = false

    private var badgeText: String? {
        if asset.kind == .video, let dur = asset.durationText {
            return dur
        }
        if asset.rating > 0 {
            return "★\(asset.rating)"
        }
        return nil
    }

    private func tileRatio(loaded: LoadedThumbnail?) -> CGFloat {
        let stored: CGFloat? = asset.pixelWidth > 0 && asset.pixelHeight > 0
            ? CGFloat(asset.pixelWidth) / CGFloat(asset.pixelHeight)
            : nil
        return loaded?.aspectRatio ?? stored ?? 1
    }

    var body: some View {
        ThumbnailProvider(asset: asset) { loaded in
            MasonryTile(
                name: asset.displayName,
                kindTitle: asset.kind.title,
                symbol: asset.kind.symbol,
                thumbnail: loaded?.image,
                aspectRatio: tileRatio(loaded: loaded),
                showsTransparency: loaded?.hasTransparency == true,
                isSelected: isSelected,
                badgeText: badgeText,
                onOpen: { actions.revealInFinder(asset) }
            )
            .overlay(alignment: .top) {
                if asset.kind == .video {
                    GeometryReader { geo in
                        let ratio = max(0.45, tileRatio(loaded: loaded))
                        let previewHeight = geo.size.width / ratio
                        VideoHoverPreviewOverlay(
                            asset: asset,
                            isHovering: isHoveringVideo
                        )
                        .frame(width: geo.size.width, height: min(previewHeight, max(0, geo.size.height - 20)))
                        .clipShape(RoundedRectangle.shelf(Radius.medium))
                    }
                    .allowsHitTesting(false)
                }
            }
        }
        .background(
            GeometryReader { geo in
                Color.clear.preference(
                    key: AssetTileFramesPreferenceKey.self,
                    value: [asset.id: geo.frame(in: .named("assetGridSpace"))]
                )
            }
        )
        .contentShape(.rect)
        .onHover { hovering in
            if asset.kind == .video {
                isHoveringVideo = hovering
            }
        }
        .onTapGesture(count: 2) { onOpenLightbox() }
        .onTapGesture(count: 1) { onSelect() }
        .onDrag(dragProvider)
        .contextMenu {
            AssetContextMenu(asset: asset, actions: actions)
        }
    }
}
