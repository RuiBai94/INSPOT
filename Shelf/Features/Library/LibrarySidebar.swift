import AppKit
import SwiftData
import SwiftUI
import ShelfUI

/// Sidebar: smart views, downloads, trash, nested user collections, and bottom Settings + Appearance footer.
struct LibrarySidebar: View {
    @Environment(AppState.self) private var app
    @Environment(\.modelContext) private var context
    @Environment(\.openSettings) private var openSettings
    @AppStorage(AppAppearance.storageKey) private var appearanceRaw = AppAppearance.system.rawValue

    @Query(sort: \ShelfCategory.createdAt) private var categories: [ShelfCategory]
    @Query(sort: \SmartFolder.createdAt) private var smartFolders: [SmartFolder]
    @Query private var inspirationSites: [InspirationSite]
    @Query private var assets: [Asset]

    private let smartEngine = AssetSearchEngine()

    @State private var headerDropTargeted = false
    @State private var trashDropTargeted = false
    @State private var brandHovering = false

    private var actions: LibraryActions { LibraryActions(context: context, app: app) }

    private var appearance: AppAppearance {
        AppAppearance(rawValue: appearanceRaw) ?? .system
    }

    /// Flattened visible hierarchy respecting expansion state.
    private var visibleCategories: [(category: ShelfCategory, depth: Int)] {
        let sorted = categories.sorted { lhs, rhs in
            if lhs.sortIndex != rhs.sortIndex { return lhs.sortIndex < rhs.sortIndex }
            return lhs.createdAt < rhs.createdAt
        }
        let byParent = Dictionary(grouping: sorted, by: { $0.parent?.id })
        var result: [(ShelfCategory, Int)] = []
        var visited = Set<UUID>()

        func walk(parentID: UUID?, depth: Int) {
            for cat in byParent[parentID] ?? [] {
                guard visited.insert(cat.id).inserted else { continue }
                result.append((cat, depth))
                if app.expandedCategoryIDs.contains(cat.id) {
                    walk(parentID: cat.id, depth: depth + 1)
                }
            }
        }
        walk(parentID: nil, depth: 0)
        return result
    }

    private var destinations: [LibrarySelection] {
        [.inspirationSites, .allItems, .organize, .recent, .trash]
            + smartFolders.map { .smartFolder($0.id) }
            + visibleCategories.map { .category($0.category.id) }
    }

    private struct SidebarMetrics {
        let visibleAssets: [Asset]
        let activeSitesCount: Int
        let trashedCount: Int
        let uncategorizedCount: Int
        let folderCounts: [UUID: Int]
    }

    /// Computes all sidebar counts in a single O(assets + folders) pass instead of
    /// re-filtering every asset once per row and once per smart folder.
    private func computeMetrics() -> SidebarMetrics {
        var visible: [Asset] = []
        visible.reserveCapacity(assets.count)
        var trashedAssetCount = 0
        var uncategorized = 0

        // Precompute self + ancestor chain for each category (cycle-safe, O(folders * depth)).
        var ancestorChain: [UUID: [UUID]] = [:]
        ancestorChain.reserveCapacity(categories.count)
        for cat in categories {
            var chain: [UUID] = []
            var seen = Set<UUID>()
            var cur: ShelfCategory? = cat
            while let node = cur, seen.insert(node.id).inserted {
                chain.append(node.id)
                cur = node.parent
            }
            ancestorChain[cat.id] = chain
        }

        var folderCounts: [UUID: Int] = [:]
        folderCounts.reserveCapacity(categories.count)

        for asset in assets {
            if asset.isTrashed {
                trashedAssetCount += 1
                continue
            }
            if asset.kind == .project || asset.kind == .note || asset.kind == .palette {
                continue
            }
            visible.append(asset)
            if asset.isUncategorized {
                uncategorized += 1
            } else {
                var counted = Set<UUID>()
                for catID in asset.allCategoryIDs {
                    for ancID in ancestorChain[catID] ?? [catID] where counted.insert(ancID).inserted {
                        folderCounts[ancID, default: 0] += 1
                    }
                }
            }
        }

        var activeSites = 0
        var trashedSites = 0
        for site in inspirationSites {
            if site.isTrashed { trashedSites += 1 } else { activeSites += 1 }
        }

        return SidebarMetrics(
            visibleAssets: visible,
            activeSitesCount: activeSites,
            trashedCount: trashedAssetCount + trashedSites,
            uncategorizedCount: uncategorized,
            folderCounts: folderCounts
        )
    }

