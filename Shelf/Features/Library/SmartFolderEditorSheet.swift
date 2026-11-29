import ShelfUI
import SwiftData
import SwiftUI

/// Eagle-style Smart Folder rule editor with 1-click presets and live match preview.
struct SmartFolderEditorSheet: View {
    let existing: SmartFolder?
    let allAssets: [Asset]

    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var app

    @State private var name: String = ""
    @State private var symbolName: String = "sparkles.rectangle.stack"
    @State private var colorHex: String = "#1E88E5"
    @State private var keyword: String = ""
    @State private var kindFilter: KindFilter = .all
    @State private var orientationFilter: OrientationFilter = .all
    @State private var formatFilter: String = ""
    @State private var requiredTag: String = ""
    @State private var colorFilterHex: String = ""
    @State private var minRating: Int = 0
    @State private var platformFilter: String = ""
    @State private var recentDays: Int = 0

    private let engine = AssetSearchEngine()

    private static let colorSwatches: [(name: String, hex: String, color: Color)] = [
        ("Red", "#E53935", Color(red: 0.90, green: 0.22, blue: 0.21)),
        ("Orange", "#FB8C00", Color(red: 0.98, green: 0.55, blue: 0.00)),
        ("Yellow", "#FDD835", Color(red: 0.99, green: 0.85, blue: 0.21)),
        ("Green", "#43A047", Color(red: 0.26, green: 0.63, blue: 0.28)),
        ("Cyan", "#00ACC1", Color(red: 0.00, green: 0.67, blue: 0.76)),
        ("Blue", "#1E88E5", Color(red: 0.12, green: 0.53, blue: 0.90)),
        ("Purple", "#8E24AA", Color(red: 0.56, green: 0.14, blue: 0.67)),
        ("Pink", "#D81B60", Color(red: 0.85, green: 0.11, blue: 0.38))
    ]

