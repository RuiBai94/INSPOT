import ShelfUI
import SwiftData
import SwiftUI

/// Eagle-style Tag Management view: browse all tags with item counts, filter, rename, or delete.
struct TagsBrowserView: View {
    @Environment(AppState.self) private var app
    @Environment(\.modelContext) private var context
    @Query private var assets: [Asset]

    @State private var query = ""
    @State private var renamingTag: String?
    @State private var newTagName = ""

    private var allTags: [(tag: String, count: Int)] {
        var counts: [String: Int] = [:]
        for asset in assets where !asset.isTrashed {
            for tag in asset.tags {
                counts[tag, default: 0] += 1
            }
        }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return counts
            .filter { trimmed.isEmpty || $0.key.localizedCaseInsensitiveContains(trimmed) }
            .map { ($0.key, $0.value) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.tag.localizedStandardCompare($1.tag) == .orderedAscending }
    }

    private let columns = [GridItem(.adaptive(minimum: 150, maximum: 220), spacing: Spacing.m)]

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                SearchField(text: $query, prompt: String(localized: "Search tags..."), bare: false)
                    .frame(width: 240)
                Spacer()
                Text("\(allTags.count) tag(s)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, Spacing.xl)
            .padding(.vertical, Spacing.m)

            Divider()

            if allTags.isEmpty {
                EmptyState(
                    symbol: "tag",
                    title: String(localized: "No Tags Yet"),
                    message: String(localized: "Add tags in the inspector to organize your inspiration across folders.")
                )
            } else {
                ScrollView {
                    LazyVGrid(columns: columns, alignment: .leading, spacing: Spacing.m) {
                        ForEach(allTags, id: \.tag) { entry in
                            Button {
                                app.selection = .allItems
                                app.tagFilter = entry.tag
                                app.isFilterBarPresented = true
                            } label: {
                                HStack(spacing: Spacing.s) {
                                    Image(systemName: "tag.fill")
                                        .font(.system(size: 12))
                                        .foregroundStyle(Color.shelfAccent)
                                    Text(entry.tag)
                                        .font(.callout.weight(.medium))
                                        .lineLimit(1)
                                    Spacer()
                                    Text("\(entry.count)")
                                        .font(.shelfNumeric(11))
                                        .foregroundStyle(.secondary)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 2)
                                        .background(Color.primary.opacity(0.07), in: .capsule)
                                }
                                .padding(.horizontal, Spacing.m)
                                .padding(.vertical, Spacing.m)
                                .background(Color.shelfRaised, in: RoundedRectangle.shelf(Radius.small))
                                .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button("Rename Tag...") {
                                    renamingTag = entry.tag
                                    newTagName = entry.tag
                                }
                                Divider()
                                Button("Delete Tag", role: .destructive) {
                                    deleteTag(entry.tag)
                                }
                            }
                        }
                    }
                    .padding(Spacing.xl)
                }
            }
        }
        .background(Color.shelfContent)
        .navigationTitle("Tags")
        .alert("Rename Tag", isPresented: Binding(
            get: { renamingTag != nil },
            set: { if !$0 { renamingTag = nil } }
        )) {
            TextField("New tag name", text: $newTagName)
            Button("Cancel", role: .cancel) { renamingTag = nil }
            Button("Rename") {
                if let old = renamingTag {
                    renameTag(old, to: newTagName)
                }
                renamingTag = nil
            }
        }
    }

    private func renameTag(_ old: String, to rawNew: String) {
        let trimmed = rawNew.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != old else { return }
        for asset in assets where asset.tags.contains(old) {
            asset.tags = Array(NSOrderedSet(array: asset.tags.map { $0 == old ? trimmed : $0 })) as? [String] ?? asset.tags
        }
        try? context.save()
    }

    private func deleteTag(_ target: String) {
        for asset in assets where asset.tags.contains(target) {
            asset.tags.removeAll { $0 == target }
        }
        try? context.save()
    }
}
