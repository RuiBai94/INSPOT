import AppKit
import InspoCore
import SwiftData
import SwiftUI
import ShelfUI

/// The window shell. The sidebar and toolbar get their glass from the system, so
/// nothing here applies a glass effect of its own. Stacking would break it.
///
/// The modifier chain is split into layers because one flat chain of this size is
/// beyond what the type checker will resolve in reasonable time.
struct RootView: View {
    @Environment(AppState.self) private var app
    @Environment(\.modelContext) private var context
    @AppStorage(AppAppearance.storageKey) private var appearanceRaw = AppAppearance.system.rawValue

    @Query private var assets: [Asset]
    @Query(sort: \ShelfCategory.createdAt) private var categories: [ShelfCategory]
    @Query(sort: \SmartFolder.createdAt) private var smartFolders: [SmartFolder]
    @Query private var inspirationSites: [InspirationSite]

    private var selectedSite: InspirationSite? {
        guard app.selection == .inspirationSites, let id = app.selectedSiteID else { return nil }
        return inspirationSites.first { $0.id == id }
    }

    /// Backfill runs when previews turn on, so this tracks the edge, not the level.
    @State private var linkPreviewsWereEnabled = LinkPreviewService.isEnabled

    private var appearance: AppAppearance {
        AppAppearance(rawValue: appearanceRaw) ?? .system
    }

    private var actions: LibraryActions { LibraryActions(context: context, app: app) }

    private var selectedAssets: [Asset] {
        assets.filter { app.selectedAssetIDs.contains($0.id) }
    }

    /// True whenever the user is typing in ANY text field, search bar, note editor,
    /// inline rename field, Chinese/Japanese/Korean IME composition, sheet, or popover.
    /// Guarantees single-key shortcuts (Space, I, F, 1–5, Delete) NEVER hijack text input.
    private func isEditingTextInput() -> Bool {
        guard let window = NSApp.keyWindow else { return false }
        if window.attachedSheet != nil { return true }
        // Ignore bare keys when a popover or auxiliary panel is the key window.
        if window.className.contains("Popover") || window is NSPanel {
            return true
        }
        guard let responder = window.firstResponder else { return false }
        if responder is NSText || responder is NSTextView || responder is NSTextField || responder is NSSearchField {
            return true
        }
        if let client = responder as? NSTextInputClient, client.hasMarkedText() {
            return true
        }
        return false
    }

    /// New items land in the category being viewed, otherwise unfiled.
    private var importDestination: ShelfCategory? {
        guard case .category(let id) = app.selection else { return nil }
        return categories.first { $0.id == id }
    }

    var body: some View {
        presenting
            .preferredColorScheme(appearance.colorScheme)
            .onAppear { appearance.applyToApplication() }
            .onChange(of: appearanceRaw) { _, _ in
                appearance.applyToApplication()
            }
    }

    // MARK: Shell

    private var shell: some View {
        @Bindable var app = app

        return NavigationSplitView(columnVisibility: $app.columnVisibility) {
            LibrarySidebar()
                .navigationSplitViewColumnWidth(min: 220, ideal: 250, max: 320)
        } detail: {
            WebDropContainer(targetCategoryID: importDestination?.id) {
                LibraryContentView()
            }
        }
        .inspector(isPresented: $app.inspectorPresented) {
            InspectorPane()
                .inspectorColumnWidth(min: 260, ideal: 300, max: 380)
        }
        .toolbar {
            LibraryToolbar()
        }
        .shelfAnimation(Motion.smooth, value: app.inspectorPresented)
        .focusedSceneValue(\.libraryActions, actions)
    }

    // MARK: Keyboard

