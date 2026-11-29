import ShelfUI
import SwiftData
import SwiftUI

/// Eagle-style Quick Folder Classifier (shortcut `F`): type to filter folders or create one on the fly.
struct QuickClassifySheet: View {
    let assets: [Asset]
    let actions: LibraryActions

    @Environment(\.dismiss) private var dismiss
    @Environment(AppState.self) private var app
    @Query(sort: \ShelfCategory.createdAt) private var categories: [ShelfCategory]

    @State private var query = ""
    @FocusState private var searchFocused: Bool

    private var filteredCategories: [ShelfCategory] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let sorted = categories.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        guard !trimmed.isEmpty else { return sorted }
        return sorted.filter { $0.name.localizedCaseInsensitiveContains(trimmed) }
    }

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Spacing.m) {
            Text("Move \(assets.count) item(s) to folder")
                .font(.headline)

            TextField("Search or create folder...", text: $query)
                .textFieldStyle(.roundedBorder)
                .focused($searchFocused)
                .onSubmit {
                    if let first = filteredCategories.first {
                        fileInto(first)
                    } else if !trimmedQuery.isEmpty {
                        createAndFile(name: trimmedQuery)
                    }
                }

            ScrollView {
                VStack(spacing: 4) {
                    Button {
                        actions.move(assets, to: nil)
                        app.showToast(String(localized: "Moved to Uncategorized"))
                        dismiss()
                    } label: {
                        rowLabel(symbol: "tray", title: String(localized: "Uncategorized"), tint: nil)
                    }
                    .buttonStyle(.plain)

                    ForEach(filteredCategories) { category in
                        Button {
                            fileInto(category)
                        } label: {
                            HStack(spacing: Spacing.s) {
                                CategoryIconView(
                                    category: category,
                                    size: 16,
                                    tint: category.colorHex.isEmpty ? .primary : (Color(hex: category.colorHex) ?? .primary)
                                )
                                .frame(width: 20)
                                Text(category.name)
                                    .lineLimit(1)
                                Spacer()
                            }
                            .padding(.horizontal, Spacing.s)
                            .frame(height: 32)
                            .background(Color.primary.opacity(0.05), in: RoundedRectangle.shelf(Radius.small))
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                    }

                    if !trimmedQuery.isEmpty && !filteredCategories.contains(where: { $0.name.caseInsensitiveCompare(trimmedQuery) == .orderedSame }) {
                        Button {
                            createAndFile(name: trimmedQuery)
                        } label: {
                            rowLabel(
                                symbol: "folder.badge.plus",
                                title: "Create \"\(trimmedQuery)\"",
                                tint: Color.shelfAccent
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .frame(height: 240)

            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(Spacing.l)
        .frame(width: 360)
        .onAppear { searchFocused = true }
    }

    private func rowLabel(symbol: String, title: String, tint: Color?) -> some View {
        HStack(spacing: Spacing.s) {
            Image(systemName: symbol)
                .foregroundStyle(tint ?? .primary)
                .frame(width: 20)
            Text(title)
                .lineLimit(1)
            Spacer()
        }
        .padding(.horizontal, Spacing.s)
        .frame(height: 32)
        .background(Color.primary.opacity(0.05), in: RoundedRectangle.shelf(Radius.small))
        .contentShape(.rect)
    }

    private func fileInto(_ category: ShelfCategory) {
        actions.move(assets, to: category)
        app.showToast(String(localized: "Collected into \"\(category.name)\""))
        dismiss()
    }

    private func createAndFile(name: String) {
        let created = actions.createCategory(name: name)
        app.renamingCategoryID = nil
        actions.move(assets, to: created)
        app.showToast(String(localized: "Collected into \"\(created.name)\""))
        dismiss()
    }
}
