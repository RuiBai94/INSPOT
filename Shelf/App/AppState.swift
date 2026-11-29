import AppKit
import Foundation
import Observation
import SwiftUI

/// App-wide appearance mode (Follow System, Light, Dark).
enum AppAppearance: String, CaseIterable, Identifiable {
    case system
    case light
    case dark

    static let storageKey = "appAppearance"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: String(localized: "Follow System")
        case .light: String(localized: "Light")
        case .dark: String(localized: "Dark")
        }
    }

    var symbol: String {
        switch self {
        case .system: "circle.lefthalf.filled"
        case .light: "sun.max.fill"
        case .dark: "moon.fill"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }

    var nsAppearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }

    @MainActor
    func applyToApplication() {
        NSApp?.appearance = nsAppearance
    }
}

/// Secondary tabs inside the unified "整理中心" (Organize) workspace.
enum OrganizeTab: String, CaseIterable, Identifiable {
    case uncategorized
    case untagged
    case tags

    var id: String { rawValue }

    var title: String {
        switch self {
        case .uncategorized: String(localized: "Uncategorized")
        case .untagged: String(localized: "Untagged")
        case .tags: String(localized: "Tags")
        }
    }

    var symbol: String {
        switch self {
        case .uncategorized: "tray"
        case .untagged: "tag.slash"
        case .tags: "tag"
        }
    }
}

/// What the sidebar is pointing at (Eagle-style smart views + Organize + Inspiration Sites + Smart Folders + nested folders).
enum LibrarySelection: Hashable, Codable {
    case allItems
    case organize
    case recent
    case trash
    case inspirationSites
    case smartFolder(UUID)
    case category(UUID)
}

enum ViewMode: String, Hashable, CaseIterable, Sendable {
    case grid
    case canvas
    case list

    var symbol: String {
        switch self {
        case .grid: "square.grid.2x2"
        case .canvas: "rectangle.3.group"
        case .list: "list.bullet"
        }
    }

    var title: String {
        switch self {
        case .grid: String(localized: "Grid")
        case .canvas: String(localized: "Canvas")
        case .list: String(localized: "List")
        }
    }

    static let selectable: [ViewMode] = [.grid, .list]
}

enum SortField: String, CaseIterable, Identifiable {
    case dateAdded
    case name
    case size
    case rating

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dateAdded: String(localized: "Date Added")
        case .name: String(localized: "Name")
        case .size: String(localized: "File Size")
        case .rating: String(localized: "Rating")
        }
    }
}

enum KindFilter: String, CaseIterable, Identifiable {
    case all
    case images
    case videos
    case links

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: String(localized: "All")
        case .images: String(localized: "Images")
        case .videos: String(localized: "Videos")
        case .links: String(localized: "Links")
        }
    }

    var symbol: String {
        switch self {
        case .all: "square.grid.2x2"
        case .images: "photo"
        case .videos: "film"
        case .links: "link"
        }
    }

    func matches(_ asset: Asset) -> Bool {
        if asset.kind == .project || asset.kind == .note || asset.kind == .palette {
            return false
        }
        switch self {
        case .all: return true
        case .images: return asset.kind == .image || asset.kind == .svg
        case .videos: return asset.kind == .video
        case .links: return asset.kind == .link
        }
    }
}

enum OrientationFilter: String, CaseIterable, Identifiable {
    case all
    case landscape
    case portrait
    case square

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: String(localized: "All Shapes")
        case .landscape: String(localized: "Landscape")
        case .portrait: String(localized: "Portrait")
        case .square: String(localized: "Square")
        }
    }

    var symbol: String {
        switch self {
        case .all: "aspectratio"
        case .landscape: "rectangle"
        case .portrait: "rectangle.portrait"
        case .square: "square"
        }
    }

    func matches(_ asset: Asset) -> Bool {
        guard self != .all else { return true }
        guard asset.pixelWidth > 0, asset.pixelHeight > 0 else { return false }
        let ratio = Double(asset.pixelWidth) / Double(asset.pixelHeight)
        switch self {
        case .all: return true
        case .landscape: return ratio > 1.15
        case .portrait: return ratio < 0.87
        case .square: return ratio >= 0.87 && ratio <= 1.15
        }
    }
}

