import ShelfUI
import SwiftUI

/// Eagle 4.0-inspired horizontal multi-dimensional filter bar (Color, Tag, Rating, Type).
/// Active actions ("Clear Filters" & "Save as Smart Folder") stay pinned on the trailing edge
/// outside the horizontal ScrollView so users never have to scroll to reset active filters.
struct FilterBarView: View {
    let allAssets: [Asset]

    @Environment(AppState.self) private var app
    @State private var clearHovering = false

    private static let colorSwatches: [(name: String, hex: String, color: Color)] = [
        ("Red", "#E53935", Color(red: 0.90, green: 0.22, blue: 0.21)),
        ("Orange", "#FB8C00", Color(red: 0.98, green: 0.55, blue: 0.00)),
        ("Yellow", "#FDD835", Color(red: 0.99, green: 0.85, blue: 0.21)),
        ("Green", "#43A047", Color(red: 0.26, green: 0.63, blue: 0.28)),
        ("Cyan", "#00ACC1", Color(red: 0.00, green: 0.67, blue: 0.76)),
        ("Blue", "#1E88E5", Color(red: 0.12, green: 0.53, blue: 0.90)),
        ("Purple", "#8E24AA", Color(red: 0.56, green: 0.14, blue: 0.67)),
        ("Pink", "#D81B60", Color(red: 0.85, green: 0.11, blue: 0.38)),
        ("Gray", "#757575", Color(red: 0.46, green: 0.46, blue: 0.46))
    ]

    private var formatCounts: [(format: String, count: Int)] {
        var counts: [String: Int] = [:]
        for asset in allAssets where !asset.fileExtension.isEmpty {
            let ext = asset.fileExtension.uppercased() == "JPEG" ? "JPG" : asset.fileExtension.uppercased()
            counts[ext, default: 0] += 1
        }
        return counts
            .map { ($0.key, $0.value) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.format < $1.format }
    }

    private var platformCounts: [(platform: String, count: Int)] {
        var counts: [String: Int] = [:]
        for asset in allAssets {
            let raw = !asset.platform.isEmpty && asset.platform != "other"
                ? asset.platform.capitalized
                : (asset.sourceName ?? "")
            guard !raw.isEmpty else { continue }
            counts[raw, default: 0] += 1
        }
        return counts
            .map { ($0.key, $0.value) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.platform < $1.platform }
    }

    private var tagCounts: [(tag: String, count: Int)] {
        var counts: [String: Int] = [:]
        for asset in allAssets {
            for tag in asset.tags {
                counts[tag, default: 0] += 1
            }
        }
        return counts
            .map { ($0.key, $0.value) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.tag < $1.tag }
    }

