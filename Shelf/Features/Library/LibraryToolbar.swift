import SwiftUI
import ShelfUI

/// Unified Apple Liquid Glass window toolbar.
/// Uses the EXACT same view hierarchy and control types across Inspiration Sites,
/// All Items, Organize, Recent, Smart Folders, Trash, and Collections so macOS
/// Liquid Glass renders pixel-identical pill clustering on every screen.
struct LibraryToolbar: ToolbarContent {
    @Environment(AppState.self) private var app

    var body: some ToolbarContent {
        @Bindable var app = app

        let showsLibraryControls = !(app.selection == .organize && app.organizeTab == .tags)
        let addHelpText = String(localized: "Add files, screenshots, or websites")
        let isSites = app.selection == .inspirationSites
        let filterActive = isSites
            ? (app.isFilterBarPresented || app.hasActiveSiteFilters)
            : (app.isFilterBarPresented || app.hasActiveFilters)

        if showsLibraryControls {
            ToolbarItemGroup {
                Button {
                    app.isFilterBarPresented.toggle()
                } label: {
                    Label(
                        "Filter",
                        systemImage: filterActive
                            ? "line.3.horizontal.decrease.circle.fill"
                            : "line.3.horizontal.decrease.circle"
                    )
                    .foregroundStyle(filterActive ? Color.shelfAccent : Color.secondary)
                }
                .help("Show or hide filter bar")

                Menu {
                    if isSites {
                        Picker("Sort By", selection: $app.siteSortField) {
                            Text(SortField.dateAdded.title).tag(SortField.dateAdded)
                            Text(SortField.name.title).tag(SortField.name)
                            Text(SortField.rating.title).tag(SortField.rating)
                        }
                        .pickerStyle(.inline)

                        Divider()

                        Picker("Order", selection: $app.siteSortAscending) {
                            Text("Ascending").tag(true)
                            Text("Descending").tag(false)
                        }
                        .pickerStyle(.inline)
                    } else {
                        Picker("Sort By", selection: $app.sortField) {
                            ForEach(SortField.allCases) { field in
                                Text(field.title).tag(field)
                            }
                        }
                        .pickerStyle(.inline)

                        Divider()

                        Picker("Order", selection: $app.sortAscending) {
                            Text("Ascending").tag(true)
                            Text("Descending").tag(false)
                        }
                        .pickerStyle(.inline)
                    }
                } label: {
                    Label("Sort", systemImage: "arrow.up.arrow.down")
                        .foregroundStyle(.secondary)
                }
                .tint(Color.secondary)
                .help("Sort items")

                if app.viewMode != .list {
                    Slider(value: $app.gridSize, in: 96...240)
                        .frame(width: 90)
                        .help("Preview size (⌘+ / ⌘−)")
                }
            }

            ToolbarSpacer(.fixed)

            ToolbarItem {
                Button {
                    app.newCategoryRequested = true
                } label: {
                    Label("New Collection", systemImage: "folder.badge.plus")
                }
                .help("New collection")
            }

            ToolbarSpacer(.fixed)

            ToolbarItemGroup {
                Menu {
                    if isSites {
                        Button("Add Site...") { app.isPresentingAddSite = true }
                        Divider()
                    }
                    Button("Add Files...") { app.requestImport() }
                    Button("Capture Screenshot...") { app.captureScreenshotRequested = true }
                    if !isSites {
                        Button("Add Site...") { app.isPresentingAddSite = true }
                    }
                    Button("Add Link...") { app.isPresentingAddLink = true }
                    Divider()
                    Button("Import External Library...") { app.isPresentingEagleImport = true }
                } label: {
                    Label("Add", systemImage: "plus")
                }
                .help(addHelpText)
            }

            ToolbarSpacer(.flexible)

            ToolbarItem {
                SearchField(text: $app.searchText, prompt: String(localized: "Search"), bare: true)
                    .frame(width: 190)
                    .padding(.horizontal, Spacing.s)
            }

            ToolbarSpacer(.fixed)

            ToolbarItem {
                Button {
                    app.inspectorPresented.toggle()
                } label: {
                    Label("Inspector", systemImage: "sidebar.trailing")
                }
                .help("Show or hide the inspector (I)")
            }
        }
    }
}