    private var previewMatchCount: Int {
        let probe = SmartFolder(
            name: name,
            symbolName: symbolName,
            colorHex: colorHex,
            keyword: keyword,
            kindRaw: kindFilter.rawValue,
            formatFilter: formatFilter,
            requiredTag: requiredTag,
            colorFilterHex: colorFilterHex,
            minRating: minRating,
            platformFilter: platformFilter,
            orientationRaw: orientationFilter.rawValue,
            recentDays: recentDays
        )
        return allAssets.filter { probe.matches($0, engine: engine) }.count
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            HStack {
                Text(existing == nil ? "New Smart Folder" : "Edit Smart Folder")
                    .font(.title3.weight(.semibold))
                Spacer()
                Text("Matches \(previewMatchCount) item(s)")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Color.shelfAccent)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Color.shelfAccent.opacity(0.12), in: .capsule)
            }

            // 1-click quick presets when creating
            if existing == nil {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        presetChip("★4+ Favorites") {
                            name = String(localized: "Top Rated")
                            symbolName = "star.fill"
                            colorHex = "#FB8C00"
                            minRating = 4
                        }
                        presetChip("All Videos") {
                            name = String(localized: "All Videos")
                            symbolName = "film"
                            colorHex = "#8E24AA"
                            kindFilter = .videos
                        }
                        presetChip("Last 7 Days") {
                            name = String(localized: "Last 7 Days")
                            symbolName = "clock.arrow.circlepath"
                            colorHex = "#1E88E5"
                            recentDays = 7
                        }
                        presetChip("Portrait Posters") {
                            name = String(localized: "Portrait Posters")
                            symbolName = "rectangle.portrait"
                            colorHex = "#43A047"
                            kindFilter = .images
                            orientationFilter = .portrait
                        }
                        presetChip("Pinterest") {
                            name = "Pinterest"
                            symbolName = "pin.fill"
                            colorHex = "#E53935"
                            platformFilter = "pinterest"
                        }
                    }
                }
            }

            Form {
                TextField("Folder Name", text: $name)
                TextField("Keyword (optional)", text: $keyword)

                Picker("Type", selection: $kindFilter) {
                    ForEach(KindFilter.allCases) { f in
                        Text(f.title).tag(f)
                    }
                }

                Picker("Shape", selection: $orientationFilter) {
                    ForEach(OrientationFilter.allCases) { s in
                        Text(s.title).tag(s)
                    }
                }

                Picker("Format", selection: $formatFilter) {
                    Text("Any").tag("")
                    Text("JPG").tag("jpg")
                    Text("PNG").tag("png")
                    Text("WEBP").tag("webp")
                    Text("GIF").tag("gif")
                    Text("SVG").tag("svg")
                    Text("MP4").tag("mp4")
                    Text("MOV").tag("mov")
                }

                Picker("Platform", selection: $platformFilter) {
                    Text("Any").tag("")
                    Text("Pinterest").tag("pinterest")
                    Text("Behance").tag("behance")
                    Text("Dribbble").tag("dribbble")
                    Text("Unsplash").tag("unsplash")
                }

                Picker("Minimum Rating", selection: $minRating) {
                    Text("Any").tag(0)
                    ForEach(1...5, id: \.self) { stars in
                        Text("\(String(repeating: "★", count: stars))\(stars < 5 ? "+" : "")").tag(stars)
                    }
                }

                Picker("Date Added", selection: $recentDays) {
                    Text("Any Time").tag(0)
                    Text("Today").tag(1)
                    Text("Last 7 Days").tag(7)
                    Text("Last 30 Days").tag(30)
                }

                TextField("Contains Tag (optional)", text: $requiredTag)

                LabeledContent("Dominant Color") {
                    HStack(spacing: 6) {
                        Button {
                            colorFilterHex = ""
                        } label: {
                            Image(systemName: "slash.circle")
                                .font(.system(size: 14))
                                .foregroundStyle(colorFilterHex.isEmpty ? Color.shelfAccent : .secondary)
                        }
                        .buttonStyle(.plain)

                        ForEach(Self.colorSwatches, id: \.hex) { swatch in
                            let active = colorFilterHex == swatch.hex
                            Button {
                                colorFilterHex = active ? "" : swatch.hex
                            } label: {
                                Circle()
                                    .fill(swatch.color)
                                    .frame(width: 15, height: 15)
                                    .overlay {
                                        if active {
                                            Circle().strokeBorder(.white, lineWidth: 2)
                                        }
                                    }
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .frame(height: 360)

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button(existing == nil ? "Create" : "Save") {
                    save()
                    dismiss()
                }
                .buttonStyle(.shelfPrimary)
                .keyboardShortcut(.defaultAction)
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(Spacing.l)
        .frame(width: 440)
        .onAppear { loadInitialState() }
    }

    private func presetChip(_ title: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button {
            resetRules()
            action()
        } label: {
            Text(title)
                .font(.caption.weight(.medium))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color.shelfWell, in: .capsule)
        }
        .buttonStyle(.plain)
    }

    private func resetRules() {
        keyword = ""
        kindFilter = .all
        orientationFilter = .all
        formatFilter = ""
        requiredTag = ""
        colorFilterHex = ""
        minRating = 0
        platformFilter = ""
        recentDays = 0
    }

    private func loadInitialState() {
        if let existing {
            name = existing.name
            symbolName = existing.symbolName
            colorHex = existing.colorHex
            keyword = existing.keyword
            kindFilter = KindFilter(rawValue: existing.kindRaw) ?? .all
            orientationFilter = OrientationFilter(rawValue: existing.orientationRaw) ?? .all
            formatFilter = existing.formatFilter
            requiredTag = existing.requiredTag
            colorFilterHex = existing.colorFilterHex
            minRating = existing.minRating
            platformFilter = existing.platformFilter
            recentDays = existing.recentDays
        } else {
            // Pre-fill from current active FilterBar / search if any!
            keyword = app.searchText
            kindFilter = app.kindFilter
            orientationFilter = app.orientationFilter
            formatFilter = app.formatFilter ?? ""
            requiredTag = app.tagFilter ?? ""
            colorFilterHex = app.colorFilter ?? ""
            minRating = app.minRatingFilter
            platformFilter = app.platformFilter ?? ""
        }
    }

    private func save() {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return }

        if let existing {
            existing.name = trimmedName
            existing.symbolName = symbolName
            existing.colorHex = colorHex
            existing.keyword = keyword
            existing.kindRaw = kindFilter.rawValue
            existing.formatFilter = formatFilter
            existing.requiredTag = requiredTag
            existing.colorFilterHex = colorFilterHex
            existing.minRating = minRating
            existing.platformFilter = platformFilter
            existing.orientationRaw = orientationFilter.rawValue
            existing.recentDays = recentDays
            try? context.save()
        } else {
            let created = SmartFolder(
                name: trimmedName,
                symbolName: symbolName,
                colorHex: colorHex,
                keyword: keyword,
                kindRaw: kindFilter.rawValue,
                formatFilter: formatFilter,
                requiredTag: requiredTag,
                colorFilterHex: colorFilterHex,
                minRating: minRating,
                platformFilter: platformFilter,
                orientationRaw: orientationFilter.rawValue,
                recentDays: recentDays
            )
            context.insert(created)
            try? context.save()
            app.selection = .smartFolder(created.id)
        }
    }
}
