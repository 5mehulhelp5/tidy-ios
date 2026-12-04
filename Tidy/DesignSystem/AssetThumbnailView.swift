import Photos
import SwiftUI

/// Square thumbnail for a library asset. Loads asynchronously, cancels when scrolled away.
struct AssetThumbnailView: View {
    let item: MediaItem
    var isSelected = false
    var showsSelection = false
    var badge: String?
    var badgeColor: Color = .green

    @Environment(\.displayScale) private var displayScale
    @State private var image: UIImage?

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                Rectangle().fill(Color(.tertiarySystemFill))
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: proxy.size.width, height: proxy.size.height)
                        .clipped()
                        .transition(.opacity)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .overlay(alignment: .bottomLeading) { infoOverlay }
            .overlay(alignment: .topLeading) { badgeView }
            .overlay(alignment: .topTrailing) { selectionMark }
            .overlay {
                if showsSelection && isSelected {
                    RoundedRectangle(cornerRadius: Theme.smallCornerRadius, style: .continuous)
                        .strokeBorder(Color.accentColor, lineWidth: 3)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: Theme.smallCornerRadius, style: .continuous))
            .task(id: TaskKey(id: item.id, side: proxy.size.width)) {
                await load(side: proxy.size.width)
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityText)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private struct TaskKey: Equatable {
        let id: String
        let side: CGFloat
    }

    @ViewBuilder private var infoOverlay: some View {
        HStack(spacing: 4) {
            if item.isVideo {
                Image(systemName: "video.fill")
                Text(DurationFormatter.string(item.duration))
            } else if item.isLivePhoto {
                Image(systemName: "livephoto")
            }
            if item.fileSize > 0 {
                Text(ByteFormatter.string(item.fileSize))
            }
        }
        .font(.caption2.weight(.semibold))
        .foregroundStyle(.white)
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .background(.black.opacity(0.45), in: Capsule())
        .padding(6)
    }

    @ViewBuilder private var badgeView: some View {
        if let badge {
            Text(badge)
                .font(.caption2.weight(.bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(badgeColor, in: Capsule())
                .padding(6)
        }
    }

    @ViewBuilder private var selectionMark: some View {
        if showsSelection {
            Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                .font(.title3.weight(.semibold))
                .symbolRenderingMode(.palette)
                .foregroundStyle(.white, isSelected ? Color.accentColor : Color.black.opacity(0.25))
                .padding(6)
                .shadow(radius: 2)
        }
    }

    private var accessibilityText: String {
        var parts: [String] = [item.isVideo ? String(localized: "Video") : String(localized: "Photo")]
        if let date = item.creationDate { parts.append(date.formatted(date: .abbreviated, time: .shortened)) }
        if item.fileSize > 0 { parts.append(ByteFormatter.string(item.fileSize)) }
        if let badge { parts.append(badge) }
        if showsSelection { parts.append(isSelected ? String(localized: "Selected for deletion") : String(localized: "Kept")) }
        return parts.joined(separator: ", ")
    }

    private func load(side: CGFloat) async {
        guard side > 0 else { return }
        let pixels = side * displayScale
        let options = PHImageRequestOptions()
        options.deliveryMode = .opportunistic
        options.resizeMode = .fast
        options.isNetworkAccessAllowed = true

        let manager = PhotoLibraryService.shared.imageManager
        let stream = AsyncStream<UIImage> { continuation in
            let requestID = manager.requestImage(
                for: item.asset,
                targetSize: CGSize(width: pixels, height: pixels),
                contentMode: .aspectFill,
                options: options
            ) { result, info in
                if let result { continuation.yield(result) }
                let degraded = (info?[PHImageResultIsDegradedKey] as? Bool) ?? false
                if !degraded { continuation.finish() }
            }
            continuation.onTermination = { _ in manager.cancelImageRequest(requestID) }
        }
        for await result in stream {
            withAnimation(.easeOut(duration: 0.15)) { image = result }
        }
    }
}
