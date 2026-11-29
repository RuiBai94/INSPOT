import AppKit
import SwiftData
import SwiftUI
import ShelfUI
import UniformTypeIdentifiers

/// Renders either the folder's user-uploaded custom icon image or its SF Symbol.
struct CategoryIconView: View {
    let category: ShelfCategory
    let size: CGFloat
    let tint: Color

    var body: some View {
        if let data = category.customIconData, let image = NSImage(data: data) {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fill)
                .frame(width: size, height: size)
                .clipShape(RoundedRectangle(cornerRadius: max(3, size * 0.22), style: .continuous))
        } else {
            Image(systemName: category.symbolName)
                .font(.system(size: max(11, size - 2), weight: .regular))
                .foregroundStyle(tint)
                .frame(width: size, height: size, alignment: .center)
        }
    }
}

/// Picks either a user-uploaded custom image icon (<= 10 MB) or a built-in SF Symbol for a folder.
struct SymbolPickerSheet: View {
    @Bindable var category: ShelfCategory
    let actions: LibraryActions

    @Environment(\.dismiss) private var dismiss
    @State private var uploadError: String?

    private static let maxIconBytes: Int64 = 10 * 1024 * 1024 // 10 MB

    /// Grouped loosely by what designers actually collect.
    private static let symbols: [String] = [
        "square.stack", "folder", "tray.full", "archivebox", "shippingbox", "cube",
        "photo", "photo.stack", "camera", "film", "paintpalette", "swatchpalette",
        "paintbrush", "pencil.and.ruler", "wand.and.stars", "sparkles",
        "textformat", "character.book.closed", "doc", "doc.text", "book", "bookmark",
        "link", "globe", "safari", "app", "app.badge", "square.grid.2x2",
        "star", "heart", "flame", "bolt", "leaf", "moon", "sun.max",
        "tag", "lightbulb", "briefcase", "graduationcap", "gamecontroller",
        "keyboard", "desktopcomputer", "iphone", "music.note"
    ]

    private let columns = [GridItem(.adaptive(minimum: 44, maximum: 52), spacing: Spacing.s)]

    private var hasCustomIcon: Bool {
        category.customIconData != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.l) {
            Text("Collection Icon")
                .font(.title3.weight(.semibold))

            // Custom Icon Upload Section (<= 10 MB)
            VStack(alignment: .leading, spacing: Spacing.s) {
                Text("Custom Icon")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)

                HStack(spacing: Spacing.m) {
                    ZStack {
                        RoundedRectangle.shelf(Radius.small)
                            .fill(Color.shelfWell)
                        CategoryIconView(
                            category: category,
                            size: 32,
                            tint: category.colorHex.isEmpty ? .primary : (Color(hex: category.colorHex) ?? .primary)
                        )
                    }
                    .frame(width: 48, height: 48)
                    .overlay(
                        RoundedRectangle.shelf(Radius.small)
                            .strokeBorder(hasCustomIcon ? Color.shelfAccent : Color.primary.opacity(0.08), lineWidth: hasCustomIcon ? 1.5 : 1)
                    )

                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: Spacing.s) {
                            Button {
                                pickCustomIcon()
                            } label: {
                                Label("Upload Custom Icon...", systemImage: "photo.badge.plus")
                            }
                            .buttonStyle(.shelfSecondary)
                            .controlSize(.small)

                            if hasCustomIcon {
                                Button("Remove", role: .destructive) {
                                    uploadError = nil
                                    actions.setCustomIcon(category, data: nil)
                                }
                                .buttonStyle(.plain)
                                .font(.caption)
                                .foregroundStyle(.red)
                            }
                        }

                        Text("Supports PNG, JPG, WebP, GIF, etc. (max 10 MB)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 0)
                }

                if let uploadError {
                    Text(uploadError)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }

            Divider()

            // Built-in SF Symbols Section
            VStack(alignment: .leading, spacing: Spacing.s) {
                Text("Built-in Icons")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)

                ScrollView {
                    LazyVGrid(columns: columns, spacing: Spacing.s) {
                        ForEach(Self.symbols, id: \.self) { symbol in
                            symbolCell(symbol)
                        }
                    }
                }
                .frame(height: 220)
            }

            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .buttonStyle(.shelfPrimary)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(Spacing.xl)
        .frame(width: 420)
    }

    private func symbolCell(_ symbol: String) -> some View {
        let isSelected = !hasCustomIcon && category.symbolName == symbol

        return Button {
            uploadError = nil
            actions.setIcon(category, symbol: symbol)
        } label: {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .regular))
                .foregroundStyle(isSelected ? Color.white : .primary)
                .frame(width: 44, height: 44)
                .background(
                    isSelected ? Color.shelfAccent : Color.shelfWell,
                    in: .shelf(Radius.small)
                )
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(symbol)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }

    private func pickCustomIcon() {
        uploadError = nil
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.image, .png, .jpeg, .webP, .gif, .heic, .tiff, .icns, .svg]
        panel.prompt = String(localized: "Choose Icon")

        guard panel.runModal() == .OK, let url = panel.url else { return }

        // Enforce 10 MB max file size
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(Int64.init)
            ?? (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64)
            ?? 0
        if size > Self.maxIconBytes {
            uploadError = String(localized: "Image exceeds the 10 MB limit. Please choose a smaller file.")
            return
        }

        guard let rawData = try? Data(contentsOf: url),
              Int64(rawData.count) <= Self.maxIconBytes,
              let image = NSImage(data: rawData),
              let pngData = Self.normalizedIconPNG(from: image, maxDimension: 128) else {
            uploadError = String(localized: "Could not read this image. Please try another image file.")
            return
        }

        actions.setCustomIcon(category, data: pngData)
    }

    /// Renders a crisp Retina PNG (up to 128×128 px, preserving transparency) so sidebar rendering
    /// stays instant and never depends on external file paths.
    private static func normalizedIconPNG(from image: NSImage, maxDimension: CGFloat) -> Data? {
        let srcSize = image.size
        guard srcSize.width > 0, srcSize.height > 0 else { return nil }

        let scale = min(1.0, maxDimension / max(srcSize.width, srcSize.height))
        let targetW = max(1, Int((srcSize.width * scale).rounded()))
        let targetH = max(1, Int((srcSize.height * scale).rounded()))

        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: targetW,
            pixelsHigh: targetH,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else { return nil }

        NSGraphicsContext.saveGraphicsState()
        if let ctx = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.current = ctx
            ctx.imageInterpolation = .high
            image.draw(
                in: NSRect(x: 0, y: 0, width: targetW, height: targetH),
                from: NSRect(origin: .zero, size: srcSize),
                operation: .copy,
                fraction: 1.0
            )
        }
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }
}
