import AppKit
import QuickLook
import SwiftData
import SwiftUI
import ShelfUI

/// Non-observable reference box holding rendered tile frames for marquee hit-testing.
/// Updating `frames` on preference change NEVER triggers a SwiftUI body re-evaluation.
private final class TileFrameRegistry {
    var frames: [UUID: CGRect] = [:]
}

/// Content column. Routes on the sidebar selection: smart views, smart folders, Trash, or collections.
/// Supports smooth rubber-band marquee box-selection and floating Eagle-style batch actions.
struct LibraryContentView: View {
    @Environment(AppState.self) private var app
    @Environment(\.modelContext) private var context

    @Query(sort: \ShelfCategory.createdAt) private var categories: [ShelfCategory]
    @Query(sort: \SmartFolder.createdAt) private var smartFolders: [SmartFolder]
    @Query(sort: \InspirationSite.addedAt, order: .reverse) private var allSites: [InspirationSite]
    @Query private var allAssets: [Asset]

    // Marquee rubber-band selection state (tileFrames lives outside SwiftUI state to avoid scroll/layout re-renders!)
    @State private var tileFrameRegistry = TileFrameRegistry()
    @State private var marqueeStart: CGPoint?
    @State private var marqueeCurrent: CGPoint?
    @State private var marqueeBaselineSelection: Set<UUID> = []

    private var actions: LibraryActions { LibraryActions(context: context, app: app) }

    /// The category being viewed, when the selection is one.
    private var currentCategory: ShelfCategory? {
        guard case .category(let id) = app.selection else { return nil }
        return categories.first { $0.id == id }
    }

    private var currentSmartFolder: SmartFolder? {
        guard case .smartFolder(let id) = app.selection else { return nil }
        return smartFolders.first { $0.id == id }
    }

    private var activeAssets: [Asset] {
        allAssets.filter { !$0.isTrashed }
    }

    private var trashedAssets: [Asset] {
        allAssets.filter(\.isTrashed)
    }

    private var trashedSites: [InspirationSite] {
        allSites
            .filter(\.isTrashed)
            .sorted { ($0.trashedAt ?? $0.addedAt) > ($1.trashedAt ?? $1.addedAt) }
    }

    private var assets: [Asset] {
        app.visibleAssets(from: allAssets, categories: categories, smartFolders: smartFolders)
    }