    private var interacting: some View {
        @Bindable var app = app

        return shell
            .overlay {
                if let id = app.expandedAssetID,
                   let asset = assets.first(where: { $0.id == id }) {
                    let ordered = app.visibleAssets(from: assets, categories: categories, smartFolders: smartFolders)
                    let lightboxPool = ordered.contains(where: { $0.id == asset.id }) ? ordered : [asset]
                    LightboxView(
                        asset: asset,
                        assets: lightboxPool,
                        onNavigate: { nextID in
                            app.expandedAssetID = nextID
                            app.selectedAssetIDs = [nextID]
                        },
                        onClose: { app.expandedAssetID = nil }
                    )
                    .transition(.opacity)
                }
            }
            .overlay(alignment: .bottom) {
                if let toast = app.toastMessage {
                    Text(toast)
                        .font(.callout.weight(.medium))
                        .padding(.horizontal, Spacing.l)
                        .padding(.vertical, Spacing.s)
                        .glassEffect(.regular, in: .capsule)
                        .shelfShadow(lifted: true)
                        .padding(.bottom, 58)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .shelfAnimation(Motion.snappy, value: app.toastMessage)
            .shelfAnimation(Motion.snappy, value: app.expandedAssetID)
            .onKeyPress(.escape) {
                if app.expandedAssetID != nil {
                    app.expandedAssetID = nil
                    return .handled
                }
                // Let active inline rename field handle Escape so it cancels & reverts cleanly.
                if app.renamingCategoryID != nil {
                    return .ignored
                }
                // Pressing Esc while focused in search/text resigns focus cleanly.
                if let window = NSApp.keyWindow, window.firstResponder is NSText {
                    window.makeFirstResponder(nil)
                    return .handled
                }
                if app.selectedAssetIDs.count > 1 {
                    app.selectedAssetIDs.removeAll()
                    return .handled
                }
                return .ignored
            }
            .onKeyPress(.space) {
                // CRITICAL: Never intercept Space while typing or confirming Chinese/CJK IME candidates!
                guard !isEditingTextInput() else { return .ignored }
                if app.selection == .inspirationSites {
                    if let url = selectedSite?.url {
                        NSWorkspace.shared.open(url)
                        return .handled
                    }
                    return .ignored
                }
                if app.expandedAssetID != nil {
                    if let current = assets.first(where: { $0.id == app.expandedAssetID }), current.kind == .video {
                        return .ignored
                    }
                    app.expandedAssetID = nil
                    return .handled
                }
                guard let first = selectedAssets.first else { return .ignored }
                if first.isLink {
                    actions.quickLook(first)
                } else {
                    app.expandedAssetID = first.id
                }
                return .handled
            }
            .onKeyPress(.delete) {
                guard !isEditingTextInput() else { return .ignored }
                if app.selection == .inspirationSites {
                    guard let site = selectedSite else { return .ignored }
                    app.selectedSiteID = nil
                    site.trashedAt = Date()
                    try? context.save()
                    app.showToast(String(localized: "Moved to Trash"))
                    return .handled
                }
                guard !selectedAssets.isEmpty else { return .ignored }
                if app.selection == .trash {
                    app.isConfirmingPermanentDelete = true
                } else {
                    actions.moveToTrash(selectedAssets)
                }
                return .handled
            }
            .onKeyPress(characters: CharacterSet(charactersIn: "012345fFiI")) { press in
                guard !isEditingTextInput(), press.modifiers.isEmpty else { return .ignored }
                let ch = press.characters.lowercased()
                if ch == "i" {
                    app.inspectorPresented.toggle()
                    return .handled
                }
                if app.selection == .inspirationSites {
                    if let site = selectedSite, let digit = Int(ch) {
                        site.rating = max(0, min(5, digit))
                        try? context.save()
                        return .handled
                    }
                    return .ignored
                }
                guard !selectedAssets.isEmpty, app.selection != .trash else { return .ignored }
                if ch == "f" {
                    app.isPresentingQuickClassify = true
                    return .handled
                }
                if let digit = Int(ch) {
                    actions.setRating(selectedAssets, rating: digit)
                    return .handled
                }
                return .ignored
            }
            .confirmationDialog(String(localized: "Remove this website from Inspiration Sites?"), isPresented: $app.isConfirmingSiteDelete) {
                Button("Delete", role: .destructive) {
                    if let site = selectedSite {
                        app.selectedSiteID = nil
                        SiteSnapshotService.shared.removeSnapshot(for: site.id)
                        context.delete(site)
                        try? context.save()
                    }
                }
                Button("Cancel", role: .cancel) {}
            }
            .confirmationDialog(removalTitle, isPresented: $app.isConfirmingRemoval) {
                Button("Move to Trash", role: .destructive) {
                    actions.moveToTrash(selectedAssets)
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Items will be moved to Trash and can be restored anytime.")
            }
            .confirmationDialog(permanentDeleteTitle, isPresented: $app.isConfirmingPermanentDelete) {
                Button("Delete Permanently", role: .destructive) {
                    actions.permanentlyDelete(selectedAssets)
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("This cannot be undone. Files will be moved to the macOS Trash.")
            }
            .confirmationDialog(String(localized: "Empty Trash?"), isPresented: $app.isConfirmingEmptyTrash) {
                Button("Empty Trash", role: .destructive) {
                    actions.emptyTrash()
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("All items in Trash will be permanently deleted.")
            }
    }

    // MARK: Sheets, import, lifecycle

    private var presenting: some View {
        @Bindable var app = app

        return interacting
            .sheet(isPresented: $app.isPresentingWelcome) {
                WelcomeSheet(actions: actions)
            }
            .sheet(isPresented: $app.isPresentingExtensionOnboarding) {
                ExtensionOnboardingSheet()
            }
            .sheet(isPresented: $app.isPresentingAddLink) {
                AddLinkSheet(actions: actions, defaultCategory: importDestination)
            }
            .sheet(isPresented: $app.isPresentingEagleImport) {
                EagleImportSheet()
            }
            .sheet(isPresented: $app.isPresentingQuickClassify) {
                QuickClassifySheet(assets: selectedAssets, actions: actions)
            }
            .sheet(isPresented: $app.isPresentingSmartFolderEditor, onDismiss: {
                app.editingSmartFolderID = nil
            }) {
                let existing = app.editingSmartFolderID.flatMap { id in
                    smartFolders.first { $0.id == id }
                }
                SmartFolderEditorSheet(existing: existing, allAssets: assets)
            }
            .onChange(of: app.captureScreenshotRequested) { _, requested in
                guard requested else { return }
                app.captureScreenshotRequested = false
                ScreenshotCollector.captureRegion(into: importDestination, actions: actions, app: app)
            }
            .onChange(of: app.pasteRequested) { _, requested in
                guard requested else { return }
                app.pasteRequested = false
                handlePasteCommand()
            }
            .onChange(of: app.copyRequested) { _, requested in
                guard requested else { return }
                app.copyRequested = false
                if NSApp.keyWindow?.firstResponder is NSTextView {
                    NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: nil)
                } else if let first = selectedAssets.first {
                    actions.copy(first)
                    app.showToast(String(localized: "Copied"))
                }
            }
            .onChange(of: app.selectAllRequested) { _, requested in
                guard requested else { return }
                app.selectAllRequested = false
                if NSApp.keyWindow?.firstResponder is NSTextView {
                    NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil)
                } else {
                    let visible = app.visibleAssets(from: assets, categories: categories, smartFolders: smartFolders)
                    app.selectedAssetIDs = Set(visible.map(\.id))
                }
            }
            .sheet(
                isPresented: Binding(
                    get: { app.iconPickerCategoryID != nil },
                    set: { if !$0 { app.iconPickerCategoryID = nil } }
                )
            ) {
                if let id = app.iconPickerCategoryID,
                   let category = categories.first(where: { $0.id == id }) {
                    SymbolPickerSheet(category: category, actions: actions)
                }
            }
            .task {
                // The welcome flow shows once, then lives in Help.
                let defaults = UserDefaults.standard
                if !defaults.bool(forKey: "didShowWelcome") {
                    defaults.set(true, forKey: "didShowWelcome")
                    app.isPresentingWelcome = true
                }

                actions.seedDefaultCategoriesIfNeeded()
                selectFirstAssetIfNeeded()

                // The backfills can wait. Launch belongs to first paint and the
                // first wave of thumbnails; network and Vision run afterwards,
                // below UI priority, so they never make the window stutter.
                let actions = self.actions
                Task(priority: .utility) {
                    try? await Task.sleep(for: .seconds(2))
                    await actions.backfillLinkPreviews()
                    await actions.backfillVisionLabels()
                }
            }
            .onChange(of: assets.count) { _, _ in
                selectFirstAssetIfNeeded()
            }
            .onOpenURL { url in
                CaptureService.shared.handleURLScheme(url)
            }
            // UserDefaults is the only channel between the Settings scene and this
            // window, so the toggle flipping on is observed here and art fetches
            // right away instead of waiting for the next launch.
            .onReceive(NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)) { _ in
                let enabled = LinkPreviewService.isEnabled
                guard enabled != linkPreviewsWereEnabled else { return }
                linkPreviewsWereEnabled = enabled
                guard enabled else { return }
                Task { await actions.backfillLinkPreviews() }
            }
            .fileImporter(
                isPresented: Binding(
                    get: { app.filePickerRequest != nil },
                    set: { if !$0 { app.filePickerRequest = nil } }
                ),
                allowedContentTypes: ItemKind.fileBacked.flatMap(\.contentTypes),
                allowsMultipleSelection: true
            ) { result in
                handleImport(result)
            }
            .alert(
                "Import Failed",
                isPresented: Binding(
                    get: { app.importError != nil },
                    set: { if !$0 { app.importError = nil } }
                )
            ) {
                Button("OK", role: .cancel) { app.importError = nil }
            } message: {
                Text(app.importError ?? "")
            }
    }

    // MARK: Helpers

    private var removalTitle: String {
        selectedAssets.count == 1
            ? String(localized: "Move this item to Trash?")
            : String(localized: "Move \(selectedAssets.count) items to Trash?")
    }

    private var permanentDeleteTitle: String {
        selectedAssets.count == 1
            ? String(localized: "Permanently delete this item?")
            : String(localized: "Permanently delete \(selectedAssets.count) items?")
    }

    /// Opens on something rather than an empty inspector. Only fills a genuinely
    /// empty selection, so it never fights the user.
    private func selectFirstAssetIfNeeded() {
        guard app.selectedAssetIDs.isEmpty,
              let first = assets.filter({ !$0.isTrashed }).max(by: { $0.addedAt < $1.addedAt })
        else { return }

        app.selectedAssetIDs = [first.id]
    }

    @MainActor
    private func handleImport(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            Task { _ = await actions.importFiles(urls, into: importDestination) }
        case .failure(let error):
            app.importError = error.localizedDescription
        }
    }

    @MainActor
    private func handlePasteCommand() {
        // If the user is typing inside a text field, forward standard Paste there instead.
        if NSApp.keyWindow?.firstResponder is NSTextView {
            NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: nil)
            return
        }

        let pb = NSPasteboard.general
        let destination = importDestination

        // 1. File URLs
        if let fileURLs = pb.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL], !fileURLs.isEmpty {
            Task {
                let created = await actions.importFiles(fileURLs, into: destination)
                if !created.isEmpty {
                    app.showToast("Imported \(created.count) item(s)")
                }
            }
            return
        }