    var body: some View {
        let metrics = computeMetrics()

        List {
            // App Brand Header (Icon + INSPOT) — click to jump straight to Settings
            Section {
                Button {
                    openSettings()
                } label: {
                    HStack(spacing: Spacing.s) {
                        Image(nsImage: NSApp.applicationIconImage)
                            .resizable()
                            .interpolation(.high)
                            .frame(width: 26, height: 26)

                        Text("INSPOT")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.primary)

                        Spacer(minLength: 4)

                        if brandHovering {
                            Image(systemName: "gearshape")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.secondary)
                                .transition(.opacity)
                        }
                    }
                    .padding(.horizontal, Spacing.s)
                    .padding(.vertical, 5)
                    .background(
                        brandHovering ? Color.primary.opacity(0.06) : Color.clear,
                        in: RoundedRectangle.shelf(Radius.small)
                    )
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help("Open Settings (⌘,)")
                .onHover { brandHovering = $0 }
                .shelfAnimation(Motion.snappy, value: brandHovering)
                .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 6, trailing: 0))
                .listRowSeparator(.hidden)

                SidebarRow(
                    title: "Inspiration Sites",
                    symbol: "globe",
                    count: metrics.activeSitesCount == 0 ? nil : metrics.activeSitesCount,
                    isSelected: app.selection == .inspirationSites
                ) { app.selection = .inspirationSites }

                SidebarRow(
                    title: "All Items",
                    symbol: "square.grid.2x2",
                    count: metrics.visibleAssets.count,
                    isSelected: app.selection == .allItems
                ) { app.selection = .allItems }

                SidebarRow(
                    title: "Organize",
                    symbol: "tray.full",
                    count: metrics.uncategorizedCount > 0 ? metrics.uncategorizedCount : nil,
                    isSelected: app.selection == .organize
                ) { app.selection = .organize }

                SidebarRow(
                    title: "Recent",
                    symbol: "clock",
                    count: nil,
                    isSelected: app.selection == .recent
                ) { app.selection = .recent }


