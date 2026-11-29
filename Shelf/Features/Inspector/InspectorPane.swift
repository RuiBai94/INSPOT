import AppKit
import SwiftData
import SwiftUI
import ShelfUI

/// Right inspector pane modeled after Eagle 4.0 + Apple-native Liquid Glass.
/// Toggleable anytime with the `I` key (or toolbar button).
struct InspectorPane: View {
    @Environment(AppState.self) private var app
    @Environment(\.modelContext) private var context

    @Query private var assets: [Asset]
    @Query(sort: \ShelfCategory.createdAt) private var categories: [ShelfCategory]
    @Query private var inspirationSites: [InspirationSite]

    @State private var showTagPicker = false
    @State private var showFolderPicker = false
    @State private var batchTagText = ""
    @State private var missingFileAssetID: UUID? = nil

    private var actions: LibraryActions { LibraryActions(context: context, app: app) }

    private var selected: [Asset] {
        assets.filter { app.selectedAssetIDs.contains($0.id) }
    }

    private var selectedSite: InspirationSite? {
        guard app.selection == .inspirationSites, let id = app.selectedSiteID else { return nil }
        return inspirationSites.first { $0.id == id && !$0.isTrashed }
    }

    private var allLibraryTags: [String] {
        var counts: [String: Int] = [:]
        for asset in assets where !asset.isTrashed {
            for tag in asset.tags {
                counts[tag, default: 0] += 1
            }
        }
        for site in inspirationSites {
            for tag in site.tags {
                counts[tag, default: 0] += 1
            }
        }
        return counts
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key.localizedStandardCompare($1.key) == .orderedAscending }
            .map(\.key)
    }

    var body: some View {
        Group {
            if app.selection == .inspirationSites {
                if let site = selectedSite {
                    InspirationSiteInspectorDetail(
                        site: site,
                        allTags: allLibraryTags,
                        allCategories: Array(Set(inspirationSites.map(\.categoryTag).filter { !$0.isEmpty })).sorted()
                    )
                    .id(site.id)
                } else {
                    EmptyState(
                        symbol: "globe",
                        title: String(localized: "No Selection"),
                        message: String(localized: "Select a website to see its details.")
                    )
                }
            } else if selected.count == 1, let asset = selected.first {
                detail(for: asset)
            } else if selected.count > 1 {
                multipleSelection
            } else {
                EmptyState(
                    symbol: "sidebar.trailing",
                    title: String(localized: "No Selection"),
                    message: String(localized: "Select an item to see its details.")
                )
            }
        }
    }

    // MARK: - Multiple Selection

    private var multipleSelection: some View {
        VStack(spacing: Spacing.l) {
            Text("\(selected.count) items selected")
                .font(.headline)

            if selected.allSatisfy(\.isTrashed) {
                Button("Restore Selected") {
                    actions.restoreFromTrash(selected)
                }
                .buttonStyle(.shelfPrimary)

                Button("Delete Permanently", role: .destructive) {
                    app.isConfirmingPermanentDelete = true
                }
                .buttonStyle(.shelfSecondary)
            } else {
                Button("Quick Classify (F)") {
                    app.isPresentingQuickClassify = true
                }
                .buttonStyle(.shelfPrimary)

                Menu("Move to Collection") {
                    ForEach(categories) { category in
                        Button(category.name) { actions.move(selected, to: category) }
                    }
                    Divider()
                    Button("No Collection") { actions.move(selected, to: nil) }
                }
                .menuStyle(.borderlessButton)
                .frame(width: 180)

                VStack(spacing: Spacing.xs) {
                    Text("Rating")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    StarRatingControl(rating: selected.first?.rating ?? 0) { newRating in
                        actions.setRating(selected, rating: newRating)
                    }
                }

                VStack(alignment: .leading, spacing: Spacing.xs) {
                    Text("Batch Add Tag")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("Add tag to all...", text: $batchTagText)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit {
                            let trimmed = batchTagText.trimmingCharacters(in: .whitespacesAndNewlines)
                            guard !trimmed.isEmpty else { return }
                            for asset in selected where !asset.tags.contains(trimmed) {
                                asset.tags.append(trimmed)
                            }
                            app.recordRecentTag(trimmed)
                            try? context.save()
                            batchTagText = ""
                        }
                }
                .frame(width: 200)

                Button("Move to Trash", role: .destructive) {
                    actions.moveToTrash(selected)
                }
                .buttonStyle(.shelfSecondary)
            }
        }
        .padding(Spacing.xl)
        .frame(maxHeight: .infinity, alignment: .center)
    }

    // MARK: - Single Asset Detail (Eagle 4.0 Layout)

    private func detail(for asset: Asset) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.m) {
                // 1. Trashed Banner (if in Trash)
                if asset.isTrashed {
                    HStack(spacing: Spacing.s) {
                        Button("Restore") {
                            actions.restoreFromTrash([asset])
                        }
                        .buttonStyle(.shelfPrimary)
                        .controlSize(.small)

                        Button("Delete Permanently", role: .destructive) {
                            app.isConfirmingPermanentDelete = true
                        }
                        .buttonStyle(.shelfSecondary)
                        .controlSize(.small)
                    }
                }

                // 2. Preview Thumbnail
                ThumbnailProvider(asset: asset) { loaded in
                    let image = loaded?.image
                    ZStack {
                        RoundedRectangle.shelf(Radius.medium)
                            .fill(Color.shelfWell)
                        if loaded?.hasTransparency == true {
                            CheckerboardView()
                                .clipShape(RoundedRectangle.shelf(Radius.medium))
                        }
                        if let image {
                            image.resizable().aspectRatio(contentMode: .fit).padding(Spacing.s)
                        } else {
                            TypeBadge(symbol: asset.kind.symbol, kindTitle: asset.kind.title)
                        }
                    }
                    .frame(height: 170)
                    .clipShape(RoundedRectangle.shelf(Radius.medium))
                    .contentShape(.rect)
                    .onTapGesture {
                        if !asset.isLink { app.expandedAssetID = asset.id }
                    }
                    .help("Click to expand")
                }

                // 3. Inline Name Editor
                AssetNameEditor(asset: asset, actions: actions)
                    .id(asset.id)

                // 4. Dominant Color Palette
                if !asset.dominantColors.isEmpty {
                    SwatchRow(hexes: asset.dominantColors) { hex in
                        app.searchText = hex
                    }
                }

                // 5. Quick Actions
                actionsRow(for: asset)

                // 6. Source URL Box (Eagle style)
                if let sourceURL = asset.linkURL {
                    SourceURLField(url: sourceURL)
                }

                // 7. Note Editor
                NoteEditor(asset: asset, context: context)

                Divider()
                    .opacity(0.6)

                // 8. Tags Section (Eagle tinted pills + '+' popover picker)
                VStack(alignment: .leading, spacing: Spacing.s) {
                    Text("Tags")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)

                    FlowLayout(spacing: 6) {
                        ForEach(asset.tags, id: \.self) { tag in
                            EagleTintedChip(
                                title: tag,
                                tint: EagleTagTint.color(for: tag)
                            ) {
                                asset.tags.removeAll { $0 == tag }
                                try? context.save()
                            }
                        }

                        Button {
                            showTagPicker.toggle()
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 28, height: 24)
                                .background(Color.shelfWell, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .help("Add Tag")
                        .popover(isPresented: $showTagPicker, arrowEdge: .leading) {
                            EagleTagPickerPopover(
                                asset: asset,
                                allTags: allLibraryTags,
                                recentTags: app.recentTags,
                                onToggleTag: { tag in
                                    toggleTag(tag, on: asset)
                                }
                            )
                        }
                    }
                }

                Divider()
                    .opacity(0.6)

                // 9. Folders Section (Eagle tinted folder chips + '+' popover picker)
                VStack(alignment: .leading, spacing: Spacing.s) {
                    Text("Folders")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)

                    let assignedIDs = asset.allCategoryIDs
                    let assignedFolders = categories.filter { assignedIDs.contains($0.id) }

                    FlowLayout(spacing: 6) {
                        ForEach(assignedFolders) { folder in
                            EagleTintedChip(
                                title: folder.name,
                                tint: folderTint(for: folder)
                            ) {
                                actions.removeFromCategory(asset, categoryID: folder.id)
                            }
                        }

                        Button {
                            showFolderPicker.toggle()
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 28, height: 24)
                                .background(Color.shelfWell, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .help("Add to Folder")
                        .popover(isPresented: $showFolderPicker, arrowEdge: .leading) {
                            EagleFolderPickerPopover(
                                asset: asset,
                                categories: categories,
                                actions: actions
                            )
                        }
                    }
                }

                Divider()
                    .opacity(0.6)

                // 10. Properties Section (Eagle key-value grid with inline Rating)
                VStack(alignment: .leading, spacing: Spacing.s) {
                    Text("Properties")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)

                    HStack(alignment: .center) {
                        Text("Rating")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer(minLength: Spacing.m)
                        StarRatingControl(rating: asset.rating) { newRating in
                            actions.setRating([asset], rating: newRating)
                        }
                    }

                    metadata(for: asset)
                }

                if !asset.visionLabels.isEmpty {
                    Divider().opacity(0.6)
                    section("Detected") {
                        DetectedTags(labels: asset.visionLabels)
                    }
                }

                if !asset.originalPath.isEmpty {
                    Divider().opacity(0.6)
                    section("Location") {
                        PathBreadcrumb(path: asset.originalPath) {
                            actions.revealInFinder(asset)
                        }
                    }
                }

                if !asset.isLink, missingFileAssetID == asset.id {
                    Button("Locate File...") { app.requestImport() }
                        .buttonStyle(.glass)
                }
            }
            .padding(Spacing.l)
        }
        .task(id: "\(asset.id)-\(asset.originalPath)") {
            guard !asset.isLink else {
                if missingFileAssetID == asset.id { missingFileAssetID = nil }
                return
            }
            let bookmark = asset.bookmark
            let path = asset.originalPath
            let id = asset.id
            let exists = await Task.detached(priority: .utility) {
                BookmarkStore.resolveURL(bookmark, fallbackPath: path) != nil
            }.value
            if !Task.isCancelled {
                missingFileAssetID = exists ? nil : id
            }
        }
    }

    private func toggleTag(_ rawTag: String, on asset: Asset) {
        let trimmed = rawTag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if let idx = asset.tags.firstIndex(where: { $0.caseInsensitiveCompare(trimmed) == .orderedSame }) {
            asset.tags.remove(at: idx)
        } else {
            asset.tags.append(trimmed)
            app.recordRecentTag(trimmed)
        }
        try? context.save()
    }

    private func folderTint(for folder: ShelfCategory) -> Color {
        if !folder.colorHex.isEmpty, let custom = Color(hex: folder.colorHex) {
            return custom
        }
        return EagleTagTint.color(for: folder.name)
    }

    // MARK: - Subviews

    private func actionsRow(for asset: Asset) -> some View {
        HStack(spacing: Spacing.s) {
            Button {
                actions.open(asset)
            } label: {
                actionLabel("Open", symbol: "arrow.up.forward.app")
            }

            CopyButton(asset: asset, actions: actions)
                .id(asset.id)

            if !asset.isLink {
                Button {
                    actions.revealInFinder(asset)
                } label: {
                    actionLabel(nil, symbol: "folder")
                }
                .help("Reveal in Finder")
                .accessibilityLabel("Reveal in Finder")
            }
        }
        .buttonStyle(.shelfSecondary)
    }

    private func actionLabel(_ title: LocalizedStringKey?, symbol: String) -> some View {
        HStack(spacing: Spacing.xs) {
            Image(systemName: symbol)
            if let title {
                Text(title)
            }
        }
        .frame(maxWidth: title == nil ? nil : .infinity)
    }

    private func metadata(for asset: Asset) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            if let dimensions = asset.dimensionsText {
                row("Dimensions", dimensions)
            }
            if let size = asset.fileSizeText {
                row("Size", size)
            }
            row("Kind", asset.kind.title)
            if !asset.fileExtension.isEmpty {
                row("Format", asset.fileExtension.uppercased())
            }
            if let duration = asset.durationText {
                row("Duration", duration)
            }
            if !asset.platform.isEmpty, asset.platform != "other" {
                row("Platform", asset.platform.capitalized)
            }
            if !asset.uploader.isEmpty {
                row("Creator", asset.uploader)
            }
            if let sourceURL = asset.linkURL {
                clickableSourceRow(
                    name: asset.sourceName ?? asset.linkDomain ?? sourceURL.absoluteString,
                    host: sourceURL.host() ?? "",
                    url: sourceURL
                )
            }
            row("Added", asset.addedAt.formatted(date: .abbreviated, time: .shortened))
            if let modified = asset.contentModifiedAt {
                row("Modified", modified.formatted(date: .abbreviated, time: .shortened))
            }
        }
    }

    private func clickableSourceRow(name: String, host: String, url: URL) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text("Source")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer(minLength: Spacing.m)
            Button {
                NSWorkspace.shared.open(url)
            } label: {
                HStack(spacing: Spacing.xs) {
                    SourceIconView(host: host)
                    Text(name)
                        .font(.caption)
                        .foregroundStyle(Color.shelfAccent)
                        .lineLimit(1)
                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                }
            }
            .buttonStyle(.plain)
            .help(url.absoluteString)
        }
    }

    private func row(_ label: LocalizedStringKey, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer(minLength: Spacing.m)
            Text(value)
                .font(.caption)
                .foregroundStyle(.primary)
                .multilineTextAlignment(.trailing)
        }
    }

    private func section<Content: View>(
        _ title: LocalizedStringKey,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: Spacing.s) {
            Text(title)
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)
            content()
        }
    }
}