/// UI state for the window. Content lives in SwiftData, not here.
@MainActor
@Observable
final class AppState {
    private let defaults = UserDefaults.standard

    var selection: LibrarySelection = .allItems {
        didSet {
            guard selection != oldValue else { return }
            if hasActiveFilters {
                clearAllFilters()
            }
            if oldValue == .inspirationSites && hasActiveSiteFilters {
                clearSiteFilters()
            }
            if !searchText.isEmpty {
                searchText = ""
            }
            selectedAssetIDs.removeAll()
            if selection != .inspirationSites {
                selectedSiteID = nil
            }
        }
    }
    var organizeTab: OrganizeTab = .uncategorized {
        didSet {
            guard organizeTab != oldValue else { return }
            if hasActiveFilters {
                clearAllFilters()
            }
            selectedAssetIDs.removeAll()
        }
    }
    var columnVisibility: NavigationSplitViewVisibility = .all
    var searchText: String = ""
    var selectedAssetIDs: Set<UUID> = []
    var selectedSiteID: UUID? = nil

    // Eagle-style multi-dimensional filter bar state
    var isFilterBarPresented: Bool = false
    var kindFilter: KindFilter = .all
    var orientationFilter: OrientationFilter = .all
    var formatFilter: String? = nil
    var platformFilter: String? = nil
    var colorFilter: String? = nil
    var tagFilter: String? = nil
    var minRatingFilter: Int = 0

    // Dedicated Inspiration Sites sort & filter state (newest-first by default)
    var siteSortField: SortField = .dateAdded
    var siteSortAscending: Bool = false
    var siteMinRatingFilter: Int = 0
    var siteTagFilter: String? = nil
    var isConfirmingSiteDelete: Bool = false

    var hasActiveSiteFilters: Bool {
        activeSiteFilterCount > 0
    }

    var activeSiteFilterCount: Int {
        var count = 0
        if siteMinRatingFilter > 0 { count += 1 }
        if siteTagFilter != nil { count += 1 }
        return count
    }

    func clearSiteFilters() {
        siteMinRatingFilter = 0
        siteTagFilter = nil
    }

    var hasActiveFilters: Bool {
        activeFilterCount > 0
    }

    var activeFilterCount: Int {
        var count = 0
        if kindFilter != .all { count += 1 }
        if orientationFilter != .all { count += 1 }
        if formatFilter != nil { count += 1 }
        if platformFilter != nil { count += 1 }
        if colorFilter != nil { count += 1 }
        if tagFilter != nil { count += 1 }
        if minRatingFilter > 0 { count += 1 }
        return count
    }

    func clearAllFilters() {
        kindFilter = .all
        orientationFilter = .all
        formatFilter = nil
        platformFilter = nil
        colorFilter = nil
        tagFilter = nil
        minRatingFilter = 0
    }

    var renamingCategoryID: UUID?
    var iconPickerCategoryID: UUID?
    var quickLookURL: URL?
    var expandedAssetID: UUID?

    enum FilePickerRequest {
        case files
    }

    var filePickerRequest: FilePickerRequest?
    var isPresentingWelcome: Bool = false
    var isPresentingExtensionOnboarding: Bool = false
    var isPresentingAddLink: Bool = false
    var isPresentingAddSite: Bool = false
    var isPresentingEagleImport: Bool = false
    var isPresentingQuickClassify: Bool = false
    var isPresentingSmartFolderEditor: Bool = false
    var editingSmartFolderID: UUID? = nil
    var isConfirmingRemoval: Bool = false
    var isConfirmingPermanentDelete: Bool = false
    var isConfirmingEmptyTrash: Bool = false
    var importError: String?
    var newCategoryRequested: Bool = false
    var captureScreenshotRequested: Bool = false
    var pasteRequested: Bool = false
    var copyRequested: Bool = false
    var selectAllRequested: Bool = false