                WebDropContainer(
                    targetCategoryID: nil,
                    acceptsExternalDrops: false,
                    onTargeted: { trashDropTargeted = $0 },
                    onAssetIDsDropped: { ids in
                        actions.moveToTrash(ids: ids)
                        return true
                    }
                ) {
                    SidebarRow(
                        title: "Trash",
                        symbol: "trash",
                        count: metrics.trashedCount > 0 ? metrics.trashedCount : nil,
                        isSelected: app.selection == .trash,
                        isTargeted: trashDropTargeted
                    ) { app.selection = .trash }
                }
                .frame(height: 34)
                .listRowInsets(EdgeInsets(top: 1, leading: 0, bottom: 1, trailing: 0))
                .listRowSeparator(.hidden)
                .contextMenu {
                    if metrics.trashedCount > 0 {
                        Button("Empty Trash", role: .destructive) {
                            app.isConfirmingEmptyTrash = true
                        }
                    }
                }
            }

            // Smart Folders Section (Eagle-style dynamic collections)
            Section {
                if smartFolders.isEmpty {
                    Button {
                        app.editingSmartFolderID = nil
                        app.isPresentingSmartFolderEditor = true
                    } label: {
                        HStack(spacing: Spacing.s) {
                            Image(systemName: "sparkles.rectangle.stack")
                                .font(.system(size: 14))
                                .foregroundStyle(.secondary)
                            Text("Create Smart Folder...")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, Spacing.s)
                        .frame(height: 30, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                    .listRowSeparator(.hidden)
                } else {
                    ForEach(smartFolders) { folder in
                        let isSelected = app.selection == .smartFolder(folder.id)
                        let matchCount = metrics.visibleAssets.filter { folder.matches($0, engine: smartEngine) }.count
                        let iconColor = (!folder.colorHex.isEmpty ? Color(hex: folder.colorHex) : nil)
                            ?? (isSelected ? Color.shelfSidebarActive : .primary)

                        Button {
                            app.selection = .smartFolder(folder.id)
                        } label: {
                            HStack(spacing: Spacing.m) {
                                Image(systemName: folder.symbolName)
                                    .font(.system(size: 16, weight: .regular))
                                    .foregroundStyle(iconColor)
                                    .frame(width: 22, alignment: .center)

                                Text(folder.name)
                                    .foregroundStyle(isSelected ? Color.shelfSidebarActive : .primary)
                                    .lineLimit(1)
                                    .truncationMode(.tail)

                                Spacer(minLength: Spacing.s)

                                CountPill(count: matchCount)
                            }
                            .padding(.horizontal, Spacing.s)
                            .frame(height: 34)
                            .background(SidebarRowBackground(isSelected: isSelected))
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .listRowInsets(EdgeInsets(top: 1, leading: 0, bottom: 1, trailing: 0))
                        .listRowSeparator(.hidden)
                        .contextMenu {
                            Button("Edit Smart Folder...") {
                                app.editingSmartFolderID = folder.id
                                app.isPresentingSmartFolderEditor = true
                            }
                            Divider()
                            Button("Delete", role: .destructive) {
                                if app.selection == .smartFolder(folder.id) {
                                    app.selection = .allItems
                                }
                                context.delete(folder)
                                try? context.save()
                            }
                        }
                    }
                }
            } header: {
                HStack {
                    SectionHeader("Smart Folders")
                    Spacer()
                    Button {
                        app.editingSmartFolderID = nil
                        app.isPresentingSmartFolderEditor = true
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("New Smart Folder")
                }
                .padding(.vertical, 2)
                .padding(.horizontal, 4)
            }

            Section {
                if categories.isEmpty {
                    Text("No collections yet")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .listRowSeparator(.hidden)
                } else {
                    ForEach(visibleCategories, id: \.category.id) { entry in
                        CategorySidebarRow(
                            category: entry.category,
                            depth: entry.depth,
                            itemCount: metrics.folderCounts[entry.category.id] ?? 0,
                            allCategories: categories,
                            actions: actions
                        )
                    }
                }
            } header: {
                HStack {
                    SectionHeader("Collections")
                    Spacer()
                    Button {
                        actions.createCategory()
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("New collection")
                }
                .padding(.vertical, 2)
                .padding(.horizontal, 4)
                .background(
                    headerDropTargeted ? Color.shelfAccent.opacity(0.18) : .clear,
                    in: RoundedRectangle.shelf(Radius.small)
                )
                .dropDestination(for: String.self) { items, _ in
                    var moved = false
                    for item in items where item.hasPrefix("category:") {
                        if let uuid = UUID(uuidString: String(item.dropFirst("category:".count))),
                           let cat = categories.first(where: { $0.id == uuid }) {
                            moved = actions.reparent(cat, under: nil) || moved
                        }
                    }
                    return moved
                } isTargeted: { headerDropTargeted = $0 }
            }
        }
        .listStyle(.sidebar)
        .contentMargins(.top, Spacing.m, for: .scrollContent)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            sidebarFooter
        }
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(.upArrow) {
            guard !(NSApp.keyWindow?.firstResponder is NSText) else { return .ignored }
            return moveSelection(by: -1)
        }
        .onKeyPress(.downArrow) {
            guard !(NSApp.keyWindow?.firstResponder is NSText) else { return .ignored }
            return moveSelection(by: 1)
        }
        .onChange(of: app.newCategoryRequested) { _, requested in
            guard requested else { return }
            actions.createCategory()
            app.newCategoryRequested = false
        }
        .navigationTitle("INSPOT")
    }

    private var sidebarFooter: some View {
        VStack(spacing: 0) {
            Divider()
                .opacity(0.5)
            HStack(spacing: Spacing.s) {
                Button {
                    openSettings()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "gearshape")
                            .font(.system(size: 14, weight: .regular))
                        Text("Settings")
                            .font(.callout)
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help("Open Settings (⌘,)")

                Spacer()

                Menu {
                    Picker("Appearance", selection: $appearanceRaw) {
                        ForEach(AppAppearance.allCases) { mode in
                            Label(mode.title, systemImage: mode.symbol).tag(mode.rawValue)
                        }
                    }
                    .pickerStyle(.inline)
                } label: {
                    Image(systemName: appearance.symbol)
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                        .contentShape(.rect)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Appearance")
            }
            .padding(.horizontal, Spacing.m)
            .padding(.vertical, 6)
        }
        .background(.bar)
    }

    private func moveSelection(by offset: Int) -> KeyPress.Result {
        let all = destinations
        guard let current = all.firstIndex(of: app.selection) else {
            app.selection = all.first ?? .allItems
            return .handled
        }

        let next = current + offset
        guard all.indices.contains(next) else { return .handled }

        app.selection = all[next]
        return .handled
    }
}

/// Quiet uppercase section label (localized).
private struct SectionHeader: View {
    private let title: LocalizedStringKey

    init(_ title: LocalizedStringKey) {
        self.title = title
    }

    var body: some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .textCase(.uppercase)
            .tracking(0.6)
            .padding(.top, Spacing.s)
    }
}

/// A count in a soft capsule, trailing the row.
private struct CountPill: View {
    let count: Int

    var body: some View {
        Text("\(count)")
            .font(.shelfNumeric(12))
            .foregroundStyle(.secondary)
            .padding(.horizontal, Spacing.s)
            .padding(.vertical, 2)
            .background(Color.primary.opacity(0.07), in: .capsule)
    }
}

/// One sidebar destination (localized).
struct SidebarRow: View {
    let title: LocalizedStringKey
    let symbol: String
    let count: Int?
    let isSelected: Bool
    var isTargeted: Bool = false
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: Spacing.m) {
                Image(systemName: symbol)
                    .font(.system(size: 17, weight: .regular))
                    .foregroundStyle(isSelected ? Color.shelfSidebarActive : .primary)
                    .frame(width: 24, alignment: .center)

                Text(title)
                    .foregroundStyle(isSelected ? Color.shelfSidebarActive : .primary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: Spacing.s)

                if let count {
                    CountPill(count: count)
                }
            }
            .padding(.horizontal, Spacing.s)
            .frame(height: 34)
            .background(SidebarRowBackground(isSelected: isSelected, isHovering: hovering, isTargeted: isTargeted))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .listRowInsets(EdgeInsets(top: 1, leading: 0, bottom: 1, trailing: 0))
        .listRowSeparator(.hidden)
        .onHover { hovering = $0 }
        .shelfAnimation(Motion.snappy, value: hovering)
    }
}

