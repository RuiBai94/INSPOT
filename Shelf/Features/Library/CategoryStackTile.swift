import SwiftUI
import ShelfUI

/// A category in the content area, drawn as a stack of its own (or descendant) newest items.
struct CategoryStackTile: View {
    let category: ShelfCategory
    let isSelected: Bool
    let isDropTarget: Bool

    @State private var previews: [Image?] = []

    var body: some View {
        StackedCards(
            name: category.name,
            count: category.recursiveItemCount,
            previews: previews,
            isSelected: isSelected,
            isDropTarget: isDropTarget,
            placeholderSymbol: category.symbolName
        )
        .task(id: previewKey) {
            previews = await loadPreviews()
        }
    }

    /// Reloads when the newest few items change, so the stack keeps up with edits
    /// without reloading on every unrelated redraw.
    private var previewKey: String {
        newestAssets.map { "\($0.id)-\($0.thumbnailRevision)" }.joined()
    }

    /// Collects non-trashed assets from this folder and (when needed) descendant folders,
    /// avoiding synchronous disk I/O inside `body`.
    private var newestAssets: [Asset] {
        var collected: [Asset] = []
        var visited = Set<UUID>()
        func gather(_ node: ShelfCategory) {
            guard visited.insert(node.id).inserted else { return }
            collected.append(contentsOf: node.assets.filter { !$0.isTrashed })
            for child in node.children {
                gather(child)
            }
        }
        gather(category)

        let sorted = collected.sorted { lhs, rhs in
            let l = coverPriority(lhs)
            let r = coverPriority(rhs)
            if l != r { return l < r }
            return lhs.addedAt > rhs.addedAt
        }

        guard let coverID = category.coverAssetID,
              let cover = sorted.first(where: { $0.id == coverID })
        else {
            return Array(sorted.prefix(3))
        }

        return [cover] + sorted.filter { $0.id != coverID }.prefix(2)
    }

    private func coverPriority(_ asset: Asset) -> Int {
        if asset.isProject { return 5 }
        if asset.isLink {
            return asset.thumbnailRevision > 0 ? 3 : 6
        }

        switch asset.kind {
        case .image:
            switch asset.fileExtension.lowercased() {
            case "jpg", "jpeg": return 0
            case "png": return 1
            default: return 2
            }
        case .svg, .video:
            return 2
        default:
            return 4
        }
    }

    private func loadPreviews() async -> [Image?] {
        var images: [Image?] = []

        for asset in newestAssets {
            let decoded = await ThumbnailStore.thumbnail(
                id: asset.id,
                revision: asset.thumbnailRevision,
                bookmark: asset.bookmark,
                originalPath: asset.originalPath
            )
            images.append(decoded.map { Image(nsImage: $0.image) })
        }
        return images
    }
}
