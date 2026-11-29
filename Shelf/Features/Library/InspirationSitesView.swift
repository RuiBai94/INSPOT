import AppKit
import ShelfUI
import SwiftData
import SwiftUI
import UniformTypeIdentifiers
import WebKit

/// 「灵感站」(Inspiration Sites): visual website gallery fully unified with the main Asset Library:
/// - Shares the window toolbar (Filter, Sort, Size Slider, Add +, Search, Inspector)
/// - Shares the bottom Liquid Glass Grid / List switcher (`app.viewMode`)
/// - Strictly bounded 16:10 cover cards (zero horizontal overflow or overlap)
/// - Single-click selects & displays full Inspector properties; double-click or title-click opens directly in default browser
struct InspirationSitesView: View {
    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var app
    @Query(sort: \InspirationSite.addedAt, order: .reverse) private var allSites: [InspirationSite]

    private var sites: [InspirationSite] {
        allSites.filter { !$0.isTrashed }
    }

    @State private var selectedCategory: String = ""
    @State private var favoritesOnly = false
    @State private var previewingSite: InspirationSite?
    @State private var editingSite: InspirationSite?
    @FocusState private var sitesFocused: Bool

    private static let seedKey = "didSeedInspirationSitesV1"

    /// Curated design & art reference categories shown as quick-filter pills right under the header.
    static let curatedCategories: [String] = [
        "交互设计", "品牌设计", "网页灵感", "海报视觉", "艺术装置", "字体排版", "审美积累"
    ]

    /// Displays curated categories first, followed by any custom category tags the user has added.
    private var orderedCategories: [String] {
        var result = Self.curatedCategories
        var seen = Set(result)
        for site in sites {
            let cat = site.categoryTag.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cat.isEmpty, seen.insert(cat).inserted {
                result.append(cat)
            }
        }
        return result
    }

    private var allSiteTags: [(tag: String, count: Int)] {
        var counts: [String: Int] = [:]
        for site in sites {
            for tag in site.tags {
                counts[tag, default: 0] += 1
            }
        }
        return counts
            .map { ($0.key, $0.value) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.tag < $1.tag }
    }

    private var filteredSites: [InspirationSite] {
        let q = app.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let matched = sites.filter { site in
            if favoritesOnly && !site.isFavorite { return false }
            if !selectedCategory.isEmpty && !matchesCategory(site, category: selectedCategory) {
                return false
            }
            if app.siteMinRatingFilter > 0 && site.rating < app.siteMinRatingFilter { return false }
            if let tag = app.siteTagFilter,
               !site.tags.contains(where: { $0.caseInsensitiveCompare(tag) == .orderedSame }) {
                return false
            }
            if !q.isEmpty {
                let hit = site.title.localizedCaseInsensitiveContains(q)
                    || site.subtitle.localizedCaseInsensitiveContains(q)
                    || site.categoryTag.localizedCaseInsensitiveContains(q)
                    || site.urlString.localizedCaseInsensitiveContains(q)
                    || site.note.localizedCaseInsensitiveContains(q)
                    || site.tags.contains { $0.localizedCaseInsensitiveContains(q) }
                if !hit { return false }
            }
            return true
        }

        let sorted = matched.sorted { lhs, rhs in
            switch app.siteSortField {
            case .dateAdded, .size:
                if lhs.addedAt != rhs.addedAt { return lhs.addedAt < rhs.addedAt }
                return lhs.id.uuidString < rhs.id.uuidString
            case .name:
                let cmp = lhs.title.localizedStandardCompare(rhs.title)
                if cmp != .orderedSame { return cmp == .orderedAscending }
                return lhs.addedAt < rhs.addedAt
            case .rating:
                if lhs.rating != rhs.rating { return lhs.rating < rhs.rating }
                return lhs.addedAt < rhs.addedAt
            }
        }
        return app.siteSortAscending ? sorted : sorted.reversed()
    }

    /// Maps legacy starter tags cleanly onto curated pills so existing libraries filter accurately.
    private func matchesCategory(_ site: InspirationSite, category: String) -> Bool {
        if site.categoryTag == category { return true }
        let aliases: [String: Set<String>] = [
            "交互设计": ["网页交互"],
            "艺术装置": ["艺术官网"],
            "审美积累": ["设计灵感"]
        ]
        return aliases[category]?.contains(site.categoryTag) == true
    }

    private func countForCategory(_ category: String) -> Int {
        sites.filter { matchesCategory($0, category: category) }.count
    }

    /// Dynamically scales card width from the unified toolbar slider (`app.gridSize`: 96...240 -> 170...420pt).
    private var gridColumns: [GridItem] {
        let minCardWidth = max(170, min(420, app.gridSize * 1.75))
        return [GridItem(.adaptive(minimum: minCardWidth), spacing: Spacing.xl)]
    }

