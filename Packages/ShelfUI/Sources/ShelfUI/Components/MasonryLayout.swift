import SwiftUI

/// Equal width columns, dynamic heights: each subview keeps its own aspect and
/// drops into whichever column is currently shortest. The Pinterest layout.
public struct MasonryLayout: Layout {
    private let columnWidth: CGFloat
    private let spacing: CGFloat

    /// - Parameter columnWidth: Target width. The actual width flexes so the
    ///   columns always fill the container edge to edge.
    public init(columnWidth: CGFloat, spacing: CGFloat = Spacing.l) {
        self.columnWidth = columnWidth
        self.spacing = spacing
    }

    private func safeWidth(_ proposed: CGFloat?) -> CGFloat {
        guard let proposed, proposed.isFinite, proposed > 0 else {
            return columnWidth * 2 + spacing
        }
        return min(proposed, 16_384)
    }

    private func columnCount(for width: CGFloat) -> Int {
        let denom = max(1, columnWidth + spacing)
        let raw = (safeWidth(width) + spacing) / denom
        guard raw.isFinite else { return 2 }
        return max(2, min(24, Int(raw)))
    }

    fileprivate struct Placement {
        var column: Int
        var y: CGFloat
        var height: CGFloat
    }

    /// The solution computed in sizeThatFits, reused by placeSubviews so each
    /// pass measures every subview once instead of twice.
    public struct Cache {
        fileprivate var width: CGFloat = -1
        fileprivate var targetColumnWidth: CGFloat = -1
        fileprivate var spacing: CGFloat = -1
        fileprivate var count: Int = -1
        fileprivate var heightFingerprint: CGFloat = -1
        fileprivate var placements: [Placement] = []
        fileprivate var columnWidth: CGFloat = 0
        fileprivate var height: CGFloat = 0
    }

    public func makeCache(subviews: Subviews) -> Cache { Cache() }

    public func updateCache(_ cache: inout Cache, subviews: Subviews) {
        // Invalidate cached placements whenever subviews change (e.g. sort order, folder switch, or thumbnail load)
        // so cards never reuse stale heights from previous assets.
        cache.width = -1
    }

    private func solve(
        width: CGFloat, subviews: Subviews
    ) -> (placements: [Placement], columnWidth: CGFloat, height: CGFloat) {
        let count = columnCount(for: width)
        let colWidth = (width - CGFloat(count - 1) * spacing) / CGFloat(count)

        var heights = [CGFloat](repeating: 0, count: count)
        var placements: [Placement] = []
        placements.reserveCapacity(subviews.count)

        for subview in subviews {
            let height = subview.sizeThatFits(
                ProposedViewSize(width: colWidth, height: nil)
            ).height

            let column = heights.indices.min { heights[$0] < heights[$1] } ?? 0
            let y = heights[column]
            placements.append(Placement(column: column, y: y, height: height))
            heights[column] = y + height + spacing
        }

        let total = (heights.max() ?? spacing) - spacing
        return (placements, colWidth, max(total, 0))
    }

    private func refresh(_ cache: inout Cache, width: CGFloat, subviews: Subviews) {
        guard cache.width != width
            || cache.targetColumnWidth != columnWidth
            || cache.spacing != spacing
            || cache.count != subviews.count
        else { return }
        let solved = solve(width: width, subviews: subviews)
        cache = Cache(
            width: width,
            targetColumnWidth: columnWidth,
            spacing: spacing,
            count: subviews.count,
            heightFingerprint: solved.height,
            placements: solved.placements,
            columnWidth: solved.columnWidth,
            height: solved.height
        )
    }

    public func sizeThatFits(
        proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache
    ) -> CGSize {
        let width = safeWidth(proposal.width)
        refresh(&cache, width: width, subviews: subviews)
        return CGSize(width: width, height: cache.height)
    }

    public func placeSubviews(
        in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache
    ) {
        refresh(&cache, width: safeWidth(bounds.width), subviews: subviews)

        for (index, placement) in cache.placements.enumerated() where index < subviews.count {
            let x = bounds.minX + CGFloat(placement.column) * (cache.columnWidth + spacing)
            subviews[index].place(
                at: CGPoint(x: x, y: bounds.minY + placement.y),
                proposal: ProposedViewSize(width: cache.columnWidth, height: placement.height)
            )
        }
    }
}

/// The classic transparency checkerboard, for previews of images that have an
/// alpha channel. Quiet grays that follow the appearance, so the pattern reads
/// as a surface in dark mode instead of a bright hole.
public struct CheckerboardView: View {
    private let square: CGFloat

    @Environment(\.colorScheme) private var colorScheme

    public init(square: CGFloat = 16) {
        self.square = square
    }

    public var body: some View {
        Canvas { context, size in
            let isDark = colorScheme == .dark
            let light = Color(.sRGB, white: isDark ? 0.16 : 0.97, opacity: 1)
            let dark = Color(.sRGB, white: isDark ? 0.22 : 0.92, opacity: 1)

            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(light))

            var y: CGFloat = 0
            var row = 0
            while y < size.height {
                var x: CGFloat = row.isMultiple(of: 2) ? square : 0
                while x < size.width {
                    context.fill(
                        Path(CGRect(x: x, y: y, width: square, height: square)),
                        with: .color(dark)
                    )
                    x += square * 2
                }
                y += square
                row += 1
            }
        }
        .accessibilityHidden(true)
    }
}
