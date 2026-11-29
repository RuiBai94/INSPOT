import AppKit
import InspoCore
import SwiftUI
import UniformTypeIdentifiers

/// AppKit-backed drop wrapper supporting files, Chrome HTML image drags, image URLs,
/// video page URLs, file promises, and raw image data, without blocking clicks.
struct WebDropContainer<Content: View>: NSViewRepresentable {
    let targetCategoryID: UUID?
    let acceptsExternalDrops: Bool
    let onTargeted: ((Bool) -> Void)?
    let onAssetIDsDropped: (([UUID]) -> Bool)?
    let content: Content

    init(
        targetCategoryID: UUID? = nil,
        acceptsExternalDrops: Bool = true,
        onTargeted: ((Bool) -> Void)? = nil,
        onAssetIDsDropped: (([UUID]) -> Bool)? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.targetCategoryID = targetCategoryID
        self.acceptsExternalDrops = acceptsExternalDrops
        self.onTargeted = onTargeted
        self.onAssetIDsDropped = onAssetIDsDropped
        self.content = content()
    }

    func makeNSView(context: Context) -> WebDropHostingContainer<Content> {
        let view = WebDropHostingContainer(rootView: content)
        view.targetCategoryID = targetCategoryID
        view.acceptsExternalDrops = acceptsExternalDrops
        view.onTargeted = onTargeted
        view.onAssetIDsDropped = onAssetIDsDropped
        return view
    }

    func updateNSView(_ nsView: WebDropHostingContainer<Content>, context: Context) {
        nsView.targetCategoryID = targetCategoryID
        nsView.acceptsExternalDrops = acceptsExternalDrops
        nsView.onTargeted = onTargeted
        nsView.onAssetIDsDropped = onAssetIDsDropped
        nsView.update(rootView: content)
    }
}

private let webDropPromiseQueue: OperationQueue = {
    let q = OperationQueue()
    q.qualityOfService = .userInitiated
    return q
}()

final class WebDropHostingContainer<Content: View>: NSView {
    private let hostingView: NSHostingView<Content>
    var targetCategoryID: UUID?
    var acceptsExternalDrops: Bool = true
    var onTargeted: ((Bool) -> Void)?
    var onAssetIDsDropped: (([UUID]) -> Bool)?