    var body: some View {
        @Bindable var app = app

        HStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: Spacing.m) {
                    // Color swatches
                    HStack(spacing: 6) {
                        ForEach(Self.colorSwatches, id: \.hex) { swatch in
                            let active = app.colorFilter == swatch.hex
                            Button {
                                app.colorFilter = active ? nil : swatch.hex
                            } label: {
                                Circle()
                                    .fill(swatch.color)
                                    .frame(width: 16, height: 16)
                                    .overlay {
                                        if active {
                                            Circle()
                                                .strokeBorder(.white, lineWidth: 2)
                                            Circle()
                                                .strokeBorder(Color.shelfAccent, lineWidth: 1.5)
                                                .padding(-2)
                                        }
                                    }
                            }
                            .buttonStyle(.plain)
                            .help(swatch.name)
                        }
                    }
                    .padding(.horizontal, Spacing.s)
                    .padding(.vertical, 5)
                    .background(Color.primary.opacity(0.05), in: .capsule)

                    // Kind filter
                    Menu {
                        Picker("Filter", selection: $app.kindFilter) {
                            ForEach(KindFilter.allCases) { filter in
                                Label(filter.title, systemImage: filter.symbol).tag(filter)
                            }
                        }
                        .pickerStyle(.inline)
                    } label: {
                        filterPill(
                            symbol: app.kindFilter.symbol,
                            title: app.kindFilter == .all ? String(localized: "Type") : app.kindFilter.title,
                            active: app.kindFilter != .all
                        )
                    }
                    .menuStyle(.borderlessButton)

                    // Shape / Orientation filter
                    Menu {
                        Picker("Shape", selection: $app.orientationFilter) {
                            ForEach(OrientationFilter.allCases) { shape in
                                Label(shape.title, systemImage: shape.symbol).tag(shape)
                            }
                        }
                        .pickerStyle(.inline)
                    } label: {
                        filterPill(
                            symbol: app.orientationFilter.symbol,
                            title: app.orientationFilter == .all ? String(localized: "Shape") : app.orientationFilter.title,
                            active: app.orientationFilter != .all
                        )
                    }
                    .menuStyle(.borderlessButton)

                    // Rating filter
                    Menu {
                        Button("All Ratings") { app.minRatingFilter = 0 }
                        Divider()
                        ForEach(1...5, id: \.self) { stars in
                            Button("\(String(repeating: "★", count: stars))\(stars < 5 ? "+" : "")") {
                                app.minRatingFilter = stars
                            }
                        }
                    } label: {
                        filterPill(
                            symbol: "star.fill",
                            title: app.minRatingFilter == 0 ? String(localized: "Rating") : "★\(app.minRatingFilter)+",
                            active: app.minRatingFilter > 0
                        )
                    }
                    .menuStyle(.borderlessButton)

                    // Format filter (JPG, PNG, WEBP, MP4, ...)
                    if !formatCounts.isEmpty {
                        Menu {
                            Button("All Formats") { app.formatFilter = nil }
                            Divider()
                            ForEach(formatCounts, id: \.format) { entry in
                                Button("\(entry.format) (\(entry.count))") {
                                    app.formatFilter = entry.format
                                }
                            }
                        } label: {
                            filterPill(
                                symbol: "doc.badge.gearshape",
                                title: app.formatFilter ?? String(localized: "Format"),
                                active: app.formatFilter != nil
                            )
                        }
                        .menuStyle(.borderlessButton)
                    }

                    // Platform filter (Pinterest, Behance, ...)
                    if !platformCounts.isEmpty {
                        Menu {
                            Button("All Platforms") { app.platformFilter = nil }
                            Divider()
                            ForEach(platformCounts.prefix(15), id: \.platform) { entry in
                                Button("\(entry.platform) (\(entry.count))") {
                                    app.platformFilter = entry.platform
                                }
                            }
                        } label: {
                            filterPill(
                                symbol: "globe",
                                title: app.platformFilter ?? String(localized: "Platform"),
                                active: app.platformFilter != nil
                            )
                        }
                        .menuStyle(.borderlessButton)
                    }

                    // Tag filter
                    Menu {
                        Button("All Tags") { app.tagFilter = nil }
                        if !tagCounts.isEmpty {
                            Divider()
                            ForEach(tagCounts.prefix(30), id: \.tag) { entry in
                                Button("\(entry.tag) (\(entry.count))") {
                                    app.tagFilter = entry.tag
                                }
                            }
                        }
                    } label: {
                        filterPill(
                            symbol: "tag",
                            title: app.tagFilter ?? String(localized: "Tags"),
                            active: app.tagFilter != nil
                        )
                    }
                    .menuStyle(.borderlessButton)
                }
                .padding(.leading, Spacing.xl)
                .padding(.trailing, app.hasActiveFilters ? Spacing.m : Spacing.xl)
                .padding(.vertical, Spacing.s)
            }
            .mask(
                HStack(spacing: 0) {
                    Color.black
                    if app.hasActiveFilters {
                        LinearGradient(
                            colors: [.black, .clear],
                            startPoint: .leading,
                            endPoint: .trailing
                        )
                        .frame(width: 18)
                    }
                }
            )

            // Pinned trailing actions — ALWAYS immediately visible without scrolling
            if app.hasActiveFilters {
                HStack(spacing: Spacing.s) {
                    Divider()
                        .frame(height: 18)
                        .padding(.trailing, 2)

                    Button {
                        app.editingSmartFolderID = nil
                        app.isPresentingSmartFolderEditor = true
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "sparkles.rectangle.stack")
                                .font(.system(size: 11, weight: .medium))
                            Text("Save Smart Folder")
                                .font(.caption.weight(.medium))
                                .lineLimit(1)
                        }
                        .foregroundStyle(Color.shelfAccent)
                        .padding(.horizontal, Spacing.s + 2)
                        .padding(.vertical, 5)
                        .background(Color.shelfAccent.opacity(0.12), in: .capsule)
                    }
                    .buttonStyle(.plain)
                    .fixedSize(horizontal: true, vertical: false)
                    .help("Save current filter rules as a Smart Folder")

                    Button {
                        app.clearAllFilters()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 12, weight: .semibold))
                            Text(
                                app.activeFilterCount > 1
                                    ? String(localized: "Clear (\(app.activeFilterCount))")
                                    : String(localized: "Clear Filters")
                            )
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                        }
                        .foregroundStyle(Color.red)
                        .padding(.horizontal, Spacing.s + 3)
                        .padding(.vertical, 5)
                        .background(
                            Color.red.opacity(clearHovering ? 0.20 : 0.12),
                            in: .capsule
                        )
                        .overlay(
                            Capsule()
                                .strokeBorder(Color.red.opacity(0.24), lineWidth: 0.75)
                        )
                    }
                    .buttonStyle(.plain)
                    .fixedSize(horizontal: true, vertical: false)
                    .onHover { clearHovering = $0 }
                    .help("Reset all active filters")
                }
                .padding(.trailing, Spacing.xl)
                .padding(.vertical, Spacing.s)
                .transition(.move(edge: .trailing).combined(with: .opacity))
            }
        }
        .shelfAnimation(Motion.snappy, value: app.hasActiveFilters)
        .background(Color.shelfRaised.opacity(0.7))
        .overlay(alignment: .bottom) { Divider() }
    }

    private func filterPill(symbol: String, title: String, active: Bool) -> some View {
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
}