    private var isSearching: Bool {
        !app.searchText.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// Only top-level collections with something inside earn a card in All Items.
    private var browseCategories: [ShelfCategory] {
        categories.filter { $0.parent == nil && $0.recursiveItemCount > 0 }
    }

    private var showsCategoryGrid: Bool {
        guard !isSearching else { return false }
        if case .allItems = app.selection { return !browseCategories.isEmpty }
        return false
    }

    private var marqueeRect: CGRect? {
        guard let start = marqueeStart, let end = marqueeCurrent else { return nil }
        return CGRect(
            x: min(start.x, end.x),
            y: min(start.y, end.y),
            width: abs(end.x - start.x),
            height: abs(end.y - start.y)
        )
    }

    var body: some View {
        switch app.selection {
        case .inspirationSites:
            InspirationSitesView()
        case .organize:
            VStack(spacing: 0) {
                organizeSubTabBar
                if app.organizeTab == .tags {
                    TagsBrowserView()
                } else {
                    if app.isFilterBarPresented || app.hasActiveFilters {
                        FilterBarView(allAssets: activeAssets)
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }
                    libraryBody
                }
            }
            .shelfAnimation(Motion.snappy, value: app.organizeTab)
            .shelfAnimation(Motion.snappy, value: app.isFilterBarPresented)
            .navigationTitle(app.title(for: nil))
        default:
            VStack(spacing: 0) {
                if app.selection == .trash && (!trashedAssets.isEmpty || !trashedSites.isEmpty) {
                    trashBanner
                } else if let smartFolder = currentSmartFolder {
                    smartFolderBanner(smartFolder)
                }
                if app.isFilterBarPresented || app.hasActiveFilters {
                    FilterBarView(allAssets: activeAssets)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
                libraryBody
            }
            .shelfAnimation(Motion.snappy, value: app.isFilterBarPresented)
        }
    }

    private var organizeSubTabBar: some View {
        let uncatCount = activeAssets.filter(\.isUncategorized).count
        let untagCount = activeAssets.filter { $0.tags.isEmpty }.count
        let tagCount = Set(activeAssets.flatMap(\.tags)).count

        return HStack(spacing: Spacing.s) {
            ForEach(OrganizeTab.allCases) { tab in
                let isSelected = app.organizeTab == tab
                let count: Int = {
                    switch tab {
                    case .uncategorized: uncatCount
                    case .untagged: untagCount
                    case .tags: tagCount
                    }
                }()

                Button {
                    app.organizeTab = tab
                    app.selectedAssetIDs.removeAll()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: tab.symbol)
                            .font(.system(size: 12, weight: .medium))
                        Text(tab.title)
                            .font(.callout.weight(isSelected ? .semibold : .regular))
                        Text("\(count)")
                            .font(.shelfNumeric(11, weight: .medium))
                            .foregroundStyle(isSelected ? Color.shelfAccent : .secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(
                                isSelected ? Color.shelfAccent.opacity(0.16) : Color.primary.opacity(0.07),
                                in: .capsule
                            )
                    }
                    .foregroundStyle(isSelected ? Color.shelfAccent : .secondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(
                        isSelected ? Color.shelfAccent.opacity(0.13) : Color.clear,
                        in: .capsule
                    )
                    .contentShape(.capsule)
                }
                .buttonStyle(.plain)
            }
            Spacer()
        }
        .padding(.horizontal, Spacing.xl)
        .padding(.vertical, Spacing.s)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider().opacity(0.6) }
    }

    private var libraryBody: some View {
        @Bindable var app = app

        let arranged = assets
        let selectedInView = arranged.filter { app.selectedAssetIDs.contains($0.id) }

        return Group {
            if isSearching && arranged.isEmpty && !(app.selection == .trash && !trashedSites.isEmpty) {
                EmptyState(
                    symbol: "magnifyingglass",
                    title: String(localized: "No results"),
                    message: String(localized: "Nothing matches \"\(app.searchText)\". Try a different word."),
                    actionTitle: app.hasActiveFilters
                        ? String(localized: "Clear Search & Filters")
                        : String(localized: "Clear Search"),
                    action: {
                        app.searchText = ""
                        app.clearAllFilters()
                    }
                )
            } else if app.hasActiveFilters && arranged.isEmpty && !(app.selection == .trash && !trashedSites.isEmpty) {
                EmptyState(
                    symbol: "line.3.horizontal.decrease.circle",
                    title: String(localized: "No Matching Items"),
                    message: String(localized: "No items in this view match your active filters."),
                    actionTitle: String(localized: "Clear Filters"),
                    action: { app.clearAllFilters() }
                )
            } else if arranged.isEmpty && !showsCategoryGrid && !(app.selection == .trash && !trashedSites.isEmpty) {
                emptyState
            } else if app.viewMode == .canvas {
                AssetCanvasView(assets: arranged, actions: actions)
            } else if app.viewMode == .list {
                AssetListView(
                    assets: arranged,
                    actions: actions,
                    categories: showsCategoryGrid ? browseCategories : []
                )
            } else {
                GeometryReader { viewportGeo in
                    ScrollView {
                        ZStack(alignment: .topLeading) {
                            // Full-area background tap target to deselect & resign search focus
                            Color.clear
                                .contentShape(.rect)
                                .onTapGesture {
                                    if let window = NSApp.keyWindow, window.firstResponder is NSText {
                                        window.makeFirstResponder(nil)
                                    }
                                    app.selectedAssetIDs.removeAll()
                                }

                            LazyVStack(alignment: .leading, spacing: Spacing.xl) {
                                if app.selection == .allItems && !isSearching {
                                    SetupChecklistCard(assetCount: activeAssets.count)
                                }

                                if showsCategoryGrid {
                                    CategoryFolderGrid(categories: browseCategories, actions: actions)
                                }

                                if let category = currentCategory {
                                    CollectionPalette(category: category)
                                }

                                if app.selection == .trash && !trashedSites.isEmpty {
                                    VStack(alignment: .leading, spacing: Spacing.m) {
                                        sectionHeader("Inspiration Sites")
                                        trashedSitesGrid
                                    }
                                }

                                if !arranged.isEmpty {
                                    VStack(alignment: .leading, spacing: Spacing.m) {
                                        if showsCategoryGrid || (app.selection == .trash && !trashedSites.isEmpty) {
                                            sectionHeader("Files")
                                        }
                                        AssetGridView(assets: arranged, actions: actions)
                                    }
                                }
                            }
                            .padding(Spacing.xl)

                            // Translucent Apple-native marquee selection rectangle
                            if let rect = marqueeRect, rect.width > 3 || rect.height > 3 {
                                Rectangle()
                                    .fill(Color.shelfAccent.opacity(0.14))
                                    .overlay(
                                        Rectangle()
                                            .strokeBorder(Color.shelfAccent.opacity(0.85), lineWidth: 1.2)
                                    )
                                    .frame(width: rect.width, height: rect.height)
                                    .position(x: rect.midX, y: rect.midY)
                                    .allowsHitTesting(false)
                            }
                        }
                        .frame(
                            minWidth: viewportGeo.size.width,
                            minHeight: viewportGeo.size.height,
                            alignment: .topLeading
                        )
                        .coordinateSpace(name: "assetGridSpace")
                        .onPreferenceChange(AssetTileFramesPreferenceKey.self) { frames in
                            tileFrameRegistry.frames = frames
                        }
                        .gesture(marqueeDragGesture(visibleIDs: Set(arranged.map(\.id))))
                    }
                }
            }
        }
        .background(Color.shelfContent)
        .shelfAnimation(Motion.snappy, value: app.viewMode)
        .shelfAnimation(Motion.snappy, value: app.selection)
        .scrollEdgeEffectStyle(.soft, for: .bottom)
        .safeAreaBar(edge: .bottom) {
            if selectedInView.count >= 2 {
                MultiSelectActionBar(
                    selectedAssets: selectedInView,
                    allAssets: activeAssets,
                    categories: categories,
                    actions: actions
                )
                .padding(.vertical, Spacing.s)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            } else {
                GlassSegmentedControl(
                    selection: $app.viewMode,
                    options: ViewMode.selectable.map {
                        .init(value: $0, symbol: $0.symbol, title: $0.title)
                    }
                )
                .padding(.vertical, Spacing.s)
            }
        }
        .shelfAnimation(Motion.snappy, value: selectedInView.count >= 2)
        .navigationTitle(app.title(for: currentCategory, smartFolder: currentSmartFolder))
        .quickLookPreview($app.quickLookURL)
    }

    // MARK: - Marquee Box Selection

    private func marqueeDragGesture(visibleIDs: Set<UUID>) -> some Gesture {
        DragGesture(minimumDistance: 5, coordinateSpace: .named("assetGridSpace"))
            .onChanged { value in
                if marqueeStart == nil {
                    if let window = NSApp.keyWindow, window.firstResponder is NSText {
                        window.makeFirstResponder(nil)
                    }
                    marqueeStart = value.startLocation
                    let additive = NSEvent.modifierFlags.contains(.command) || NSEvent.modifierFlags.contains(.shift)
                    marqueeBaselineSelection = additive ? app.selectedAssetIDs : []
                }
                marqueeCurrent = value.location

                guard let rect = marqueeRect else { return }
                var next = marqueeBaselineSelection
                for (id, frame) in tileFrameRegistry.frames where visibleIDs.contains(id) {
                    if frame.intersects(rect) {
                        next.insert(id)
                    }
                }
                if app.selectedAssetIDs != next {
                    app.selectedAssetIDs = next
                }
            }
            .onEnded { _ in
                marqueeStart = nil
                marqueeCurrent = nil
                marqueeBaselineSelection = []
            }
    }

    // MARK: - Banners

    private func smartFolderBanner(_ folder: SmartFolder) -> some View {
        HStack(spacing: Spacing.m) {
            Image(systemName: folder.symbolName)
                .foregroundStyle(Color(hex: folder.colorHex) ?? Color.shelfAccent)
            Text("Smart Folder updates automatically based on your rules.")
                .font(.callout)
                .foregroundStyle(.secondary)
            Spacer()
            Button("Edit Rules...") {
                app.editingSmartFolderID = folder.id
                app.isPresentingSmartFolderEditor = true
            }
            .buttonStyle(.shelfSecondary)
            .controlSize(.small)
        }
        .padding(.horizontal, Spacing.xl)
        .padding(.vertical, Spacing.s)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider().opacity(0.6) }
    }

