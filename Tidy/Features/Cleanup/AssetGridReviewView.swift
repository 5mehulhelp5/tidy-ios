import SwiftUI

/// Grid with multi-select for screenshots and large videos.
struct AssetGridReviewView: View {
    enum Category { case screenshots, largeVideos }
    enum SortOrder: String, CaseIterable, Identifiable {
        case largest, newest, oldest
        var id: String { rawValue }
        var title: LocalizedStringKey {
            switch self {
            case .largest: return "Largest first"
            case .newest: return "Newest first"
            case .oldest: return "Oldest first"
            }
        }
    }

    let category: Category

    @Environment(ScanStore.self) private var scanStore
    @Environment(AppSettings.self) private var settings
    @State private var selection: Set<String> = []
    @State private var sortOrder: SortOrder = .largest
    @State private var isDeleting = false
    @State private var errorMessage: String?
    @State private var toast: String?
    @State private var deletedCount = 0

    private let columns = [GridItem(.adaptive(minimum: 104), spacing: 6)]

    private var items: [MediaItem] {
        guard let result = scanStore.result else { return [] }
        let source = category == .screenshots ? result.screenshots : result.largeVideos
        switch sortOrder {
        case .largest: return source.sorted { $0.fileSize > $1.fileSize }
        case .newest: return source.sorted { ($0.creationDate ?? .distantPast) > ($1.creationDate ?? .distantPast) }
        case .oldest: return source.sorted { ($0.creationDate ?? .distantFuture) < ($1.creationDate ?? .distantFuture) }
        }
    }

    private var selectedBytes: Int64 {
        items.filter { selection.contains($0.id) }.reduce(0) { $0 + $1.fileSize }
    }

    private var title: LocalizedStringKey {
        category == .screenshots ? "Screenshots" : "Large Videos"
    }

    var body: some View {
        Group {
            if items.isEmpty {
                EmptyStateView(
                    systemImage: "checkmark.seal",
                    title: category == .screenshots ? "No screenshots" : "No large videos",
                    message: "Nothing to clean here right now."
                )
                .frame(maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if category == .largeVideos {
                            InfoBanner(
                                systemImage: "arrow.down.right.and.arrow.up.left",
                                text: "Want to keep these? Compress them in the Compress tab instead — usually 60–80% smaller."
                            )
                        } else {
                            InfoBanner(
                                systemImage: "lightbulb",
                                text: "Screenshots are usually only needed for a moment. Select the ones you no longer need."
                            )
                        }
                        LazyVGrid(columns: columns, spacing: 6) {
                            ForEach(items) { item in
                                AssetThumbnailView(
                                    item: item,
                                    isSelected: selection.contains(item.id),
                                    showsSelection: true
                                )
                                .onTapGesture { toggle(item.id) }
                            }
                        }
                    }
                    .padding()
                    .padding(.bottom, 90)
                }
            }
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !items.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Picker("Sort", selection: $sortOrder) {
                            ForEach(SortOrder.allCases) { order in
                                Text(order.title).tag(order)
                            }
                        }
                        Divider()
                        Button("Select all", systemImage: "checkmark.circle") {
                            selection = Set(items.map(\.id))
                        }
                        Button("Deselect all", systemImage: "circle") { selection.removeAll() }
                    } label: {
                        Image(systemName: "line.3.horizontal.decrease.circle")
                    }
                    .accessibilityLabel("Sort and select")
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if !items.isEmpty {
                ActionBar {
                    DestructiveButton(
                        title: selection.isEmpty
                            ? String(localized: "Select items to delete")
                            : String(localized: "Delete \(selection.count) · \(ByteFormatter.string(selectedBytes))"),
                        isLoading: isDeleting,
                        isDisabled: selection.isEmpty,
                        action: deleteSelection
                    )
                }
            }
        }
        .overlay(alignment: .top) { ToastView(message: $toast) }
        .alert("Couldn’t delete", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
        .hapticFeedback(.success, trigger: deletedCount, enabled: settings.hapticsEnabled)
    }

    private func toggle(_ id: String) {
        if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
    }

    private func deleteSelection() {
        let ids = selection.intersection(items.map(\.id))
        guard !ids.isEmpty, !isDeleting else { return }
        isDeleting = true
        Task {
            defer { isDeleting = false }
            do {
                let freed = try await scanStore.delete(ids: ids)
                selection.subtract(ids)
                deletedCount += 1
                toast = String(localized: "Moved \(ids.count) items to Recently Deleted · \(ByteFormatter.string(freed))")
            } catch {
                let wrapped = AppError.wrap(error)
                if wrapped != .userCancelled { errorMessage = wrapped.localizedDescription }
            }
        }
    }
}