        // 2. Raw image data (PNG / TIFF)
        if let pngData = pb.data(forType: .png) ?? pngFromPasteboardTIFF(pb) {
            Task {
                let tempURL = FileManager.default.temporaryDirectory.appending(path: "Paste-\(UUID().uuidString).png")
                do {
                    try pngData.write(to: tempURL, options: .atomic)
                    let stamp = Date().formatted(.dateTime.year().month().day().hour().minute().second())
                    let ingested = try LibraryStorage.ingest(tempURL, mode: .move, preferredName: "Pasted Image \(stamp)")
                    if let asset = await actions.importIngestedFile(ingested, into: destination) {
                        app.selectedAssetIDs = [asset.id]
                        app.showToast("Pasted image into library")
                    }
                } catch {
                    app.importError = error.localizedDescription
                }
            }
            return
        }

        // 3. String / URL on pasteboard
        if let raw = pb.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
           let url = URL(string: raw),
           let scheme = url.scheme?.lowercased(),
           (scheme == "http" || scheme == "https"),
           url.host() != nil {
            if MediaSite.isLikelyImageURL(url) {
                Task {
                    await actions.addFromWeb(imageURL: url, pageURL: nil, title: nil)
                    app.showToast("Collected image")
                }
            } else {
                Task {
                    await actions.addLink(url.absoluteString, title: nil, into: destination)
                    app.showToast("Saved link")
                }
            }
        }
    }

    private func pngFromPasteboardTIFF(_ pb: NSPasteboard) -> Data? {
        guard let tiff = pb.data(forType: .tiff),
              let rep = NSBitmapImageRep(data: tiff)
        else { return nil }
        return rep.representation(using: .png, properties: [:])
    }
}

/// Lets menu commands reach the library actions of the focused window.
private struct LibraryActionsKey: FocusedValueKey {
    typealias Value = LibraryActions
}

extension FocusedValues {
    var libraryActions: LibraryActions? {
        get { self[LibraryActionsKey.self] }
        set { self[LibraryActionsKey.self] = newValue }
    }
}