    init(rootView: Content) {
        self.hostingView = NSHostingView(rootView: rootView)
        self.hostingView.sizingOptions = []
        super.init(frame: .zero)

        hostingView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(hostingView)
        NSLayoutConstraint.activate([
            hostingView.leadingAnchor.constraint(equalTo: leadingAnchor),
            hostingView.trailingAnchor.constraint(equalTo: trailingAnchor),
            hostingView.topAnchor.constraint(equalTo: topAnchor),
            hostingView.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])

        var types: [NSPasteboard.PasteboardType] = [
            AssetDragHelper.internalPasteboardType,
            .fileURL,
            .URL,
            .html,
            .tiff,
            .png,
            .string
        ]
        types.append(contentsOf: NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) })
        registerForDraggedTypes(types)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func update(rootView: Content) {
        hostingView.rootView = rootView
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let isInternal = AssetDragHelper.isInternalDrag(sender.draggingPasteboard)
        if onAssetIDsDropped == nil && isInternal {
            return []
        }
        if !acceptsExternalDrops && !isInternal {
            return []
        }
        onTargeted?(true)
        return .copy
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let isInternal = AssetDragHelper.isInternalDrag(sender.draggingPasteboard)
        if onAssetIDsDropped == nil && isInternal {
            return []
        }
        if !acceptsExternalDrops && !isInternal {
            return []
        }
        return .copy
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        onTargeted?(false)
    }

    override func concludeDragOperation(_ sender: (any NSDraggingInfo)?) {
        onTargeted?(false)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        onTargeted?(false)
        let pb = sender.draggingPasteboard

        logDropTypesIfDebug(pb)

        // Internal asset drag onto a sidebar collection / Trash row.
        let internalIDs = AssetDragHelper.extractInternalAssetIDs(from: pb)
        if !internalIDs.isEmpty {
            if let onAssetIDsDropped {
                return onAssetIDsDropped(internalIDs)
            }
            // Dropped back onto the main content area: do NOT re-import as a duplicate.
            return false
        }
        if AssetDragHelper.isInternalDrag(pb) {
            return false
        }
        guard acceptsExternalDrops else { return false }

        let snapshot = buildSnapshot(from: pb)
        let actions = WebDropResolver.resolve(snapshot)
        guard !actions.isEmpty else { return false }

        let destinationID = targetCategoryID

        for action in actions {
            switch action {
            case .importFiles(let urls):
                Task { @MainActor in
                    let category = CaptureService.shared.category(for: destinationID)
                    let libActions = LibraryActions(
                        context: Store.container.mainContext,
                        app: CaptureService.shared.appState ?? AppState()
                    )
                    let created = await libActions.importFiles(urls, into: category)
                    if !created.isEmpty {
                        CaptureService.shared.showToast("Imported \(created.count) item(s)")
                    }
                }
            case .collectImage(let url, let srcset, let alt, let linkURL):
                Task { @MainActor in
                    _ = await CaptureService.shared.collectImage(
                        imageURL: url,
                        srcset: srcset,
                        alt: alt,
                        pageURL: snapshot.webURL,
                        linkURL: linkURL,
                        title: snapshot.pageTitle,
                        collectionID: destinationID
                    )
                }
            case .receiveFilePromises:
                receiveFilePromises(from: pb, destinationID: destinationID)
            case .importImageData:
                if let pngData = pb.data(forType: .png) ?? tiffToPNG(pb.data(forType: .tiff)) {
                    Task { @MainActor in
                        let tempURL = FileManager.default.temporaryDirectory
                            .appending(path: "Drop-\(UUID().uuidString).png")
                        if (try? pngData.write(to: tempURL, options: .atomic)) != nil,
                           let ingested = try? LibraryStorage.ingest(tempURL, mode: .move, preferredName: "Dropped Image") {
                            let category = CaptureService.shared.category(for: destinationID)
                            let libActions = LibraryActions(
                                context: Store.container.mainContext,
                                app: CaptureService.shared.appState ?? AppState()
                            )
                            _ = await libActions.importIngestedFile(ingested, into: category)
                            CaptureService.shared.showToast("Collected image")
                        }
                    }
                }
            case .addLink(let url):
                Task { @MainActor in
                    let category = CaptureService.shared.category(for: destinationID)
                    let libActions = LibraryActions(
                        context: Store.container.mainContext,
                        app: CaptureService.shared.appState ?? AppState()
                    )
                    await libActions.addLink(url.absoluteString, title: snapshot.pageTitle, into: category)
                    CaptureService.shared.showToast("Saved link")
                }
            }
        }
        return true
    }

    // MARK: - Pasteboard Parsing

    private func buildSnapshot(from pb: NSPasteboard) -> PasteboardSnapshot {
        let fileURLs = (pb.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL]) ?? []

        let html = pb.string(forType: .html)

        var webURL: URL? = nil
        if let urlStr = pb.string(forType: .URL), let parsed = URL(string: urlStr), parsed.scheme != "file" {
            webURL = parsed
        } else if let urls = pb.readObjects(forClasses: [NSURL.self], options: nil) as? [URL] {
            webURL = urls.first(where: { $0.scheme == "http" || $0.scheme == "https" })
        } else if let str = pb.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  let parsed = URL(string: str),
                  (parsed.scheme == "http" || parsed.scheme == "https") {
            webURL = parsed
        }

        let promises = (pb.readObjects(forClasses: [NSFilePromiseReceiver.self], options: nil) as? [NSFilePromiseReceiver]) ?? []
        let hasRawImage = pb.data(forType: .png) != nil || pb.data(forType: .tiff) != nil
        let titleType = NSPasteboard.PasteboardType("public.url-name")
        let pageTitle = pb.string(forType: titleType)

        return PasteboardSnapshot(
            fileURLs: fileURLs,
            html: html,
            webURL: webURL,
            hasFilePromises: !promises.isEmpty,
            hasRawImageData: hasRawImage,
            pageTitle: pageTitle
        )
    }

    private func receiveFilePromises(from pb: NSPasteboard, destinationID: UUID?) {
        guard let receivers = pb.readObjects(
            forClasses: [NSFilePromiseReceiver.self],
            options: nil
        ) as? [NSFilePromiseReceiver], !receivers.isEmpty else { return }

        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "inspo-promises-\(UUID().uuidString)", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        for receiver in receivers {
            receiver.receivePromisedFiles(atDestination: tempDir, options: [:], operationQueue: webDropPromiseQueue) { url, error in
                guard error == nil else { return }
                Task { @MainActor in
                    let category = CaptureService.shared.category(for: destinationID)
                    let libActions = LibraryActions(
                        context: Store.container.mainContext,
                        app: CaptureService.shared.appState ?? AppState()
                    )
                    _ = await libActions.importFiles([url], into: category)
                    try? FileManager.default.removeItem(at: url)
                }
            }
        }
    }

    private func tiffToPNG(_ data: Data?) -> Data? {
        guard let data, let rep = NSBitmapImageRep(data: data) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }

    private func logDropTypesIfDebug(_ pb: NSPasteboard) {
        guard ProcessInfo.processInfo.environment["INSPO_DEBUG"] == "1" else { return }
        let fm = FileManager.default
        try? fm.createDirectory(at: LibraryLocation.logsDirectory, withIntermediateDirectories: true)
        let logURL = LibraryLocation.logsDirectory.appending(path: "drops.log")
        let types = (pb.types ?? []).map(\.rawValue).joined(separator: ", ")
        let line = "[\(ISO8601DateFormatter().string(from: Date()))] types=[\(types)]\n"
        if let data = line.data(using: .utf8) {
            if fm.fileExists(atPath: logURL.path), let fh = try? FileHandle(forWritingTo: logURL) {
                _ = try? fh.seekToEnd()
                try? fh.write(contentsOf: data)
                try? fh.close()
            } else {
                try? data.write(to: logURL)
            }
        }
    }
}
