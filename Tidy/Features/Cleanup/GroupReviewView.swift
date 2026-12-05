import SwiftUI

/// Review screen for duplicate or similar groups. Tidy pre-selects everything except the best
/// photo in each group; the user can change the selection or pick a different keeper.
struct GroupReviewView: View {
    let kind: MediaGroupKind

    @Environment(ScanStore.self) private var scanStore
    @Environment(AppSettings.self) private var settings
    @State private var selection: Set<String> = []
    @State private var didInitializeSelection = false
    @State private var isDeleting = false
    @State private var errorMessage: String?
    @State private var showWipeWarning = false
    @State private var deletedCount = 0
    @State private var toast: String?
    @State private var comparison: Comparison?

    private struct Comparison: Identifiable {
        let group: MediaGroup
        let keeper: MediaItem
        let other: MediaItem
        var id: String { other.id }
    }

    private var groups: [MediaGroup] {
        guard let result = scanStore.result else { return [] }
        return kind == .duplicate ? result.duplicates : result.similar
    }

    private var reviewableIDs: Set<String> {
        Set(groups.flatMap { $0.items.map(\.id) })
    }

    private var selectedBytes: Int64 {
        var seen = Set<String>()
        return groups.flatMap(\.items).reduce(0) { total, item in
            guard selection.contains(item.id), seen.insert(item.id).inserted else { return total }
            return total + item.fileSize
        }
    }

    private var fullyDeletedGroupCount: Int {
        groups.filter { group in group.items.allSatisfy { selection.contains($0.id) } }.count
    }