    var body: some View {
        @Bindable var app = app
        let arranged = filteredSites

        return VStack(spacing: 0) {
            // Always-visible Apple-native curated category filter bar (unified with Organize sub-tab bar)
            categoryFilterBar

            // Secondary Filter Bar (Rating + Tags), toggled by the toolbar Filter button
            if app.isFilterBarPresented || app.hasActiveSiteFilters {
                secondarySiteFilterBar
                    .transition(.move(edge: .top).combined(with: .opacity))
            }

            Group {
                if arranged.isEmpty && (app.hasActiveSiteFilters || !selectedCategory.isEmpty || favoritesOnly || !app.searchText.trimmingCharacters(in: .whitespaces).isEmpty) {
                    EmptyState(
                        symbol: "line.3.horizontal.decrease.circle",
                        title: String(localized: "No Matching Websites"),
                        message: String(localized: "No websites match your current filters or search."),
                        actionTitle: String(localized: "Clear Filters"),
                        action: {
                            app.clearSiteFilters()
                            selectedCategory = ""
                            favoritesOnly = false
                            app.searchText = ""
                        }
                    )
                } else if arranged.isEmpty {
                    EmptyState(
                        symbol: "globe",
                        title: String(localized: "No Websites Here"),
                        message: String(localized: "Collect design studios, artist portfolios, and creative reference websites."),
                        actionTitle: String(localized: "Add Site"),
                        action: { app.isPresentingAddSite = true }
                    )
                } else if app.viewMode == .list {
                    listView(arranged)
                } else {
                    gridView(arranged)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color.shelfContent)
        .shelfAnimation(Motion.snappy, value: app.viewMode)
        .shelfAnimation(Motion.snappy, value: app.isFilterBarPresented)
        .scrollEdgeEffectStyle(.soft, for: .bottom)
        .safeAreaBar(edge: .bottom) {
            GlassSegmentedControl(
                selection: $app.viewMode,
                options: ViewMode.selectable.map {
                    .init(value: $0, symbol: $0.symbol, title: $0.title)
                }
            )
            .padding(.vertical, Spacing.s)
        }
        .navigationTitle(String(localized: "Inspiration Sites"))
        .task {
            seedStarterSitesIfNeeded()
            if app.selectedSiteID == nil, let first = sites.first {
                app.selectedSiteID = first.id
            }
        }
        .onChange(of: sites.count) { _, _ in
            if app.selectedSiteID == nil, let first = sites.first {
                app.selectedSiteID = first.id
            }
        }
        .sheet(isPresented: $app.isPresentingAddSite) {
            InspirationSiteEditorSheet(existing: nil)
        }
        .sheet(item: $editingSite) { site in
            InspirationSiteEditorSheet(existing: site)
        }
        .sheet(item: $previewingSite) { site in
            InspirationSiteLivePreviewSheet(site: site)
        }
    }

    // MARK: - Filter Bars

    private var categoryFilterBar: some View {
        let favCount = sites.filter(\.isFavorite).count
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Spacing.s) {
                categoryPill(
                    title: String(localized: "All"),
                    count: sites.count,
                    active: selectedCategory.isEmpty && !favoritesOnly
                ) {
                    selectedCategory = ""
                    favoritesOnly = false
                }

                categoryPill(
                    title: String(localized: "Favorites"),
                    symbol: "star.fill",
                    count: favCount > 0 ? favCount : nil,
                    active: favoritesOnly
                ) {
                    favoritesOnly.toggle()
                    if favoritesOnly { selectedCategory = "" }
                }

                ForEach(orderedCategories, id: \.self) { cat in
                    let count = countForCategory(cat)
                    categoryPill(
                        title: cat,
                        count: count > 0 ? count : nil,
                        active: selectedCategory == cat && !favoritesOnly
                    ) {
                        favoritesOnly = false
                        selectedCategory = (selectedCategory == cat) ? "" : cat
                    }
                }
            }
            .padding(.horizontal, Spacing.xl)
            .padding(.vertical, Spacing.s)
        }
        .background(.bar)
        .overlay(alignment: .bottom) { Divider().opacity(0.6) }
    }

