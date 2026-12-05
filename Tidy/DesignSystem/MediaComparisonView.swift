import AVKit
import Photos
import SwiftUI

struct MediaComparisonView: View {
    let first: MediaItem
    let second: MediaItem
    let firstTitle: LocalizedStringKey
    let secondTitle: LocalizedStringKey

    @State private var playingSecond = false
    @State private var audio: [String: Bool] = [:]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.spacing) {
                if first.isVideo {
                    Picker("Video to preview", selection: $playingSecond) {
                        Text(firstTitle).tag(false)
                        Text(secondTitle).tag(true)
                    }
                    .pickerStyle(.segmented)
                    let item = playingSecond ? second : first
                    MediaPlaybackView(item: item) { audio[item.id] = $0 }
                        .id(item.id)
                        .frame(height: 280)
                    HStack(alignment: .top, spacing: 10) {
                        details(first, title: firstTitle)
                        details(second, title: secondTitle)
                    }
                } else {
                    Text("Pinch either photo to zoom.").font(.subheadline).foregroundStyle(.secondary)
                    HStack(alignment: .top, spacing: 10) {
                        photo(first, title: firstTitle)
                        photo(second, title: secondTitle)
                    }
                }
            }
            .padding()
        }
        .background(Color(.systemGroupedBackground))
    }

    private func photo(_ item: MediaItem, title: LocalizedStringKey) -> some View {
        VStack(spacing: 8) {
            MediaPlaybackView(item: item)
                .frame(height: 260)
            details(item, title: title)
        }
        .frame(maxWidth: .infinity)
    }

    private func details(_ item: MediaItem, title: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.headline)
            if item.fileSize > 0 {
                Text(ByteFormatter.string(item.fileSize))
            } else {
                Text("Size unavailable")
            }
            Text("\(item.pixelWidth) × \(item.pixelHeight)").monospacedDigit()
            if item.isVideo {
                switch audio[item.id] {
                case true?: Text("Has audio")
                case false?: Text("No audio")
                case nil: Text("Audio checked on preview")
                }
            }
        }
        .font(.footnote)
        .cardStyle(padding: 10)
        .accessibilityElement(children: .combine)
    }
}

struct MediaPlaybackView: View {
    let item: MediaItem
    var onAudio: (Bool) -> Void = { _ in }

    @State private var image: UIImage?
    @State private var player: AVPlayer?
    @State private var error: String?
    @State private var attempt = 0

    var body: some View {
        Group {
            if let player {
                VideoPlayer(player: player)
                    .accessibilityLabel("Video preview")
            } else if let image {
                ZoomablePhoto(image: image)
            } else if let error {
                VStack(spacing: 8) {
                    Text(error).font(.footnote).multilineTextAlignment(.center)
                    Button("Retry") { attempt += 1 }
                }
                .padding(8)
            } else {
                ProgressView("Loading preview…")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .task(id: attempt) { await load() }
        .onDisappear { player?.pause() }
    }

    private func load() async {
        error = nil
        do {
            if item.isVideo {
                let asset = try await PhotoLibraryService.shared.avAsset(for: item.asset)
                let tracks = try await asset.loadTracks(withMediaType: .audio)
                try Task.checkCancellation()
                onAudio(!tracks.isEmpty)
                player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
            } else {
                image = try await PhotoLibraryService.shared.previewImage(for: item.asset)
            }
        } catch {
            if !Task.isCancelled { self.error = AppError.wrap(error).localizedDescription }
        }
    }
}

private struct ZoomablePhoto: UIViewRepresentable {
    let image: UIImage

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIScrollView {
        let scroll = UIScrollView()
        scroll.minimumZoomScale = 1
        scroll.maximumZoomScale = 5
        scroll.delegate = context.coordinator
        let photo = context.coordinator.photo
        photo.contentMode = .scaleAspectFit
        photo.translatesAutoresizingMaskIntoConstraints = false
        photo.isAccessibilityElement = true
        photo.accessibilityLabel = String(localized: "Photo preview")
        scroll.addSubview(photo)
        NSLayoutConstraint.activate([
            photo.topAnchor.constraint(equalTo: scroll.contentLayoutGuide.topAnchor),
            photo.bottomAnchor.constraint(equalTo: scroll.contentLayoutGuide.bottomAnchor),
            photo.leadingAnchor.constraint(equalTo: scroll.contentLayoutGuide.leadingAnchor),
            photo.trailingAnchor.constraint(equalTo: scroll.contentLayoutGuide.trailingAnchor),
            photo.widthAnchor.constraint(equalTo: scroll.frameLayoutGuide.widthAnchor),
            photo.heightAnchor.constraint(equalTo: scroll.frameLayoutGuide.heightAnchor),
        ])
        let zoom = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.toggleZoom(_:)))
        zoom.numberOfTapsRequired = 2
        scroll.addGestureRecognizer(zoom)
        return scroll
    }

    func updateUIView(_ scroll: UIScrollView, context: Context) {
        if context.coordinator.photo.image !== image {
            context.coordinator.photo.image = image
            scroll.setZoomScale(1, animated: false)
        }
    }

    final class Coordinator: NSObject, UIScrollViewDelegate {
        let photo = UIImageView()

        func viewForZooming(in scrollView: UIScrollView) -> UIView? { photo }

        @objc func toggleZoom(_ gesture: UITapGestureRecognizer) {
            guard let scroll = gesture.view as? UIScrollView else { return }
            scroll.setZoomScale(scroll.zoomScale == 1 ? 2.5 : 1, animated: true)
        }
    }
}