// MARK: - Eagle-Style Tinted Pill Chip

private enum EagleTagTint {
    private static let palette: [Color] = [
        Color(red: 0.78, green: 0.34, blue: 0.56), // Rose / Mauve
        Color(red: 0.72, green: 0.62, blue: 0.25), // Warm Olive / Gold
        Color(red: 0.24, green: 0.60, blue: 0.74), // Teal / Cyan
        Color(red: 0.48, green: 0.44, blue: 0.84), // Indigo
        Color(red: 0.30, green: 0.66, blue: 0.44), // Emerald
        Color(red: 0.84, green: 0.48, blue: 0.26), // Terracotta
    ]

    static func color(for key: String) -> Color {
        var hash: UInt64 = 5381
        for byte in key.lowercased().utf8 {
            hash = ((hash << 5) &+ hash) &+ UInt64(byte)
        }
        return palette[Int(hash % UInt64(palette.count))]
    }
}

private struct EagleTintedChip: View {
    let title: String
    let tint: Color
    let onRemove: () -> Void

    var body: some View {
        HStack(spacing: 5) {
            Text(title)
                .font(.caption.weight(.medium))
                .lineLimit(1)
            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(.system(size: 8.5, weight: .bold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(tint.opacity(0.16), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(tint.opacity(0.42), lineWidth: 1)
        )
    }
}

// MARK: - Eagle-Style Tag Picker Popover (Matches Figure 1)

private struct EagleTagPickerPopover: View {
    let asset: Asset
    let allTags: [String]
    let recentTags: [String]
    let onToggleTag: (String) -> Void

    @State private var query = ""
    @FocusState private var searchFocused: Bool

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var filteredRecent: [String] {
        let source = recentTags.isEmpty ? Array(allTags.prefix(6)) : recentTags
        guard !trimmedQuery.isEmpty else { return Array(source.prefix(8)) }
        return source.filter { $0.localizedCaseInsensitiveContains(trimmedQuery) }
    }

    private var filteredAll: [String] {
        let recentSet = Set(filteredRecent.map { $0.lowercased() })
        let base = trimmedQuery.isEmpty
            ? allTags.filter { !recentSet.contains($0.lowercased()) }
            : allTags.filter { $0.localizedCaseInsensitiveContains(trimmedQuery) }
        return base
    }

    private var exactExists: Bool {
        guard !trimmedQuery.isEmpty else { return true }
        return allTags.contains { $0.caseInsensitiveCompare(trimmedQuery) == .orderedSame }
            || asset.tags.contains { $0.caseInsensitiveCompare(trimmedQuery) == .orderedSame }
    }

    private func isApplied(_ tag: String) -> Bool {
        asset.tags.contains { $0.caseInsensitiveCompare(tag) == .orderedSame }
    }

    private let columns = [
        GridItem(.flexible(), spacing: 8),
        GridItem(.flexible(), spacing: 8)
    ]

    var body: some View {
        VStack(spacing: 0) {
            // Search / Create Header
            HStack(spacing: Spacing.s) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                TextField("Search or create tag...", text: $query)
                    .textFieldStyle(.plain)
                    .font(.callout)
                    .focused($searchFocused)
                    .onSubmit {
                        guard !trimmedQuery.isEmpty else { return }
                        onToggleTag(trimmedQuery)
                        query = ""
                    }
                if !query.isEmpty {
                    Button { query = "" } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, Spacing.m)
            .padding(.vertical, 10)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.m) {
                    // Quick create row when typing a new tag
                    if !trimmedQuery.isEmpty && !exactExists {
                        Button {
                            onToggleTag(trimmedQuery)
                            query = ""
                        } label: {
                            HStack(spacing: Spacing.s) {
                                Image(systemName: "plus.circle.fill")
                                    .foregroundStyle(Color.shelfAccent)
                                Text("Create \"\(trimmedQuery)\"")
                                    .font(.callout.weight(.medium))
                                Spacer()
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(Color.shelfAccent.opacity(0.12), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }

                    // Recently Used section (2-column grid matching Figure 1)
                    if !filteredRecent.isEmpty {
                        VStack(alignment: .leading, spacing: Spacing.xs) {
                            Text("\(String(localized: "Recently")) (\(filteredRecent.count))")
                                .font(.caption)
                                .foregroundStyle(.secondary)

                            LazyVGrid(columns: columns, spacing: 6) {
                                ForEach(filteredRecent, id: \.self) { tag in
                                    tagGridRow(tag: tag, isRecent: true)
                                }
                            }
                        }
                    }

                    // All Tags section (2-column grid)
                    if !filteredAll.isEmpty {
                        if !filteredRecent.isEmpty {
                            Divider().opacity(0.6)
                        }
                        VStack(alignment: .leading, spacing: Spacing.xs) {
                            Text("\(String(localized: "All Tags")) (\(filteredAll.count))")
                                .font(.caption)
                                .foregroundStyle(.secondary)

                            LazyVGrid(columns: columns, spacing: 6) {
                                ForEach(filteredAll, id: \.self) { tag in
                                    tagGridRow(tag: tag, isRecent: false)
                                }
                            }
                        }
                    }

                    if filteredRecent.isEmpty && filteredAll.isEmpty && trimmedQuery.isEmpty {
                        Text("Type a tag name above and press Return to create one.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, Spacing.l)
                    }
                }
                .padding(Spacing.m)
            }
        }
        .frame(width: 340, height: 320)
        .onAppear { searchFocused = true }
    }

    private func tagGridRow(tag: String, isRecent: Bool) -> some View {
        let applied = isApplied(tag)
        let tint = EagleTagTint.color(for: tag)

        return Button {
            onToggleTag(tag)
        } label: {
            HStack(spacing: 7) {
                if applied {
                    Image(systemName: "checkmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(isRecent ? Color.orange : tint)
                        .frame(width: 12)
                } else if isRecent {
                    Image(systemName: "clock.fill")
                        .font(.system(size: 10))
                        .foregroundStyle(Color.orange.opacity(0.85))
                        .frame(width: 12)
                } else {
                    Circle()
                        .fill(tint)
                        .frame(width: 7, height: 7)
                        .frame(width: 12)
                }

                Text(tag)
                    .font(.callout)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 6)
            .background(
                applied ? Color.primary.opacity(0.11) : Color.clear,
                in: RoundedRectangle(cornerRadius: 7, style: .continuous)
            )
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Eagle-Style Folder Picker Popover

private struct EagleFolderPickerPopover: View {
    let asset: Asset
    let categories: [ShelfCategory]
    let actions: LibraryActions

    @State private var query = ""
    @FocusState private var searchFocused: Bool

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var filtered: [ShelfCategory] {
        guard !trimmedQuery.isEmpty else { return categories }
        return categories.filter { $0.name.localizedCaseInsensitiveContains(trimmedQuery) }
    }

    private var exactExists: Bool {
        guard !trimmedQuery.isEmpty else { return true }
        return categories.contains { $0.name.caseInsensitiveCompare(trimmedQuery) == .orderedSame }
    }

    private let columns = [
        GridItem(.flexible(), spacing: 8),
        GridItem(.flexible(), spacing: 8)
    ]

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: Spacing.s) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                TextField("Search or create folder...", text: $query)
                    .textFieldStyle(.plain)
                    .font(.callout)
                    .focused($searchFocused)
                    .onSubmit {
                        if let exact = categories.first(where: { $0.name.caseInsensitiveCompare(trimmedQuery) == .orderedSame }) {
                            toggleFolder(exact)
                        } else if !trimmedQuery.isEmpty {
                            let created = actions.createCategory(name: trimmedQuery, focusForRename: false)
                            actions.addToCategory([asset], category: created)
                            query = ""
                        }
                    }
            }
            .padding(.horizontal, Spacing.m)
            .padding(.vertical, 10)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.m) {
                    if !trimmedQuery.isEmpty && !exactExists {
                        Button {
                            let created = actions.createCategory(name: trimmedQuery, focusForRename: false)
                            actions.addToCategory([asset], category: created)
                            query = ""
                        } label: {
                            HStack(spacing: Spacing.s) {
                                Image(systemName: "folder.badge.plus")
                                    .foregroundStyle(Color.shelfAccent)
                                Text("Create \"\(trimmedQuery)\"")
                                    .font(.callout.weight(.medium))
                                Spacer()
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 7)
                            .background(Color.shelfAccent.opacity(0.12), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }

                    let assignedIDs = asset.allCategoryIDs
                    LazyVGrid(columns: columns, spacing: 6) {
                        ForEach(filtered) { folder in
                            let assigned = assignedIDs.contains(folder.id)
                            let tint: Color = (!folder.colorHex.isEmpty ? Color(hex: folder.colorHex) : nil)
                                ?? EagleTagTint.color(for: folder.name)
                            Button {
                                toggleFolder(folder)
                            } label: {
                                HStack(spacing: 7) {
                                    if assigned {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 10, weight: .bold))
                                            .foregroundStyle(tint)
                                            .frame(width: 12)
                                    } else {
                                        CategoryIconView(category: folder, size: 13, tint: tint)
                                            .frame(width: 14)
                                    }
                                    Text(folder.name)
                                        .font(.callout)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, 9)
                                .padding(.vertical, 6)
                                .background(
                                    assigned ? Color.primary.opacity(0.11) : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                                )
                                .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .padding(Spacing.m)
            }
        }
        .frame(width: 320, height: 280)
        .onAppear { searchFocused = true }
    }

    private func toggleFolder(_ folder: ShelfCategory) {
        if asset.allCategoryIDs.contains(folder.id) {
            actions.removeFromCategory(asset, categoryID: folder.id)
        } else {
            actions.addToCategory([asset], category: folder)
        }
    }
}

// MARK: - Source URL Box (Eagle style)

private struct SourceURLField: View {
    let url: URL
    @State private var copied = false

    var body: some View {
        HStack(spacing: 6) {
            Button {
                NSWorkspace.shared.open(url)
            } label: {
                Text(url.absoluteString)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)
            .help(url.absoluteString)

            Button {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(url.absoluteString, forType: .string)
                copied = true
                Task {
                    try? await Task.sleep(for: .seconds(1.5))
                    copied = false
                }
            } label: {
                Image(systemName: copied ? "checkmark" : "link")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(copied ? Color.shelfAccent : .secondary)
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.plain)
            .help("Copy URL")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(Color.shelfWell.opacity(0.75), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
}

// MARK: - Supporting Controls

private struct DetectedTags: View {
    let labels: [String]

    @Environment(AppState.self) private var app

    var body: some View {
        FlowLayout(spacing: Spacing.xs) {
            ForEach(labels.prefix(8), id: \.self) { label in
                Button {
                    app.searchText = label
                } label: {
                    TagChip(text: label)
                }
                .buttonStyle(.plain)
                .help("Search for \(label)")
            }
        }
    }
}

private struct PathBreadcrumb: View {
    let path: String
    let onReveal: () -> Void

    private var components: [String] {
        let display = path.replacingOccurrences(
            of: FileManager.default.homeDirectoryForCurrentUser.path,
            with: ""
        )
        return display.split(separator: "/").map(String.init)
    }

    var body: some View {
        Button(action: onReveal) {
            FlowLayout(spacing: Spacing.xs) {
                ForEach(Array(components.enumerated()), id: \.offset) { index, part in
                    HStack(spacing: Spacing.xs) {
                        if index > 0 {
                            Image(systemName: "chevron.right")
                                .font(.system(size: 7, weight: .semibold))
                                .foregroundStyle(.tertiary)
                        }
                        Text(part)
                            .font(.caption)
                            .foregroundStyle(index == components.count - 1 ? .primary : .secondary)
                            .lineLimit(1)
                    }
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help("Reveal in Finder")
    }
}

private struct CopyButton: View {
    let asset: Asset
    let actions: LibraryActions

    @State private var copied = false

    var body: some View {
        Button {
            actions.copy(asset)
            copied = true
        } label: {
            HStack(spacing: Spacing.xs) {
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                Text(copied ? "Copied" : "Copy")
            }
            .frame(maxWidth: .infinity)
        }
        .foregroundStyle(copied ? Color.shelfSidebarActive : .primary)
        .shelfAnimation(Motion.snappy, value: copied)
        .task(id: copied) {
            guard copied else { return }
            try? await Task.sleep(for: .seconds(3))
            copied = false
        }
    }
}

private struct SourceIconView: View {
    let host: String

    @State private var icon: NSImage?

    var body: some View {
        Group {
            if let icon {
                Image(nsImage: icon)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 14, height: 14)
                    .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
            }
        }
        .task(id: host) {
            guard !host.isEmpty,
                  let data = await LinkPreviewService.sourceIcon(forHost: host),
                  let image = NSImage(data: data)
            else { return }
            icon = image
        }
    }
}

private struct NoteEditor: View {
    @Bindable var asset: Asset
    let context: ModelContext

    @State private var saveTask: Task<Void, Never>?

    var body: some View {
        ZStack(alignment: .topLeading) {
            if asset.note.isEmpty {
                Text("Add a note...")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 8)
                    .allowsHitTesting(false)
            }
            TextEditor(text: $asset.note)
                .font(.callout)
                .scrollContentBackground(.hidden)
                .frame(minHeight: 54, maxHeight: 76)
                .padding(4)
                .onChange(of: asset.note) { _, _ in
                    saveTask?.cancel()
                    saveTask = Task { @MainActor in
                        try? await Task.sleep(for: .milliseconds(450))
                        guard !Task.isCancelled else { return }
                        try? context.save()
                    }
                }
        }
        .background(Color.shelfWell.opacity(0.75), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .onDisappear {
            saveTask?.cancel()
            try? context.save()
        }
    }
}

private struct AssetNameEditor: View {
    let asset: Asset
    let actions: LibraryActions

    @State private var draft: String = ""

    var body: some View {
        HStack(spacing: 4) {
            InlineRenameField(
                text: $draft,
                placeholder: String(localized: "Name"),
                font: .systemFont(ofSize: 13, weight: .semibold),
                autoFocus: false,
                selectAllOnFocus: false,
                onCommit: { newName in
                    actions.renameAsset(asset, to: newName)
                    draft = asset.name
                },
                onCancel: {
                    draft = asset.name
                }
            )
            .frame(height: 20)
            if !asset.fileExtension.isEmpty {
                Text(".\(asset.fileExtension)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(Color.shelfWell.opacity(0.65), in: RoundedRectangle.shelf(Radius.small))
        .onAppear { draft = asset.name }
        .onChange(of: asset.name) { _, updated in
            if draft != updated { draft = updated }
        }
        .onDisappear { actions.renameAsset(asset, to: draft) }
    }
}

private struct StarRatingControl: View {
    let rating: Int
    let onChange: (Int) -> Void

    var body: some View {
        HStack(spacing: 4) {
            ForEach(1...5, id: \.self) { star in
                Button {
                    onChange(rating == star ? 0 : star)
                } label: {
                    Image(systemName: star <= rating ? "star.fill" : "star")
                        .font(.system(size: 13))
                        .foregroundStyle(star <= rating ? Color.orange : Color.secondary.opacity(0.45))
                }
                .buttonStyle(.plain)
                .help("Rate \(star) star(s)")
            }
            if rating > 0 {
                Button {
                    onChange(0)
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .help("Clear rating")
                .padding(.leading, 2)
            }
        }
    }
}

// MARK: - Inspiration Site Inspector Detail (Consistent with Image/Video Inspector)

private struct InspirationSiteInspectorDetail: View {
    @Bindable var site: InspirationSite
    let allTags: [String]
    let allCategories: [String]

    @Environment(AppState.self) private var app
    @Environment(\.modelContext) private var context

    @State private var snapshot: NSImage?
    @State private var isRefreshing = false
    @State private var copied = false
    @State private var showTagPopover = false
    @State private var tagQuery = ""
    @State private var showCategoryPopover = false
    @State private var categoryQuery = ""
    @State private var noteSaveTask: Task<Void, Never>?

    private static let defaultCategories = InspirationSitesView.curatedCategories

    private var mergedCategories: [String] {
        Array(Set(Self.defaultCategories + allCategories)).sorted()
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Spacing.m) {
                // 1. Live Website Cover Preview (strictly bounded, zero overflow; click opens in default browser)
                Color.clear
                    .frame(height: 158)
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
                                    VStack(spacing: 6) {
                                        Image(systemName: "globe")
                                            .font(.system(size: 26, weight: .light))
                                            .foregroundStyle(.secondary)
                                        Text(site.host)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                        }
                    }
                    .clipped()
                    .clipShape(RoundedRectangle.shelf(Radius.medium))
                    .contentShape(.rect)
                    .onTapGesture { openInBrowser() }
                    .help("Open in Browser")

                // 2. Inline Editable Title (Click-outside commits, Escape reverts)
                InlineRenameField(
                    text: $site.title,
                    placeholder: String(localized: "Site Title"),
                    font: .systemFont(ofSize: 13, weight: .semibold),
                    autoFocus: false,
                    selectAllOnFocus: false,
                    onCommit: { newTitle in
                        site.title = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                        try? context.save()
                    }
                )
                .frame(height: 20)
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(Color.shelfWell.opacity(0.65), in: RoundedRectangle.shelf(Radius.small))

                // 3. Quick Actions (Open in Default Browser, Copy URL, Refresh Cover)
                HStack(spacing: Spacing.s) {
                    Button { openInBrowser() } label: {
                        HStack(spacing: Spacing.xs) {
                            Image(systemName: "arrow.up.forward.app")
                            Text("Open")
                        }
                        .frame(maxWidth: .infinity)
                    }

                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(site.url?.absoluteString ?? site.urlString, forType: .string)
                        copied = true
                        Task {
                            try? await Task.sleep(for: .seconds(2))
                            copied = false
                        }
                    } label: {
                        HStack(spacing: Spacing.xs) {
                            Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            Text(copied ? "Copied" : "Copy")
                        }
                        .frame(maxWidth: .infinity)
                    }

                    Button {
                        Task {
                            isRefreshing = true
                            snapshot = await SiteSnapshotService.shared.captureIfNeeded(for: site, force: true)
                            isRefreshing = false
                        }
                    } label: {
                        if isRefreshing {
                            ProgressView().controlSize(.mini).frame(width: 14, height: 14)
                        } else {
                            Image(systemName: "arrow.clockwise")
                        }
                    }
                    .help("Refresh Cover Snapshot")
                }
                .buttonStyle(.shelfSecondary)

                // 4. Directly Editable URL Field + Open/Copy
                HStack(spacing: 6) {
                    InlineRenameField(
                        text: $site.urlString,
                        placeholder: "https://example.com",
                        font: .systemFont(ofSize: 11),
                        autoFocus: false,
                        selectAllOnFocus: false,
                        onCommit: { newURL in
                            site.urlString = newURL.trimmingCharacters(in: .whitespacesAndNewlines)
                            try? context.save()
                        }
                    )
                    .frame(height: 18)

                    if !site.urlString.isEmpty {
                        Button {
                            site.urlString = ""
                            try? context.save()
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 11))
                                .foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                        .help("Clear")
                    }

                    Button {
                        openInBrowser()
                    } label: {
                        Image(systemName: "arrow.up.right")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: 20, height: 20)
                    }
                    .buttonStyle(.plain)
                    .help("Open in Browser")
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 6)
                .background(Color.shelfWell.opacity(0.75), in: RoundedRectangle(cornerRadius: 7, style: .continuous))

                // 5. Subtitle & Note
                VStack(alignment: .leading, spacing: 6) {
                    InlineRenameField(
                        text: $site.subtitle,
                        placeholder: String(localized: "Subtitle / Description (e.g. 设计工作室 · 品牌视觉)"),
                        font: .systemFont(ofSize: 12),
                        autoFocus: false,
                        selectAllOnFocus: false,
                        onCommit: { newSub in
                            site.subtitle = newSub.trimmingCharacters(in: .whitespacesAndNewlines)
                            try? context.save()
                        }
                    )
                    .frame(height: 18)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .background(Color.shelfWell.opacity(0.75), in: RoundedRectangle(cornerRadius: 7, style: .continuous))

                    ZStack(alignment: .topLeading) {
                        if site.note.isEmpty {
                            Text("Add a note...")
                                .font(.caption)
                                .foregroundStyle(.tertiary)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 8)
                                .allowsHitTesting(false)
                        }
                        TextEditor(text: $site.note)
                            .font(.callout)
                            .scrollContentBackground(.hidden)
                            .frame(minHeight: 54, maxHeight: 76)
                            .padding(4)
                            .onChange(of: site.note) { _, _ in
                                noteSaveTask?.cancel()
                                noteSaveTask = Task { @MainActor in
                                    try? await Task.sleep(for: .milliseconds(450))
                                    guard !Task.isCancelled else { return }
                                    try? context.save()
                                }
                            }
                    }
                    .background(Color.shelfWell.opacity(0.75), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    .onDisappear {
                        noteSaveTask?.cancel()
                        try? context.save()
                    }
                }

                Divider().opacity(0.6)

                // 6. Tags (Identical Eagle pill chips + '+' popover)
                VStack(alignment: .leading, spacing: Spacing.s) {
                    Text("Tags")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)

                    FlowLayout(spacing: 6) {
                        ForEach(site.tags, id: \.self) { tag in
                            EagleTintedChip(
                                title: tag,
                                tint: EagleTagTint.color(for: tag)
                            ) {
                                site.tags.removeAll { $0 == tag }
                                try? context.save()
                            }
                        }

                        Button {
                            showTagPopover.toggle()
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 28, height: 24)
                                .background(Color.shelfWell, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .help("Add Tag")
                        .popover(isPresented: $showTagPopover, arrowEdge: .leading) {
                            siteTagPopover
                        }
                    }
                }

                Divider().opacity(0.6)

                // 7. Category (Identical pill chip + '+' selector)
                VStack(alignment: .leading, spacing: Spacing.s) {
                    Text("Category Tag")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)

                    FlowLayout(spacing: 6) {
                        if !site.categoryTag.isEmpty {
                            EagleTintedChip(
                                title: site.categoryTag,
                                tint: EagleTagTint.color(for: site.categoryTag)
                            ) {
                                site.categoryTag = ""
                                try? context.save()
                            }
                        }

                        Button {
                            showCategoryPopover.toggle()
                        } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 28, height: 24)
                                .background(Color.shelfWell, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .popover(isPresented: $showCategoryPopover, arrowEdge: .leading) {
                            siteCategoryPopover
                        }
                    }
                }

                Divider().opacity(0.6)

                // 8. Properties (Identical key-value layout)
                VStack(alignment: .leading, spacing: Spacing.s) {
                    Text("Properties")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)

                    HStack(alignment: .center) {
                        Text("Rating")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer(minLength: Spacing.m)
                        StarRatingControl(rating: site.rating) { newRating in
                            site.rating = newRating
                            try? context.save()
                        }
                    }

                    propRow("Kind", String(localized: "Website"))
                    propRow("Source", site.host)

                    HStack(alignment: .center) {
                        Text("Favorites")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer(minLength: Spacing.m)
                        Button {
                            site.isFavorite.toggle()
                            try? context.save()
                        } label: {
                            Label(
                                site.isFavorite ? String(localized: "Favorited") : String(localized: "Add to Favorites"),
                                systemImage: site.isFavorite ? "star.fill" : "star"
                            )
                            .font(.caption)
                            .foregroundStyle(site.isFavorite ? Color.orange : .secondary)
                        }
                        .buttonStyle(.plain)
                    }

                    propRow("Added", site.addedAt.formatted(date: .abbreviated, time: .shortened))
                }
            }
            .padding(Spacing.l)
        }
        .task(id: "\(site.id)-\(site.snapshotRevision)") {
            snapshot = await SiteSnapshotService.shared.loadCachedImage(for: site.id, revision: site.snapshotRevision)
        }
    }

    private func openInBrowser() {
        guard let url = site.url else { return }
        NSWorkspace.shared.open(url)
    }

    private func propRow(_ label: LocalizedStringKey, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer(minLength: Spacing.m)
            Text(value)
                .font(.caption)
                .foregroundStyle(.primary)
                .multilineTextAlignment(.trailing)
        }
    }

    private var siteTagPopover: some View {
        let trimmed = tagQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered = trimmed.isEmpty
            ? Array(allTags.prefix(16))
            : allTags.filter { $0.localizedCaseInsensitiveContains(trimmed) }

        return VStack(alignment: .leading, spacing: Spacing.s) {
            TextField("Search or create tag...", text: $tagQuery)
                .textFieldStyle(.roundedBorder)
                .onSubmit {
                    guard !trimmed.isEmpty else { return }
                    toggleSiteTag(trimmed)
                    tagQuery = ""
                }

            ScrollView {
                LazyVGrid(
                    columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)],
                    spacing: 6
                ) {
                    ForEach(filtered, id: \.self) { tag in
                        let applied = site.tags.contains { $0.caseInsensitiveCompare(tag) == .orderedSame }
                        Button { toggleSiteTag(tag) } label: {
                            HStack(spacing: 6) {
                                Image(systemName: applied ? "checkmark" : "circle.fill")
                                    .font(.system(size: applied ? 10 : 6, weight: .bold))
                                    .foregroundStyle(EagleTagTint.color(for: tag))
                                Text(tag)
                                    .font(.callout)
                                    .lineLimit(1)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(
                                applied ? Color.primary.opacity(0.11) : Color.clear,
                                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .frame(maxHeight: 180)
        }
        .padding(Spacing.m)
        .frame(width: 280)
    }

    private var siteCategoryPopover: some View {
        let trimmed = categoryQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        return VStack(alignment: .leading, spacing: Spacing.s) {
            TextField("Category Tag", text: $categoryQuery)
                .textFieldStyle(.roundedBorder)
                .onSubmit {
                    guard !trimmed.isEmpty else { return }
                    site.categoryTag = trimmed
                    try? context.save()
                    categoryQuery = ""
                    showCategoryPopover = false
                }

            LazyVGrid(
                columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)],
                spacing: 6
            ) {
                ForEach(mergedCategories, id: \.self) { cat in
                    let active = site.categoryTag == cat
                    Button {
                        site.categoryTag = cat
                        try? context.save()
                        showCategoryPopover = false
                    } label: {
                        HStack(spacing: 6) {
                            if active {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(Color.shelfAccent)
                            }
                            Text(cat)
                                .font(.callout)
                                .lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(
                            active ? Color.shelfAccent.opacity(0.14) : Color.primary.opacity(0.05),
                            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(Spacing.m)
        .frame(width: 260)
    }

    private func toggleSiteTag(_ tag: String) {
        if let idx = site.tags.firstIndex(where: { $0.caseInsensitiveCompare(tag) == .orderedSame }) {
            site.tags.remove(at: idx)
        } else {
            site.tags.append(tag)
            app.recordRecentTag(tag)
        }
        try? context.save()
    }
}