    private var secondarySiteFilterBar: some View {
        HStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Spacing.m) {
                    Menu {
                        Button("All Ratings") { app.siteMinRatingFilter = 0 }
                        Divider()
                        ForEach(1...5, id: \.self) { stars in
                            Button("\(String(repeating: "★", count: stars))\(stars < 5 ? "+" : "")") {
                                app.siteMinRatingFilter = stars
                            }
                        }
                    } label: {
                        secondaryFilterPill(
                            symbol: "star.fill",
                            title: app.siteMinRatingFilter == 0 ? String(localized: "Rating") : "★\(app.siteMinRatingFilter)+",
                            active: app.siteMinRatingFilter > 0
                        )
                    }
                    .menuStyle(.borderlessButton)

                    Menu {
                        Button("All Tags") { app.siteTagFilter = nil }
                        if !allSiteTags.isEmpty {
                            Divider()
                            ForEach(allSiteTags.prefix(30), id: \.tag) { entry in
                                Button("\(entry.tag) (\(entry.count))") {
                                    app.siteTagFilter = entry.tag
                                }
                            }
                        }
                    } label: {
                        secondaryFilterPill(
                            symbol: "tag",
                            title: app.siteTagFilter ?? String(localized: "Tags"),
                            active: app.siteTagFilter != nil
                        )
                    }
                    .menuStyle(.borderlessButton)
                }
                .padding(.leading, Spacing.xl)
                .padding(.trailing, app.hasActiveSiteFilters ? Spacing.m : Spacing.xl)
                .padding(.vertical, Spacing.s)
            }

            if app.hasActiveSiteFilters {
                HStack(spacing: Spacing.s) {
                    Divider()
                        .frame(height: 18)
                        .padding(.trailing, 2)

                    Button {
                        app.clearSiteFilters()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 12, weight: .semibold))
                            Text(
                                app.activeSiteFilterCount > 1
                                    ? String(localized: "Clear (\(app.activeSiteFilterCount))")
                                    : String(localized: "Clear Filters")
                            )
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                        }
                        .foregroundStyle(Color.red)
                        .padding(.horizontal, Spacing.s + 3)
                        .padding(.vertical, 5)
                        .background(Color.red.opacity(0.12), in: .capsule)
                        .overlay(
                            Capsule()
                                .strokeBorder(Color.red.opacity(0.24), lineWidth: 0.75)
                        )
                    }
                    .buttonStyle(.plain)
                    .fixedSize(horizontal: true, vertical: false)
                    .help("Reset all active filters")
                }
                .padding(.trailing, Spacing.xl)
                .padding(.vertical, Spacing.s)
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .shelfAnimation(Motion.snappy, value: app.hasActiveSiteFilters)
        .background(Color.shelfRaised.opacity(0.7))
        .overlay(alignment: .bottom) { Divider().opacity(0.6) }
    }

    private func secondaryFilterPill(symbol: String, title: String, active: Bool) -> some View {
        HStack(spacing: 4) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .medium))
            Text(title)
                .font(.caption.weight(.medium))
        }
        .foregroundStyle(active ? Color.shelfAccent : .primary)
        .padding(.horizontal, Spacing.m)
        .padding(.vertical, 5)
        .background(
            active ? Color.shelfAccent.opacity(0.14) : Color.primary.opacity(0.05),
            in: .capsule
        )
    }

    // MARK: - Grid Mode

    private func gridView(_ arranged: [InspirationSite]) -> some View {
        ScrollView {
            LazyVGrid(columns: gridColumns, alignment: .leading, spacing: Spacing.xl) {
                ForEach(arranged) { site in
                    InspirationSiteCard(
                        site: site,
                        isSelected: app.selectedSiteID == site.id,
                        onSelect: { select(site) },
                        onOpenBrowser: { openExternally(site) },
                        onLivePreview: { previewingSite = site },
                        onEdit: { editingSite = site },
                        onDelete: { deleteSite(site) }
                    )
                }
            }
            .padding(Spacing.xl)
        }
        .focusable()
        .focusEffectDisabled()
        .focused($sitesFocused)
    }

    // MARK: - List Mode (Matches AssetListView)

    private func listView(_ arranged: [InspirationSite]) -> some View {
        List(selection: Binding(
            get: { app.selectedSiteID },
            set: { app.selectedSiteID = $0 }
        )) {
            ForEach(arranged) { site in
                InspirationSiteListRow(
                    site: site,
                    onOpenBrowser: { openExternally(site) }
                )
                .tag(site.id)
                .contentShape(.rect)
                .onTapGesture(count: 2) {
                    select(site)
                    openExternally(site)
                }
                .onTapGesture(count: 1) {
                    select(site)
                }
                .contextMenu {
                    siteContextMenu(for: site)
                }
            }
        }
        .listStyle(.inset)
    }

    @ViewBuilder
    private func siteContextMenu(for site: InspirationSite) -> some View {
        Button("Open in Browser") { openExternally(site) }
        Button("Live Preview") { previewingSite = site }
        Divider()
        Button("Refresh Cover Snapshot") {
            Task { _ = await SiteSnapshotService.shared.captureIfNeeded(for: site, force: true) }
        }
        Button(site.isFavorite ? "Remove from Favorites" : "Add to Favorites") {
            site.isFavorite.toggle()
            try? context.save()
        }
        Button("Copy URL") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(site.url?.absoluteString ?? site.urlString, forType: .string)
            app.showToast(String(localized: "Copied"))
        }
        Button("Edit Site...") { editingSite = site }
        Divider()
        Button("Move to Trash", role: .destructive) { deleteSite(site) }
    }

    private func select(_ site: InspirationSite) {
        if let window = NSApp.keyWindow, window.firstResponder is NSText {
            window.makeFirstResponder(nil)
        }
        sitesFocused = true
        app.selectedSiteID = site.id
    }

    private func categoryPill(
        title: String,
        symbol: String? = nil,
        count: Int? = nil,
        active: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 11, weight: .medium))
                }
                Text(title)
                    .font(.callout.weight(active ? .semibold : .regular))
                if let count {
                    Text("\(count)")
                        .font(.shelfNumeric(11, weight: .medium))
                        .foregroundStyle(active ? Color.shelfAccent : .secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(
                            active ? Color.shelfAccent.opacity(0.16) : Color.primary.opacity(0.07),
                            in: .capsule
                        )
                }
            }
            .foregroundStyle(active ? Color.shelfAccent : .secondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(
                active ? Color.shelfAccent.opacity(0.13) : Color.clear,
                in: .capsule
            )
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
    }

    private func openExternally(_ site: InspirationSite) {
        guard let url = site.url else { return }
        NSWorkspace.shared.open(url)
    }

    /// Soft-deletes a website into the unified Trash so it appears in Trash and can be restored anytime.
    private func deleteSite(_ site: InspirationSite) {
        if app.selectedSiteID == site.id {
            app.selectedSiteID = nil
        }
        site.trashedAt = Date()
        try? context.save()
        app.showToast(String(localized: "Moved to Trash"))
    }

    private func seedStarterSitesIfNeeded() {
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: Self.seedKey) else { return }
        defaults.set(true, forKey: Self.seedKey)

        guard sites.isEmpty else { return }

        let starters: [(title: String, url: String, subtitle: String, cat: String)] = [
            ("Pentagram", "https://www.pentagram.com/work", "设计工作室 · 品牌视觉", "品牌设计"),
            ("Olafur Eliasson", "https://olafureliasson.net", "艺术家官网 · 光影装置", "艺术装置"),
            ("Awwwards", "https://www.awwwards.com", "网页设计 · 交互大奖", "交互设计"),
            ("Are.na", "https://www.are.na/explore", "创意研究 · 视觉归档", "审美积累"),
            ("Cosmos", "https://www.cosmos.so/discover", "极简策展 · 美学灵感", "审美积累"),
            ("Behance", "https://www.behance.net", "设计社区 · 作品集精选", "网页灵感"),
            ("Fonts In Use", "https://fontsinuse.com", "字体排印 · 版式案例", "字体排版"),
            ("It's Nice That", "https://www.itsnicethat.com", "当代艺术 · 创意资讯", "海报视觉")
        ]

        // Seed timestamps strictly in the past so any newly saved website always pins to the very top!
        let baseDate = Date().addingTimeInterval(-3600)
        for (index, item) in starters.enumerated() {
            let site = InspirationSite(
                title: item.title,
                urlString: item.url,
                subtitle: item.subtitle,
                categoryTag: item.cat
            )
            site.addedAt = baseDate.addingTimeInterval(-Double(index * 10))
            context.insert(site)
        }
        try? context.save()
    }
}