    private var trashBanner: some View {
        let selectedTrashed = trashedAssets.filter { app.selectedAssetIDs.contains($0.id) }
        return HStack(spacing: Spacing.m) {
            Image(systemName: "trash")
                .foregroundStyle(.secondary)
            Text("Items in Trash can be restored anytime.")
                .font(.callout)
                .foregroundStyle(.secondary)
            Spacer()
            if !selectedTrashed.isEmpty {
                Button("Restore Selected") {
                    actions.restoreFromTrash(selectedTrashed)
                }
                .buttonStyle(.shelfSecondary)
                .controlSize(.small)
            } else {
                Button("Restore All") {
                    actions.restoreFromTrash(trashedAssets)
                    for site in trashedSites {
                        site.trashedAt = nil
                    }
                    try? context.save()
                    if trashedAssets.isEmpty && !trashedSites.isEmpty {
                        app.showToast(String(localized: "Restored \(trashedSites.count) items"))
                    }
                }
                .buttonStyle(.shelfSecondary)
                .controlSize(.small)
            }
            Button("Empty Trash", role: .destructive) {
                app.isConfirmingEmptyTrash = true
            }
            .buttonStyle(.shelfSecondary)
            .controlSize(.small)
        }
        .padding(.horizontal, Spacing.xl)
        .padding(.vertical, Spacing.s)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider().opacity(0.6) }
    }

    private var trashedSitesGrid: some View {
        let minW = max(170, min(320, app.gridSize * 1.6))
        let cols = [GridItem(.adaptive(minimum: minW), spacing: Spacing.l)]
        return LazyVGrid(columns: cols, alignment: .leading, spacing: Spacing.l) {
            ForEach(trashedSites) { site in
                TrashedSiteCard(
                    site: site,
                    onRestore: {
                        site.trashedAt = nil
                        try? context.save()
                        app.showToast(String(localized: "Restored item"))
                    },
                    onDeletePermanently: {
                        SiteSnapshotService.shared.removeSnapshot(for: site.id)
                        context.delete(site)
                        try? context.save()
                    }
                )
            }
        }
    }

    private func sectionHeader(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(.headline)
            .foregroundStyle(.primary)
    }

    @ViewBuilder
    private var emptyState: some View {
        switch app.selection {
        case .allItems:
            if categories.isEmpty {
                EmptyState(
                    symbol: "tray.and.arrow.down",
                    title: String(localized: "Welcome to INSPOT"),
                    message: String(localized: "Keep images, videos, fonts, and links in one organized library."),
                    actionTitle: String(localized: "Add Files"),
                    secondaryActionTitle: String(localized: "Add Link"),
                    hint: String(localized: "You can also drag files straight in."),
                    action: { app.requestImport() },
                    secondaryAction: { app.isPresentingAddLink = true }
                )
            } else {
                EmptyState(
                    symbol: "square.dashed",
                    title: String(localized: "Nothing here yet"),
                    message: String(localized: "Add your first items to this library."),
                    actionTitle: String(localized: "Add Files"),
                    secondaryActionTitle: String(localized: "Add Link"),
                    hint: String(localized: "You can also drag files straight in."),
                    action: { app.requestImport() },
                    secondaryAction: { app.isPresentingAddLink = true }
                )
            }
        case .organize:
            switch app.organizeTab {
            case .uncategorized:
                EmptyState(
                    symbol: "tray",
                    title: String(localized: "All Organized"),
                    message: String(localized: "Every item in your library has been filed into a folder.")
                )
            case .untagged:
                EmptyState(
                    symbol: "tag.slash",
                    title: String(localized: "No Untagged Items"),
                    message: String(localized: "Every item in your library already has tags.")
                )
            case .tags:
                EmptyState(
                    symbol: "tag",
                    title: String(localized: "No Tags Yet"),
                    message: String(localized: "Add tags in the inspector to organize your inspiration across folders.")
                )
            }
        case .trash:
            EmptyState(
                symbol: "trash",
                title: String(localized: "Trash is Empty"),
                message: String(localized: "Deleted items will appear here so you can restore them or empty Trash.")
            )
        case .smartFolder(let id):
            EmptyState(
                symbol: "sparkles.rectangle.stack",
                title: String(localized: "No Matching Items"),
                message: String(localized: "No items match this Smart Folder's rules yet."),
                actionTitle: String(localized: "Edit Rules..."),
                action: {
                    app.editingSmartFolderID = id
                    app.isPresentingSmartFolderEditor = true
                }
            )
        case .recent, .inspirationSites:
            EmptyState(
                symbol: "clock",
                title: String(localized: "Nothing recent"),
                message: String(localized: "Items you add will show up here, newest first.")
            )
        case .category:
            EmptyState(
                symbol: "square.stack",
                title: String(localized: "Nothing here yet"),
                message: String(localized: "Add files from your Mac, or save a link."),
                actionTitle: String(localized: "Add Files"),
                secondaryActionTitle: String(localized: "Add Link"),
                hint: String(localized: "You can also drag files straight in."),
                action: { app.requestImport() },
                secondaryAction: { app.isPresentingAddLink = true }
            )
        }
    }
}