struct SidebarRowBackground: View {
    let isSelected: Bool
    var isHovering: Bool = false
    var isTargeted: Bool = false

    var body: some View {
        RoundedRectangle.shelf(Radius.small)
            .fill(fill)
    }

    private var fill: Color {
        if isTargeted { return .shelfAccent.opacity(0.18) }
        if isSelected { return .primary.opacity(0.08) }
        if isHovering { return .primary.opacity(0.04) }
        return .clear
    }
}

/// A nested collection row supporting expand/collapse, asset drops, folder nesting drops,
/// and external Chrome/Finder drops.
private struct CategorySidebarRow: View {
    @Bindable var category: ShelfCategory
    let depth: Int
    let itemCount: Int
    let allCategories: [ShelfCategory]
    let actions: LibraryActions

    @Environment(AppState.self) private var app
    @State private var renameDraft: String = ""
    @State private var isTargeted = false
    @State private var hovering = false

    private var isRenaming: Bool { app.renamingCategoryID == category.id }
    private var isSelected: Bool { app.selection == .category(category.id) }
    private var hasChildren: Bool { !category.children.isEmpty }
    private var isExpanded: Bool { app.expandedCategoryIDs.contains(category.id) }

    var body: some View {
        WebDropContainer(
            targetCategoryID: category.id,
            onTargeted: { targeted in isTargeted = targeted },
            onAssetIDsDropped: { ids in
                actions.move(ids: ids, to: category)
                return true
            }
        ) {
            HStack(spacing: Spacing.xs) {
                if depth > 0 {
                    Spacer()
                        .frame(width: CGFloat(min(depth, 5)) * 14)
                }

                if hasChildren {
                    Button {
                        app.toggleExpanded(category.id)
                    } label: {
                        Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 14, height: 20)
                            .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                } else {
                    Spacer().frame(width: 14)
                }

                if isRenaming {
                    HStack(spacing: Spacing.s) {
                        CategoryIconView(
                            category: category,
                            size: 18,
                            tint: folderIconColor
                        )
                        .frame(width: 22, alignment: .center)

                        InlineRenameField(
                            text: $renameDraft,
                            placeholder: String(localized: "Name"),
                            font: .systemFont(ofSize: 13),
                            autoFocus: true,
                            selectAllOnFocus: true,
                            onCommit: { newName in
                                commitRename(with: newName)
                            },
                            onCancel: {
                                cancelRename()
                            }
                        )
                        .frame(height: 22)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 2)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(Color(nsColor: .textBackgroundColor).opacity(0.85))
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .strokeBorder(Color.shelfAccent.opacity(0.85), lineWidth: 1.2)
                        )
                    }
                    .onAppear {
                        renameDraft = category.name
                    }
                } else {
                    Button {
                        app.selection = .category(category.id)
                    } label: {
                        HStack(spacing: Spacing.s) {
                            CategoryIconView(
                                category: category,
                                size: 18,
                                tint: folderIconColor
                            )
                            .frame(width: 22, alignment: .center)

                            Text(category.name)
                                .foregroundStyle(isSelected ? Color.shelfSidebarActive : .primary)
                                .lineLimit(1)
                                .truncationMode(.tail)

                            Spacer(minLength: Spacing.s)

                            CountPill(count: itemCount)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, Spacing.xs)
            .frame(height: 34)
            .background(
                SidebarRowBackground(
                    isSelected: isSelected,
                    isHovering: hovering,
                    isTargeted: isTargeted
                )
            )
        }
        .frame(height: 34)
        .onChange(of: isRenaming) { _, active in
            if active {
                renameDraft = category.name
            }
        }
        .draggable("category:\(category.id.uuidString)")
        .dropDestination(for: String.self) { items, _ in
            var handled = false
            var assetIDs: [UUID] = []
            for item in items {
                if item.hasPrefix("category:") {
                    if let uuid = UUID(uuidString: String(item.dropFirst("category:".count))),
                       let dragged = allCategories.first(where: { $0.id == uuid }) {
                        handled = actions.reparent(dragged, under: category) || handled
                    }
                } else if let uuid = UUID(uuidString: item) {
                    assetIDs.append(uuid)
                }
            }
            if !assetIDs.isEmpty {
                actions.move(ids: assetIDs, to: category)
                handled = true
            }
            return handled
        } isTargeted: { isTargeted = $0 }
        .listRowInsets(EdgeInsets(top: 1, leading: 0, bottom: 1, trailing: 0))
        .listRowSeparator(.hidden)
        .onHover { hovering = $0 }
        .shelfAnimation(Motion.snappy, value: isTargeted)
        .shelfAnimation(Motion.snappy, value: hovering)
        .contextMenu {
            Button("New Subfolder") {
                app.expandedCategoryIDs.insert(category.id)
                actions.createCategory(name: String(localized: "New Subfolder"), parent: category)
            }
            if category.parent != nil {
                Button("Move to Top Level") {
                    _ = actions.reparent(category, under: nil)
                }
            }
            Divider()
            Button("Rename") { app.renamingCategoryID = category.id }
            Button("Change Icon...") { app.iconPickerCategoryID = category.id }
            Menu("Folder Color") {
                Button("Default") { category.colorHex = ""; try? category.modelContext?.save() }
                Divider()
                ForEach(Self.folderColors, id: \.hex) { swatch in
                    Button(swatch.name) {
                        category.colorHex = swatch.hex
                        try? category.modelContext?.save()
                    }
                }
            }
            Button("Export Moodboard...") {
                Task { await MoodboardExporter.export(category) }
            }
            Divider()
            Button("Delete", role: .destructive) { actions.delete(category) }
        }
    }

    private var folderIconColor: Color {
        if !category.colorHex.isEmpty, let custom = Color(hex: category.colorHex) {
            return custom
        }
        return isSelected ? Color.shelfSidebarActive : .primary
    }

    private static let folderColors: [(name: LocalizedStringKey, hex: String)] = [
        ("Red", "#E53935"),
        ("Orange", "#FB8C00"),
        ("Yellow", "#FBC02D"),
        ("Green", "#43A047"),
        ("Blue", "#1E88E5"),
        ("Purple", "#8E24AA"),
        ("Pink", "#D81B60")
    ]

    private func commitRename(with newName: String) {
        guard isRenaming else { return }
        actions.rename(category, to: newName)
        app.renamingCategoryID = nil
    }

    private func cancelRename() {
        guard isRenaming else { return }
        renameDraft = category.name
        app.renamingCategoryID = nil
    }
}