// MARK: - Strictly Bounded 16:10 Website Card (Zero Overflow / Overlap)

private struct InspirationSiteCard: View {
    @Bindable var site: InspirationSite
    let isSelected: Bool
    let onSelect: () -> Void
    let onOpenBrowser: () -> Void
    let onLivePreview: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void

    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var app

    @State private var snapshot: NSImage?
    @State private var favicon: NSImage?
    @State private var isLoadingSnapshot = false
    @State private var hovering = false

    private var accentGradient: LinearGradient {
        var hash: UInt64 = 5381
        for byte in site.host.utf8 { hash = ((hash << 5) &+ hash) &+ UInt64(byte) }
        let palettes: [(Color, Color)] = [
            (Color(red: 0.16, green: 0.22, blue: 0.34), Color(red: 0.28, green: 0.20, blue: 0.38)),
            (Color(red: 0.14, green: 0.26, blue: 0.26), Color(red: 0.20, green: 0.34, blue: 0.42)),
            (Color(red: 0.26, green: 0.18, blue: 0.24), Color(red: 0.38, green: 0.24, blue: 0.22)),
            (Color(red: 0.18, green: 0.20, blue: 0.24), Color(red: 0.28, green: 0.30, blue: 0.36))
        ]
        let pair = palettes[Int(hash % UInt64(palettes.count))]
        return LinearGradient(colors: [pair.0, pair.1], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.xs + 3) {
            // Color.clear sets the exact 16:10 layout bounds; image sits in .overlay + .clipped()
            // so wide/tall screenshots can NEVER expand past the grid column or overlap neighbors!
            Color.clear
                .aspectRatio(16 / 10, contentMode: .fit)
                .overlay {
                    if let snapshot {
                        Image(nsImage: snapshot)
                            .resizable()
                            .interpolation(.high)
                            .scaledToFill()
                    } else {
                        accentGradient
                            .overlay {
                                VStack(spacing: 6) {
                                    if isLoadingSnapshot {
                                        ProgressView()
                                            .controlSize(.small)
                                            .tint(.white.opacity(0.8))
                                    } else {
                                        Image(systemName: "globe")
                                            .font(.system(size: 24, weight: .light))
                                            .foregroundStyle(.white.opacity(0.6))
                                    }
                                    Text(site.host)
                                        .font(.caption.weight(.medium))
                                        .foregroundStyle(.white.opacity(0.75))
                                }
                            }
                    }
                }
                .clipped()
                .clipShape(RoundedRectangle.shelf(Radius.medium))
                .overlay(
                    RoundedRectangle.shelf(Radius.medium)
                        .strokeBorder(
                            isSelected ? Color.shelfAccent : Color.primary.opacity(hovering ? 0.18 : 0.08),
                            lineWidth: isSelected ? 2.5 : 1
                        )
                )
                .overlay(alignment: .topTrailing) {
                    if hovering || site.isFavorite {
                        HStack(spacing: 5) {
                            Button {
                                site.isFavorite.toggle()
                                try? context.save()
                            } label: {
                                Image(systemName: site.isFavorite ? "star.fill" : "star")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(site.isFavorite ? Color.orange : .primary)
                                    .frame(width: 24, height: 24)
                                    .background(.regularMaterial, in: .circle)
                            }
                            .buttonStyle(.plain)
                            .help(site.isFavorite ? "Unfavorite" : "Favorite")

                            if hovering {
                                Button(action: onOpenBrowser) {
                                    Image(systemName: "arrow.up.right")
                                        .font(.system(size: 10.5, weight: .semibold))
                                        .foregroundStyle(.primary)
                                        .frame(width: 24, height: 24)
                                        .background(.regularMaterial, in: .circle)
                                }
                                .buttonStyle(.plain)
                                .help("Open in Browser")
                            }
                        }
                        .padding(Spacing.s)
                        .transition(.opacity)
                    }
                }
                .overlay(alignment: .bottomTrailing) {
                    if site.rating > 0 {
                        Text("★\(site.rating)")
                            .font(.shelfNumeric(10, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.black.opacity(0.68), in: .capsule)
                            .padding(Spacing.s)
                    }
                }
                .scaleEffect(hovering ? 1.012 : 1.0)
                .shelfShadow(lifted: hovering)

            // Clean Caption (Unified with MasonryTile typography; clicking title opens browser directly)
            VStack(alignment: .leading, spacing: 2) {
                Button {
                    onSelect()
                    onOpenBrowser()
                } label: {
                    HStack(spacing: 6) {
                        if let favicon {
                            Image(nsImage: favicon)
                                .resizable()
                                .aspectRatio(contentMode: .fit)
                                .frame(width: 14, height: 14)
                                .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                        } else {
                            Image(systemName: "globe")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(.secondary)
                        }

                        Text(site.title.isEmpty ? site.host : site.title)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.tail)

                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .opacity(hovering ? 1 : 0)

                        Spacer(minLength: 0)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help(site.url?.absoluteString ?? site.urlString)

                let caption = !site.subtitle.isEmpty ? site.subtitle : (!site.categoryTag.isEmpty ? site.categoryTag : site.host)
                Text(caption)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .padding(.horizontal, 2)
        }
        .contentShape(.rect)
        .onHover { hovering = $0 }
        .shelfAnimation(Motion.smooth, value: hovering)
        .onTapGesture(count: 2) {
            onSelect()
            onOpenBrowser()
        }
        .onTapGesture(count: 1) {
            onSelect()
        }
        .contextMenu {
            Button("Open in Browser") { onOpenBrowser() }
            Button("Live Preview") { onLivePreview() }
            Divider()
            Button("Refresh Cover Snapshot") {
                Task {
                    isLoadingSnapshot = true
                    snapshot = await SiteSnapshotService.shared.captureIfNeeded(for: site, force: true)
                    isLoadingSnapshot = false
                }
            }
            Button(site.isFavorite ? "Remove from Favorites" : "Add to Favorites") {
                site.isFavorite.toggle()
                try? context.save()
            }
            Button("Copy URL") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(site.url?.absoluteString ?? site.urlString, forType: .string)
                app.showToast(String(localized: "Copied"))
            }
            Button("Edit Site...") { onEdit() }
            Divider()
            Button("Move to Trash", role: .destructive) { onDelete() }
        }
        .task(id: "\(site.id)-\(site.snapshotRevision)") {
            if let hit = SiteSnapshotService.shared.memoryCachedImage(for: site.id, revision: site.snapshotRevision) {
                snapshot = hit
            } else if let disk = await SiteSnapshotService.shared.loadCachedImage(for: site.id, revision: site.snapshotRevision) {
                snapshot = disk
            } else {
                isLoadingSnapshot = true
                snapshot = await SiteSnapshotService.shared.captureIfNeeded(for: site, force: false)
                isLoadingSnapshot = false
            }
        }
        .task(id: site.host) {
            if let data = await LinkPreviewService.sourceIcon(forHost: site.host),
               let img = NSImage(data: data) {
                favicon = img
            }
        }
    }
}

// MARK: - List Row (Unified with AssetListView)

private struct InspirationSiteListRow: View {
    let site: InspirationSite
    let onOpenBrowser: () -> Void

    @State private var snapshot: NSImage?
    @State private var favicon: NSImage?

    var body: some View {
        HStack(spacing: Spacing.m) {
            Color.clear
                .frame(width: 56, height: 36)
                .overlay {
                    if let snapshot {
                        Image(nsImage: snapshot)
                            .resizable()
                            .interpolation(.high)
                            .scaledToFill()
                    } else {
                        RoundedRectangle.shelf(Radius.small)
                            .fill(Color.shelfWell)
                            .overlay {
                                Image(systemName: "globe")
                                    .font(.system(size: 14))
                                    .foregroundStyle(.secondary)
                            }
                    }
                }
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    if let favicon {
                        Image(nsImage: favicon)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: 13, height: 13)
                            .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                    }
                    Text(site.title.isEmpty ? site.host : site.title)
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                    if site.isFavorite {
                        Image(systemName: "star.fill")
                            .font(.system(size: 10))
                            .foregroundStyle(.orange)
                    }
                }

                let sub = !site.subtitle.isEmpty ? site.subtitle : site.host
                Text(sub)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: Spacing.m)

            if !site.categoryTag.isEmpty {
                Text(site.categoryTag)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Color.primary.opacity(0.06), in: .capsule)
            }