/// The coded folders at the top of a browse view.
struct CategoryFolderGrid: View {
    let categories: [ShelfCategory]
    let actions: LibraryActions
    var showsHeader: Bool = true

    @Environment(AppState.self) private var app
    @State private var dropTargetID: UUID?

    private let columns = [GridItem(.adaptive(minimum: 150, maximum: 190), spacing: Spacing.xxl)]

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            if showsHeader {
                Text("Collections")
                    .font(.headline)
            }

            LazyVGrid(columns: columns, alignment: .leading, spacing: Spacing.xxl) {
                ForEach(categories) { category in
                    WebDropContainer(
                        targetCategoryID: category.id,
                        onTargeted: { targeted in
                            dropTargetID = targeted ? category.id : nil
                        },
                        onAssetIDsDropped: { ids in
                            actions.move(ids: ids, to: category)
                            return true
                        }
                    ) {
                        CategoryStackTile(
                            category: category,
                            isSelected: app.selection == .category(category.id),
                            isDropTarget: dropTargetID == category.id
                        )
                        .contentShape(.rect)
                        .onTapGesture {
                            app.selection = .category(category.id)
                        }
                    }
                    .contextMenu {
                        Button("Open") { app.selection = .category(category.id) }
                        Button("Rename") { app.renamingCategoryID = category.id }
                        Button("Change Icon...") { app.iconPickerCategoryID = category.id }
                        Button("Export Moodboard...") {
                            Task { await MoodboardExporter.export(category) }
                        }
                        Divider()
                        Button("Delete", role: .destructive) { actions.delete(category) }
                    }
                }
            }
        }
    }
}