    var body: some View {
        Group {
            if groups.isEmpty {
                EmptyStateView(
                    systemImage: "checkmark.seal",
                    title: kind == .duplicate ? "No duplicates" : "No similar photos",
                    message: "Nothing to clean here. Your library looks tidy!"
                )
                .frame(maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: Theme.spacing) {
                        InfoBanner(
                            systemImage: "wand.and.stars",
                            text: "Tidy kept the best shot in each group (marked Best) and selected the rest. Tap a photo to change it, or touch and hold to make it the one you keep."
                        )
                        ForEach(groups) { group in
                            groupCard(group)
                        }
                    }
                    .padding()
                    .padding(.bottom, 90)
                }
            }
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle(kind.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if !groups.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Select suggested", systemImage: "wand.and.stars") { selectSuggested() }
                        Button("Deselect all", systemImage: "circle") { selection.removeAll() }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                    .accessibilityLabel("Selection options")
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if !groups.isEmpty {
                ActionBar {
                    DestructiveButton(
                        title: selection.isEmpty
                            ? String(localized: "Select photos to delete")
                            : String(localized: "Delete \(selection.count) · \(ByteFormatter.string(selectedBytes))"),
                        isLoading: isDeleting,
                        isDisabled: selection.isEmpty
                    ) {
                        if fullyDeletedGroupCount > 0 { showWipeWarning = true } else { deleteSelection() }
                    }
                }
            }
        }
        .overlay(alignment: .top) { ToastView(message: $toast) }
        .sheet(item: $comparison) { pair in
            NavigationStack {
                MediaComparisonView(first: pair.keeper, second: pair.other, firstTitle: "Current Keeper", secondTitle: "Other Copy")
                    .navigationTitle("Compare Photos")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Close") { comparison = nil }
                        }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Keep Other Copy") {
                                makeKeeper(pair.other, in: pair.group)
                                comparison = nil
                            }
                        }
                    }
            }
        }
        .onAppear {
            guard !didInitializeSelection else { return }
            didInitializeSelection = true
            selectSuggested()
        }
        .onChange(of: reviewableIDs) { _, ids in selection.formIntersection(ids) }
        .alert("Delete every copy?", isPresented: $showWipeWarning) {
            Button("Delete", role: .destructive) { deleteSelection() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("In \(fullyDeletedGroupCount) groups you selected every photo, so no copy will be kept.")
        }
        .alert("Couldn’t delete", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
        .hapticFeedback(.success, trigger: deletedCount, enabled: settings.hapticsEnabled)
    }

    // MARK: Group card

    private func groupCard(_ group: MediaGroup) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(group.items.first?.creationDate?.formatted(date: .abbreviated, time: .shortened) ?? String(localized: "Unknown date"))
                        .font(.subheadline.weight(.semibold))
                    Text("\(group.items.count) photos · \(ByteFormatter.string(group.reclaimableBytes)) reclaimable")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                let allSelected = group.redundantIDs.isSubset(of: selection)
                Button(allSelected ? "Keep all" : "Select extras") {
                    if allSelected {
                        selection.subtract(group.items.map(\.id))
                    } else {
                        selection.formUnion(group.redundantIDs)
                        selection.remove(group.keeperID)
                    }
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            Button("Compare Photos", systemImage: "rectangle.split.2x1") {
                if let other = group.items.first(where: { $0.id != group.keeperID }) { compare(other, in: group) }
            }
            .buttonStyle(.bordered)

            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 10) {
                    ForEach(group.items) { item in
                        let isKeeper = item.id == group.keeperID
                        AssetThumbnailView(
                            item: item,
                            isSelected: selection.contains(item.id),
                            showsSelection: true,
                            badge: isKeeper ? String(localized: "Best") : nil,
                            badgeColor: .green
                        )
                        .frame(width: 128, height: 128)
                        .accessibilityAddTraits(.isButton)
                        .onTapGesture { toggle(item.id) }
                        .accessibilityAction { toggle(item.id) }
                        .contextMenu {
                            if !isKeeper {
                                Button("Compare with keeper", systemImage: "rectangle.split.2x1") { compare(item, in: group) }
                                Button("Keep this one", systemImage: "star") { makeKeeper(item, in: group) }
                            }
                            Button(selection.contains(item.id) ? "Don’t delete" : "Delete",
                                   systemImage: selection.contains(item.id) ? "arrow.uturn.backward" : "trash") {
                                toggle(item.id)
                            }
                        } preview: {
                            AssetThumbnailView(item: item)
                                .frame(width: 320, height: 320)
                        }
                    }
                }
                .padding(.vertical, 2)
            }
        }
        .cardStyle()
    }

    // MARK: Actions

    private func toggle(_ id: String) {
        if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
    }

    private func selectSuggested() {
        selection = groups.reduce(into: Set<String>()) { $0.formUnion($1.redundantIDs) }
    }

    private func makeKeeper(_ item: MediaItem, in group: MediaGroup) {
        guard var updated = groups.first(where: { $0.id == group.id }),
              updated.items.contains(where: { $0.id == item.id }) else { return }
        updated.keeperID = item.id
        scanStore.update(group: updated)
        selection.remove(item.id)
        selection.formUnion(updated.redundantIDs)
    }

    private func compare(_ other: MediaItem, in group: MediaGroup) {
        guard let keeper = group.items.first(where: { $0.id == group.keeperID }) else { return }
        comparison = Comparison(group: group, keeper: keeper, other: other)
    }

    private func deleteSelection() {
        let ids = selection.intersection(reviewableIDs)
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

/// Transient confirmation message that slides in from the top.
struct ToastView: View {
    @Binding var message: String?

    var body: some View {
        Group {
            if let message {
                Label(message, systemImage: "checkmark.circle.fill")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .background(.regularMaterial, in: Capsule())
                    .shadow(color: .black.opacity(0.12), radius: 10, y: 4)
                    .padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .task(id: message) {
                        try? await Task.sleep(for: .seconds(2.5))
                        withAnimation { self.message = nil }
                    }
                    .accessibilityAddTraits(.isStaticText)
            }
        }
        .animation(.spring(response: 0.4, dampingFraction: 0.8), value: message)
    }
}