            if site.rating > 0 {
                Text("★\(site.rating)")
                    .font(.shelfNumeric(11, weight: .medium))
                    .foregroundStyle(.orange)
            }

            Text(site.host)
                .font(.caption)
                .foregroundStyle(.tertiary)
                .frame(width: 120, alignment: .trailing)
                .lineLimit(1)

            Button(action: onOpenBrowser) {
                Image(systemName: "arrow.up.right.square")
                    .font(.system(size: 14))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Open in Browser")
        }
        .padding(.vertical, 3)
        .task(id: "\(site.id)-\(site.snapshotRevision)") {
            snapshot = await SiteSnapshotService.shared.loadCachedImage(for: site.id, revision: site.snapshotRevision)
        }
        .task(id: site.host) {
            if let data = await LinkPreviewService.sourceIcon(forHost: site.host),
               let img = NSImage(data: data) {
                favicon = img
            }
        }
    }
}

// MARK: - In-App Live Website Preview Sheet (Available via Right-Click -> Live Preview)

private struct InspirationSiteLivePreviewSheet: View {
    @Bindable var site: InspirationSite

    @Environment(\.dismiss) private var dismiss

    @State private var controller = LiveWebViewController()
    @State private var capturedToast = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: Spacing.s) {
                HStack(spacing: 4) {
                    Button { controller.goBack() } label: {
                        Image(systemName: "chevron.left").frame(width: 26, height: 26)
                    }
                    .buttonStyle(.plain)
                    .disabled(!controller.canGoBack)

                    Button { controller.goForward() } label: {
                        Image(systemName: "chevron.right").frame(width: 26, height: 26)
                    }
                    .buttonStyle(.plain)
                    .disabled(!controller.canGoForward)

                    Button { controller.reload() } label: {
                        Image(systemName: controller.isLoading ? "xmark" : "arrow.clockwise")
                            .frame(width: 26, height: 26)
                    }
                    .buttonStyle(.plain)
                }

                HStack(spacing: 6) {
                    Image(systemName: "lock.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                    Text(controller.currentURLString.isEmpty ? (site.url?.absoluteString ?? site.urlString) : controller.currentURLString)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer()
                    if controller.isLoading {
                        ProgressView().controlSize(.mini)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color.shelfWell, in: .capsule)

                Button {
                    controller.captureSnapshot { img in
                        guard let img else { return }
                        if SiteSnapshotService.shared.saveCustomSnapshot(img, for: site.id) {
                            site.snapshotRevision += 1
                            try? site.modelContext?.save()
                            capturedToast = true
                            Task {
                                try? await Task.sleep(for: .seconds(1.8))
                                capturedToast = false
                            }
                        }
                    }
                } label: {
                    Label(
                        capturedToast ? String(localized: "Cover Updated") : String(localized: "Update Cover"),
                        systemImage: capturedToast ? "checkmark.circle.fill" : "camera"
                    )
                    .font(.caption.weight(.medium))
                }
                .buttonStyle(.shelfSecondary)
                .controlSize(.small)

                Button {
                    if let url = URL(string: controller.currentURLString) ?? site.url {
                        NSWorkspace.shared.open(url)
                    }
                } label: {
                    Label("Open in Browser", systemImage: "safari")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.shelfPrimary)
                .controlSize(.small)

                Button { dismiss() } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 18))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.escape, modifiers: [])
            }
            .padding(.horizontal, Spacing.l)
            .padding(.vertical, 10)
            .background(.bar)

            Divider()

            LiveWebViewRepresentable(url: site.url, controller: controller)
        }
        .frame(minWidth: 1000, idealWidth: 1120, minHeight: 680, idealHeight: 760)
    }
}