/// Compact card for soft-deleted Inspiration Sites inside the unified Trash view.
private struct TrashedSiteCard: View {
    let site: InspirationSite
    let onRestore: () -> Void
    let onDeletePermanently: () -> Void

    @State private var snapshot: NSImage?
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xs + 2) {
            Color.clear
                .aspectRatio(16 / 10, contentMode: .fit)
                .overlay {
                    if let snapshot {
                        Image(nsImage: snapshot)
                            .resizable()
                            .interpolation(.high)
                            .scaledToFill()
                    } else {
                        RoundedRectangle.shelf(Radius.medium)
                            .fill(Color.shelfWell)
                            .overlay {
                                Image(systemName: "globe")
                                    .font(.system(size: 22, weight: .light))
                                    .foregroundStyle(.secondary)
                            }
                    }
                }
                .clipped()
                .clipShape(RoundedRectangle.shelf(Radius.medium))
                .overlay(
                    RoundedRectangle.shelf(Radius.medium)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 1)
                )
                .overlay(alignment: .topTrailing) {
                    if hovering {
                        HStack(spacing: 4) {
                            Button(action: onRestore) {
                                Image(systemName: "arrow.uturn.backward")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(.primary)
                                    .frame(width: 24, height: 24)
                                    .background(.regularMaterial, in: .circle)
                            }
                            .buttonStyle(.plain)
                            .help("Restore")

                            Button(action: onDeletePermanently) {
                                Image(systemName: "trash")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(.red)
                                    .frame(width: 24, height: 24)
                                    .background(.regularMaterial, in: .circle)
                            }
                            .buttonStyle(.plain)
                            .help("Delete Permanently")
                        }
                        .padding(Spacing.s)
                    }
                }

            VStack(alignment: .leading, spacing: 1) {
                Text(site.title.isEmpty ? site.host : site.title)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                Text(site.host)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            .padding(.horizontal, 2)
        }
        .onHover { hovering = $0 }
        .contextMenu {
            Button("Restore", action: onRestore)
            Divider()
            Button("Delete Permanently", role: .destructive, action: onDeletePermanently)
        }
        .task(id: "\(site.id)-\(site.snapshotRevision)") {
            snapshot = await SiteSnapshotService.shared.loadCachedImage(for: site.id, revision: site.snapshotRevision)
        }
    }
}