    /// Transient HUD pill shown at the bottom of the window.
    var toastMessage: String?
    private var toastDismissTask: Task<Void, Never>?

    func showToast(_ message: String) {
        toastMessage = message
        toastDismissTask?.cancel()
        toastDismissTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.5))
            if !Task.isCancelled {
                toastMessage = nil
            }
        }
    }

    // MARK: Persisted preferences

    var viewMode: ViewMode {
        didSet { defaults.set(viewMode.rawValue, forKey: Keys.viewMode) }
    }

    var sortField: SortField {
        didSet { defaults.set(sortField.rawValue, forKey: Keys.sortField) }
    }

    var sortAscending: Bool {
        didSet { defaults.set(sortAscending, forKey: Keys.sortAscending) }
    }

    var inspectorPresented: Bool {
        didSet { defaults.set(inspectorPresented, forKey: Keys.inspector) }
    }

    var gridSize: Double {
        didSet {
            gridSizeSaveTask?.cancel()
            let pending = gridSize
            gridSizeSaveTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
                self?.defaults.set(pending, forKey: Keys.gridSize)
            }
        }
    }
    private var gridSizeSaveTask: Task<Void, Never>?

    var expandedCategoryIDs: Set<UUID> {
        didSet {
            let raw = expandedCategoryIDs.map(\.uuidString)
            defaults.set(raw, forKey: Keys.expandedCategories)
        }
    }

    var recentTags: [String] {
        didSet {
            defaults.set(recentTags, forKey: Keys.recentTags)
        }
    }

    func recordRecentTag(_ tag: String) {
        let trimmed = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var updated = recentTags.filter { $0.caseInsensitiveCompare(trimmed) != .orderedSame }
        updated.insert(trimmed, at: 0)
        recentTags = Array(updated.prefix(12))
    }

    private enum Keys {
        static let viewMode = "viewMode"
        static let sortField = "sortField"
        static let sortAscending = "sortAscending"
        static let inspector = "inspectorPresented"
        static let gridSize = "gridSize"
        static let expandedCategories = "expandedCategoryIDs"
        static let recentTags = "recentTagNames"
    }

    init() {
        let storedMode = ViewMode(rawValue: defaults.string(forKey: Keys.viewMode) ?? "") ?? .grid
        viewMode = ViewMode.selectable.contains(storedMode) ? storedMode : .grid
        sortField = SortField(rawValue: defaults.string(forKey: Keys.sortField) ?? "") ?? .dateAdded
        sortAscending = defaults.object(forKey: Keys.sortAscending) as? Bool ?? false
        inspectorPresented = defaults.bool(forKey: Keys.inspector)
        gridSize = defaults.object(forKey: Keys.gridSize) as? Double ?? 148
        let savedIDs = defaults.stringArray(forKey: Keys.expandedCategories) ?? []
        expandedCategoryIDs = Set(savedIDs.compactMap(UUID.init(uuidString:)))
        recentTags = defaults.stringArray(forKey: Keys.recentTags) ?? []
    }

    // MARK: Actions

    func requestImport() { filePickerRequest = .files }

    func zoomGridIn() {
        gridSize = min(240, gridSize + 20)
    }

    func zoomGridOut() {
        gridSize = max(96, gridSize - 20)
    }

    func toggleExpanded(_ categoryID: UUID) {
        if expandedCategoryIDs.contains(categoryID) {
            expandedCategoryIDs.remove(categoryID)
        } else {
            expandedCategoryIDs.insert(categoryID)
        }
    }

    func title(for category: ShelfCategory?, smartFolder: SmartFolder? = nil) -> String {
        switch selection {
        case .allItems: String(localized: "All Items")
        case .organize: String(localized: "Organize")
        case .recent: String(localized: "Recent")
        case .trash: String(localized: "Trash")
        case .inspirationSites: String(localized: "Inspiration Sites")
        case .smartFolder: smartFolder?.name ?? String(localized: "Smart Folder")
        case .category: category?.name ?? String(localized: "Collection")
        }
    }

    /// Applies Eagle-style multi-dimensional filters, search, and sorting.
    func arrange(_ assets: [Asset]) -> [Asset] {
        let filtered = assets.filter { asset in
            guard kindFilter.matches(asset) else { return false }
            guard orientationFilter.matches(asset) else { return false }
            if let fmt = formatFilter {
                let ext = asset.fileExtension.lowercased()
                let target = fmt.lowercased()
                let match = (ext == target) || (target == "jpg" && ext == "jpeg") || (target == "jpeg" && ext == "jpg")
                if !match { return false }
            }
            if let plat = platformFilter {
                let target = plat.lowercased()
                let p = asset.platform.lowercased()
                let src = (asset.sourceName ?? "").lowercased()
                let dom = (asset.linkDomain ?? "").lowercased()
                if !p.contains(target) && !src.contains(target) && !dom.contains(target) {
                    return false
                }
            }
            if minRatingFilter > 0, asset.rating < minRatingFilter { return false }
            if let tag = tagFilter, !asset.tags.contains(where: { $0.caseInsensitiveCompare(tag) == .orderedSame }) {
                return false
            }
            if let hex = colorFilter, !searchEngine.matches(asset, query: hex) {
                return false
            }
            return matchesSearch(asset)
        }

        let sorted = filtered.sorted { lhs, rhs in
            switch sortField {
            case .dateAdded: return lhs.addedAt < rhs.addedAt
            case .name: return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
            case .size: return lhs.fileSize < rhs.fileSize
            case .rating:
                if lhs.rating != rhs.rating { return lhs.rating < rhs.rating }
                return lhs.addedAt < rhs.addedAt
            }
        }

        return sortAscending ? sorted : sorted.reversed()
    }

    /// Single source of truth for the ordered visible assets of the current sidebar view,
    /// shared by `LibraryContentView`, `LightboxView` navigation, and `Select All (⌘A)`.
    func visibleAssets(
        from allAssets: [Asset],
        categories: [ShelfCategory],
        smartFolders: [SmartFolder]
    ) -> [Asset] {
        let isSearching = !searchText.trimmingCharacters(in: .whitespaces).isEmpty

        if case .trash = selection {
            let trashed = allAssets.filter(\.isTrashed)
            return arrange(trashed).sorted {
                ($0.trashedAt ?? $0.addedAt) > ($1.trashedAt ?? $1.addedAt)
            }
        }

        let active = allAssets.filter { !$0.isTrashed }

        if case .recent = selection {
            return active
                .filter { kindFilter.matches($0) }
                .sorted { $0.addedAt > $1.addedAt }
        }

        let scoped: [Asset]
        if isSearching {
            scoped = active
        } else {
            switch selection {
            case .allItems, .recent, .inspirationSites:
                scoped = active
            case .organize:
                switch organizeTab {
                case .uncategorized:
                    scoped = active.filter(\.isUncategorized)
                case .untagged:
                    scoped = active.filter { $0.tags.isEmpty }
                case .tags:
                    scoped = active
                }
            case .trash:
                scoped = allAssets.filter(\.isTrashed)
            case .smartFolder(let id):
                if let folder = smartFolders.first(where: { $0.id == id }) {
                    scoped = active.filter { folder.matches($0, engine: searchEngine) }
                } else {
                    scoped = []
                }
            case .category(let id):
                if let cat = categories.first(where: { $0.id == id }) {
                    let ids = cat.selfAndDescendantIDs()
                    scoped = active.filter { $0.belongsToAny(ids) }
                } else {
                    scoped = []
                }
            }
        }

        return arrange(scoped)
    }

    private let searchEngine = AssetSearchEngine()

    private func matchesSearch(_ asset: Asset) -> Bool {
        searchEngine.matches(asset, query: searchText)
    }
}