@MainActor
@Observable
private final class LiveWebViewController: NSObject, WKNavigationDelegate {
    weak var webView: WKWebView?
    var canGoBack = false
    var canGoForward = false
    var isLoading = false
    var currentURLString = ""

    func goBack() { webView?.goBack() }
    func goForward() { webView?.goForward() }
    func reload() {
        if isLoading { webView?.stopLoading() } else { webView?.reload() }
    }

    func captureSnapshot(completion: @escaping (NSImage?) -> Void) {
        guard let webView else { completion(nil); return }
        let config = WKSnapshotConfiguration()
        config.snapshotWidth = 960
        webView.takeSnapshot(with: config) { image, _ in
            Task { @MainActor in completion(image) }
        }
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        sync(webView)
        isLoading = true
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) { sync(webView) }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { sync(webView); isLoading = false }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { sync(webView); isLoading = false }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { sync(webView); isLoading = false }

    private func sync(_ wv: WKWebView) {
        canGoBack = wv.canGoBack
        canGoForward = wv.canGoForward
        currentURLString = wv.url?.absoluteString ?? ""
    }
}

private struct LiveWebViewRepresentable: NSViewRepresentable {
    let url: URL?
    let controller: LiveWebViewController

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        let wv = WKWebView(frame: .zero, configuration: config)
        wv.navigationDelegate = controller
        wv.allowsBackForwardNavigationGestures = true
        wv.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"
        controller.webView = wv
        if let url { wv.load(URLRequest(url: url)) }
        return wv
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}
}

