import AppKit
import SwiftData
import SwiftUI
import ShelfUI

/// Eagle-style floating Liquid Glass batch action bar that slides in cleanly
/// whenever 2 or more items are selected (via marquee box-selection, ⌘-click, ⇧-click, or ⌘A).
struct MultiSelectActionBar: View {
    let selectedAssets: [Asset]
    let allAssets: [Asset]
    let categories: [ShelfCategory]
    let actions: LibraryActions

    @Environment(AppState.self) private var app
    @Environment(\.modelContext) private var context

    @State private var showBatchTagPopover = false
    @State private var batchTagQuery = ""

    private var isInTrash: Bool {
        app.selection == .trash || selectedAssets.allSatisfy(\.isTrashed)
    }

    private var allTags: [String] {
        var counts: [String: Int] = [:]
        for asset in allAssets where !asset.isTrashed {
            for tag in asset.tags {
                counts[tag, default: 0] += 1
            }
        }
        return counts
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .map(\.key)
    }

    var body: some View {
        GlassEffectContainer(spacing: Spacing.s) {
            HStack(spacing: Spacing.m) {
                // Count pill
                HStack(spacing: 5) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(Color.shelfAccent)
                    Text("\(selectedAssets.count) selected")
                        .font(.callout.weight(.semibold))
                        .monospacedDigit()
                }
                .padding(.trailing, 4)

                Divider().frame(height: 18)

                if isInTrash {
                    Button {
                        actions.restoreFromTrash(selectedAssets)
                    } label: {
                        Label("Restore", systemImage: "arrow.uturn.backward")
                            .font(.callout.weight(.medium))
                    }
                    .buttonStyle(.plain)

                    Button(role: .destructive) {
                        app.isConfirmingPermanentDelete = true
                    } label: {
                        Label("Delete Permanently", systemImage: "trash")
                            .font(.callout.weight(.medium))
                            .foregroundStyle(.red)
                    }
                    .buttonStyle(.plain)
                } else {
                    // 1. Classify / Move to folder
                    Menu {
                        Button("Quick Classify (F)...") {
                            app.isPresentingQuickClassify = true
                        }
                        Divider()
                        ForEach(categories) { category in
                            Button(category.name) {
                                actions.move(selectedAssets, to: category)
                                app.showToast(String(localized: "Collected into \"\(category.name)\""))
                            }
                        }
                        if !categories.isEmpty { Divider() }
                        Button("No Collection") {
                            actions.move(selectedAssets, to: nil)
                        }
                    } label: {
                        Label("Classify", systemImage: "folder")
                            .font(.callout.weight(.medium))
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()

                    // 2. Batch Tag Popover
                    Button {
                        showBatchTagPopover.toggle()
                    } label: {
                        Label("Tag", systemImage: "tag")
                            .font(.callout.weight(.medium))
                    }
                    .buttonStyle(.plain)
                    .popover(isPresented: $showBatchTagPopover, arrowEdge: .top) {
                        batchTagPopover
                    }

                    // 3. Batch Rating
                    Menu {
                        ForEach((1...5).reversed(), id: \.self) { stars in
                            Button(String(repeating: "★", count: stars)) {
                                actions.setRating(selectedAssets, rating: stars)
                            }
                        }
                        Divider()
                        Button("Clear Rating") {
                            actions.setRating(selectedAssets, rating: 0)
                        }
                    } label: {
                        Label("Rate", systemImage: "star")
                            .font(.callout.weight(.medium))
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()

                    // 4. Batch Export real files to folder
                    Button {
                        actions.exportAssets(selectedAssets)
                    } label: {
                        Label("Export", systemImage: "square.and.arrow.up")
                            .font(.callout.weight(.medium))
                    }
                    .buttonStyle(.plain)
                    .help("Export selected files to folder")

                    // 5. Batch Trash
                    Button {
                        actions.moveToTrash(selectedAssets)
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 13.5, weight: .medium))
                            .foregroundStyle(.red)
                            .frame(width: 26, height: 26)
                    }
                    .buttonStyle(.plain)
                    .help("Move to Trash")
                }

                Divider().frame(height: 18)

                // Clear selection
                Button {
                    app.selectedAssetIDs.removeAll()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .help("Deselect All")
            }
            .padding(.horizontal, Spacing.l)
            .frame(height: 44)
            .glassEffect(.regular, in: .capsule)
            .shelfShadow(lifted: true)
        }
    }

    private var batchTagPopover: some View {
        let trimmed = batchTagQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let filtered = trimmed.isEmpty
            ? Array(allTags.prefix(16))
            : allTags.filter { $0.localizedCaseInsensitiveContains(trimmed) }

        return VStack(alignment: .leading, spacing: Spacing.s) {
            Text("Batch Tag (\(selectedAssets.count) items)")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)

            TextField("Type a tag and press Return...", text: $batchTagQuery)
                .textFieldStyle(.roundedBorder)
                .onSubmit {
                    guard !trimmed.isEmpty else { return }
                    applyBatchTag(trimmed)
                    batchTagQuery = ""
                }

            if !filtered.isEmpty {
                ScrollView {
                    LazyVGrid(
                        columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)],
                        spacing: 6
                    ) {
                        ForEach(filtered, id: \.self) { tag in
                            let allHave = selectedAssets.allSatisfy { $0.tags.contains(tag) }
                            Button {
                                if allHave {
                                    removeBatchTag(tag)
                                } else {
                                    applyBatchTag(tag)
                                }
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: allHave ? "checkmark.circle.fill" : "plus.circle")
                                        .font(.system(size: 11))
                                        .foregroundStyle(allHave ? Color.shelfAccent : .secondary)
                                    Text(tag)
                                        .font(.callout)
                                        .lineLimit(1)
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(
                                    allHave ? Color.shelfAccent.opacity(0.14) : Color.primary.opacity(0.05),
                                    in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                .frame(maxHeight: 170)
            }
        }
        .padding(Spacing.m)
        .frame(width: 280)
    }

    private func applyBatchTag(_ tag: String) {
        for asset in selectedAssets where !asset.tags.contains(tag) {
            asset.tags.append(tag)
        }
        app.recordRecentTag(tag)
        try? context.save()
        app.showToast(String(localized: "Tagged \(selectedAssets.count) items"))
    }

    private func removeBatchTag(_ tag: String) {
        for asset in selectedAssets {
            asset.tags.removeAll { $0 == tag }
        }
        try? context.save()
    }
}