// MARK: - Clean, Fully Editable Add / Edit Website Sheet (Fixes Figure 2 URL Input Bug)

private struct InspirationSiteEditorSheet: View {
    let existing: InspirationSite?

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var app

    @State private var urlString = ""
    @State private var title = ""
    @State private var subtitle = ""
    @State private var categoryTag = "审美积累"
    @State private var customCover: NSImage?
    @FocusState private var focusedField: Field?

    private enum Field { case url, title, subtitle, category }

    private static let suggestedCategories = InspirationSitesView.curatedCategories

    private var canSave: Bool {
        !urlString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            Text(existing == nil ? "Add Website to Inspiration Sites" : "Edit Website")
                .font(.title3.weight(.semibold))

            VStack(alignment: .leading, spacing: Spacing.m) {
                // 1. Website URL — full-width editable input with clear button
                fieldGroup("Website URL") {
                    editableField(
                        text: $urlString,
                        placeholder: "https://www.pentagram.com",
                        field: .url
                    )
                }

                // 2. Site Title
                fieldGroup("Site Title") {
                    editableField(
                        text: $title,
                        placeholder: String(localized: "e.g. Pentagram"),
                        field: .title
                    )
                }

                // 3. Subtitle / Description
                fieldGroup("Subtitle") {
                    editableField(
                        text: $subtitle,
                        placeholder: String(localized: "e.g. 设计工作室 · 品牌视觉"),
                        field: .subtitle
                    )
                }

                // 4. Category Tag + wrapping chips
                fieldGroup("Category Tag") {
                    VStack(alignment: .leading, spacing: 8) {
                        editableField(
                            text: $categoryTag,
                            placeholder: String(localized: "Type or pick a category"),
                            field: .category
                        )

                        FlowLayout(spacing: 6) {
                            ForEach(Self.suggestedCategories, id: \.self) { cat in
                                let active = categoryTag == cat
                                Button {
                                    categoryTag = cat
                                } label: {
                                    Text(cat)
                                        .font(.caption.weight(active ? .semibold : .regular))
                                        .foregroundStyle(active ? Color.shelfAccent : .primary)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 4)
                                        .background(
                                            active ? Color.shelfAccent.opacity(0.16) : Color.shelfWell,
                                            in: .capsule
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }

                // 5. Optional Custom Cover
                fieldGroup("Custom Cover (optional)") {
                    HStack(spacing: Spacing.m) {
                        if let customCover {
                            Color.clear
                                .frame(width: 64, height: 40)
                                .overlay {
                                    Image(nsImage: customCover)
                                        .resizable()
                                        .scaledToFill()
                                }
                                .clipped()
                                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                        Button("Choose Image...") { pickCover() }
                            .buttonStyle(.shelfSecondary)
                            .controlSize(.small)
                        if customCover != nil {
                            Button("Clear", role: .destructive) { customCover = nil }
                                .buttonStyle(.plain)
                                .font(.caption)
                                .foregroundStyle(.red)
                        }
                        Spacer()
                    }
                }
            }

            Divider().opacity(0.5)

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(existing == nil ? "Add" : "Save") {
                    save()
                    dismiss()
                }
                .buttonStyle(.shelfPrimary)
                .keyboardShortcut(.defaultAction)
                .disabled(!canSave)
            }
        }
        .padding(Spacing.xl)
        .frame(width: 460)
        .onAppear {
            if let existing {
                urlString = existing.urlString
                title = existing.title
                subtitle = existing.subtitle
                categoryTag = existing.categoryTag
            }
            focusedField = .url
        }
    }

    private func fieldGroup<Content: View>(
        _ label: LocalizedStringKey,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            content()
        }
    }

    private func editableField(
        text: Binding<String>,
        placeholder: String,
        field: Field
    ) -> some View {
        HStack(spacing: 6) {
            TextField("", text: text, prompt: Text(placeholder))
                .textFieldStyle(.plain)
                .font(.callout)
                .focused($focusedField, equals: field)

            if !text.wrappedValue.isEmpty {
                Button {
                    text.wrappedValue = ""
                    focusedField = field
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .help("Clear")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color.shelfWell, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(
                    focusedField == field ? Color.shelfAccent : Color.primary.opacity(0.10),
                    lineWidth: focusedField == field ? 1.5 : 1
                )
        )
    }

    private func pickCover() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.allowedContentTypes = [.image, .png, .jpeg, .webP]
        if panel.runModal() == .OK, let url = panel.url, let img = NSImage(contentsOf: url) {
            customCover = img
        }
    }

    private func save() {
        var cleanURL = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanURL.isEmpty else { return }
        if !cleanURL.lowercased().hasPrefix("http://") && !cleanURL.lowercased().hasPrefix("https://") {
            cleanURL = "https://" + cleanURL
        }
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallbackTitle = URL(string: cleanURL)?.host()?.replacingOccurrences(of: "www.", with: "") ?? cleanURL

        if let existing {
            let urlChanged = existing.urlString != cleanURL
            existing.urlString = cleanURL
            existing.title = cleanTitle.isEmpty ? fallbackTitle : cleanTitle
            existing.subtitle = subtitle.trimmingCharacters(in: .whitespacesAndNewlines)
            existing.categoryTag = categoryTag.trimmingCharacters(in: .whitespacesAndNewlines)
            if let customCover, SiteSnapshotService.shared.saveCustomSnapshot(customCover, for: existing.id) {
                existing.snapshotRevision += 1
            } else if urlChanged {
                SiteSnapshotService.shared.removeSnapshot(for: existing.id)
                existing.snapshotRevision += 1
            }
            try? context.save()
        } else {
            let created = InspirationSite(
                title: cleanTitle.isEmpty ? fallbackTitle : cleanTitle,
                urlString: cleanURL,
                subtitle: subtitle.trimmingCharacters(in: .whitespacesAndNewlines),
                categoryTag: categoryTag.trimmingCharacters(in: .whitespacesAndNewlines)
            )
            created.addedAt = Date()
            context.insert(created)
            if let customCover, SiteSnapshotService.shared.saveCustomSnapshot(customCover, for: created.id) {
                created.snapshotRevision += 1
            }
            try? context.save()
            // Pin newly added website to top-left and select it immediately
            app.siteSortField = .dateAdded
            app.siteSortAscending = false
            app.selectedSiteID = created.id
        }
    }
}
