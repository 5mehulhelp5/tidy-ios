import AVFoundation
import CoreMedia
import Foundation
import VideoToolbox

enum VideoCompressionPreset: String, CaseIterable, Identifiable, Sendable {
    case high, balanced, small
    var id: String { rawValue }

    var title: String {
        switch self {
        case .high: return String(localized: "1080p")
        case .balanced: return String(localized: "720p")
        case .small: return String(localized: "540p")
        }
    }

    var detail: String {
        switch self {
        case .high: return String(localized: "Sharp on any screen. Big savings on 4K videos.")
        case .balanced: return String(localized: "Looks great on iPhone. Recommended.")
        case .small: return String(localized: "Smallest files, fine for messaging.")
        }
    }

    var maxLongSide: Int {
        switch self {
        case .high: return 1920
        case .balanced: return 1280
        case .small: return 960
        }
    }

    /// HEVC bitrate at the preset's full 16:9 resolution and ≤ 30 fps.
    var baseBitrate: Int {
        switch self {
        case .high: return 6_000_000
        case .balanced: return 3_000_000
        case .small: return 1_500_000
        }
    }
}

/// Everything the encoder needs, derived from the source and preset. Pure value → unit-testable.
struct VideoEncodePlan: Equatable, Sendable {
    let width: Int
    let height: Int
    let videoBitrate: Int
    let audioBitrate: Int
    let frameRate: Float

    func estimatedBytes(duration: TimeInterval) -> Int64 {
        guard duration.isFinite, duration > 0 else { return 0 }
        return Int64(Double(videoBitrate + audioBitrate) * duration / 8)
    }

    /// - Parameters are in the track's natural (unrotated) orientation.
    static func make(
        naturalWidth: Int,
        naturalHeight: Int,
        frameRate: Float,
        sourceBitrate: Float,
        isHDR: Bool,
        preset: VideoCompressionPreset
    ) -> VideoEncodePlan {
        let w = max(naturalWidth, 2), h = max(naturalHeight, 2)
        let scale = min(1, Double(preset.maxLongSide) / Double(max(w, h)))
        func even(_ value: Double) -> Int { max(2, Int(value.rounded()) & ~1) }
        let outWidth = even(Double(w) * scale)
        let outHeight = even(Double(h) * scale)

        let fps = frameRate > 0 ? frameRate : 30
        let fpsFactor = fps > 40 ? 1.5 : 1.0
        let hdrFactor = isHDR ? 1.25 : 1.0
        let referencePixels = Double(preset.maxLongSide * preset.maxLongSide * 9 / 16)
        let areaFactor = max(0.35, min(1, Double(outWidth * outHeight) / referencePixels))

        var bitrate = Double(preset.baseBitrate) * fpsFactor * hdrFactor * areaFactor
        if sourceBitrate > 0 {
            bitrate = min(bitrate, Double(sourceBitrate) * 0.7)
        }
        bitrate = max(bitrate, 400_000)

        return VideoEncodePlan(
            width: outWidth,
            height: outHeight,
            videoBitrate: Int(bitrate),
            audioBitrate: 128_000,
            frameRate: fps
        )
    }
}

struct VideoCompressionOutput: Sendable {
    let url: URL
    let bytes: Int64
}

/// HEVC re-encoder built on AVAssetReader/AVAssetWriter, with explicit bitrate control.
/// HDR (HLG / Dolby Vision 8.4 / PQ) sources are kept HDR through a 10-bit Main10 pipeline.
struct VideoCompressor: Sendable {
    let library: PhotoLibraryService
    let storage = StorageService()

    init(library: PhotoLibraryService = .shared) {
        self.library = library
    }

    /// Size estimate shown before compressing.
    func estimate(for item: MediaItem, preset: VideoCompressionPreset) -> Int64 {
        let plan = VideoEncodePlan.make(
            naturalWidth: item.pixelWidth,
            naturalHeight: item.pixelHeight,
            frameRate: 30,
            sourceBitrate: item.duration > 0 ? Float(Double(item.fileSize) * 8 / item.duration) : 0,
            isHDR: false,
            preset: preset
        )
        return min(item.fileSize, plan.estimatedBytes(duration: item.duration))
    }

    func compress(
        item: MediaItem,
        preset: VideoCompressionPreset,
        keepLocation: Bool,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> VideoCompressionOutput {
        let asset = try await library.avAsset(for: item.asset)
        return try await compress(asset: asset, preset: preset, keepLocation: keepLocation, progress: progress)
    }

    func compress(
        asset: AVAsset,
        preset: VideoCompressionPreset,
        keepLocation: Bool,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> VideoCompressionOutput {
        let flag = CancellationFlag()
        return try await withTaskCancellationHandler {
            try await run(asset: asset, preset: preset, keepLocation: keepLocation, flag: flag, progress: progress)
        } onCancel: {
            flag.cancel()
        }
    }

    // MARK: - Pipeline

    private func run(
        asset: AVAsset,
        preset: VideoCompressionPreset,
        keepLocation: Bool,
        flag: CancellationFlag,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> VideoCompressionOutput {
        try Task.checkCancellation()

        guard let videoTrack = try await asset.loadTracks(withMediaType: .video).first else {
            throw AppError.unsupportedMedia
        }
        let audioTrack = try await asset.loadTracks(withMediaType: .audio).first
        let naturalSize = try await videoTrack.load(.naturalSize)
        let transform = try await videoTrack.load(.preferredTransform)
        let frameRate = try await videoTrack.load(.nominalFrameRate)
        let dataRate = try await videoTrack.load(.estimatedDataRate)
        let descriptions = try await videoTrack.load(.formatDescriptions)
        let duration = try await asset.load(.duration)
        let sourceMetadata = try await asset.load(.metadata)
        try Task.checkCancellation()

        let transfer = descriptions.first.flatMap {
            CMFormatDescriptionGetExtension($0, extensionKey: kCMFormatDescriptionExtension_TransferFunction)
        } as? String
        let isPQ = transfer == (kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String)
        let isHLG = transfer == (kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String)
        let isHDR = isPQ || isHLG

        let plan = VideoEncodePlan.make(
            naturalWidth: Int(abs(naturalSize.width)),
            naturalHeight: Int(abs(naturalSize.height)),
            frameRate: frameRate,
            sourceBitrate: dataRate,
            isHDR: isHDR,
            preset: preset
        )
        let durationSeconds = max(CMTimeGetSeconds(duration), 0.001)
        try storage.ensureSpace(for: plan.estimatedBytes(duration: durationSeconds))

        let outputURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("tidy-\(UUID().uuidString)")
            .appendingPathExtension("mov")
        var keepOutput = false
        defer {
            if !keepOutput { try? FileManager.default.removeItem(at: outputURL) }
        }
        let reader = try AVAssetReader(asset: asset)
        let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mov)
        writer.shouldOptimizeForNetworkUse = true
        writer.metadata = keepLocation ? sourceMetadata : sourceMetadata.filter { !Self.isLocation($0) }

        // Video
        var videoSettings = Self.videoSettings(plan: plan, codec: .hevc, isHDR: isHDR, isPQ: isPQ)
        #if targetEnvironment(simulator)
        let useHEVC = isHDR
        #else
        let useHEVC = true
        #endif
        if !useHEVC || !writer.canApply(outputSettings: videoSettings, forMediaType: .video) {
            guard !isHDR else { throw AppError.encodingFailed(String(localized: "HDR encoding isn’t supported on this device.")) }
            Log.compression.notice("HEVC unavailable, falling back to H.264")
            videoSettings = Self.videoSettings(plan: plan, codec: .h264, isHDR: false, isPQ: false)
        }
        let pixelFormat = isHDR
            ? kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange
            : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        let videoOutput = AVAssetReaderTrackOutput(
            track: videoTrack,
            outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: pixelFormat]
        )
        videoOutput.alwaysCopiesSampleData = false
        let videoInput = AVAssetWriterInput(mediaType: .video, outputSettings: videoSettings)
        videoInput.expectsMediaDataInRealTime = false
        let outputSize = CGSize(width: plan.width, height: plan.height)
        let sourceBounds = CGRect(origin: .zero, size: naturalSize).applying(transform)
        let outputBounds = CGRect(origin: .zero, size: outputSize).applying(transform)
        var outputTransform = transform
        outputTransform.tx += sourceBounds.minX - outputBounds.minX
        outputTransform.ty += sourceBounds.minY - outputBounds.minY
        videoInput.transform = outputTransform

        guard reader.canAdd(videoOutput), writer.canAdd(videoInput) else {
            throw AppError.encodingFailed(String(localized: "The video track can’t be re-encoded."))
        }
        reader.add(videoOutput)
        writer.add(videoInput)

        // Audio (re-encoded to stereo AAC 128 kbps)
        var pairs: [(AVAssetWriterInput, AVAssetReaderOutput, Bool)] = [(videoInput, videoOutput, true)]
        if let audioTrack {
            let layout = Self.stereoLayoutData()
            let audioOutput = AVAssetReaderTrackOutput(track: audioTrack, outputSettings: [
                AVFormatIDKey: kAudioFormatLinearPCM,
                AVSampleRateKey: 44_100,
                AVNumberOfChannelsKey: 2,
                AVChannelLayoutKey: layout,
                AVLinearPCMBitDepthKey: 16,
                AVLinearPCMIsFloatKey: false,
                AVLinearPCMIsBigEndianKey: false,
                AVLinearPCMIsNonInterleaved: false,
            ])
            audioOutput.alwaysCopiesSampleData = false
            let audioInput = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 44_100,
                AVNumberOfChannelsKey: 2,
                AVChannelLayoutKey: layout,
                AVEncoderBitRateKey: plan.audioBitrate,
            ])
            audioInput.expectsMediaDataInRealTime = false
            if reader.canAdd(audioOutput), writer.canAdd(audioInput) {
                reader.add(audioOutput)
                writer.add(audioInput)
                pairs.append((audioInput, audioOutput, false))
            } else {
                throw AppError.encodingFailed(String(localized: "The audio track can’t be re-encoded."))
            }
        }

        guard writer.startWriting() else {
            throw AppError.encodingFailed(writer.error?.localizedDescription ?? "writer")
        }
        guard reader.startReading() else {
            writer.cancelWriting()
            throw AppError.encodingFailed(reader.error?.localizedDescription ?? "reader")
        }
        writer.startSession(atSourceTime: .zero)

        let throttle = ProgressThrottle()
        let appendFailed = CancellationFlag()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let group = DispatchGroup()
            for (index, pair) in pairs.enumerated() {
                let (input, output, reportsProgress) = pair
                let queue = DispatchQueue(label: "tidy.video.pump.\(index)", qos: .userInitiated)
                group.enter()
                Self.pump(input: input, output: output, queue: queue, appendFailed: appendFailed, shouldStop: {
                    flag.isCancelled || appendFailed.isCancelled || reader.status == .failed || writer.status != .writing
                }, canFinish: { writer.status == .writing }) { time in
                    guard reportsProgress, throttle.shouldEmit() else { return }
                    progress(min(0.99, max(0, CMTimeGetSeconds(time) / durationSeconds)))
                } completion: {
                    group.leave()
                }
            }
            group.notify(queue: .global(qos: .userInitiated)) { continuation.resume() }
        }

        func discard() {
            reader.cancelReading()
            writer.cancelWriting()
        }

        if flag.isCancelled {
            discard()
            throw AppError.cancelled
        }
        if reader.status == .failed {
            let message = reader.error?.localizedDescription ?? "read"
            discard()
            throw AppError.encodingFailed(message)
        }
        if writer.status == .failed {
            let message = writer.error?.localizedDescription ?? "write"
            discard()
            throw AppError.encodingFailed(message)
        }
        if appendFailed.isCancelled {
            discard()
            throw AppError.encodingFailed(String(localized: "A media frame couldn’t be written."))
        }

        await writer.finishWriting()
        try Task.checkCancellation()
        guard writer.status == .completed else {
            let message = writer.error?.localizedDescription ?? "finish"
            throw AppError.encodingFailed(message)
        }

        let attributes = try FileManager.default.attributesOfItem(atPath: outputURL.path)
        guard let bytes = (attributes[.size] as? NSNumber)?.int64Value, bytes > 0 else {
            throw AppError.encodingFailed(String(localized: "The encoder produced an empty file."))
        }
        keepOutput = true
        progress(1)
        Log.compression.info("Video compressed to \(bytes) bytes")
        return VideoCompressionOutput(url: outputURL, bytes: bytes)
    }

    // MARK: - Helpers

    private static func pump(
        input: AVAssetWriterInput,
        output: AVAssetReaderOutput,
        queue: DispatchQueue,
        appendFailed: CancellationFlag,
        shouldStop: @escaping () -> Bool,
        canFinish: @escaping () -> Bool,
        onSample: @escaping (CMTime) -> Void,
        completion: @escaping () -> Void
    ) {
        let once = ResumeOnce()
        let watchdog = DispatchSource.makeTimerSource(queue: queue)
        func finish() {
            guard once.claim() else { return }
            watchdog.setEventHandler(handler: nil)
            watchdog.cancel()
            if canFinish() { input.markAsFinished() }
            completion()
        }
        // A writer that stops accepting samples may never invoke its readiness callback again.
        watchdog.schedule(deadline: .now() + .milliseconds(200), repeating: .milliseconds(200))
        watchdog.setEventHandler { if shouldStop() { finish() } }
        input.requestMediaDataWhenReady(on: queue) {
            while input.isReadyForMoreMediaData {
                if shouldStop() { finish(); return }
                guard let buffer = output.copyNextSampleBuffer() else { finish(); return }
                onSample(CMSampleBufferGetPresentationTimeStamp(buffer))
                if !input.append(buffer) { appendFailed.cancel(); finish(); return }
            }
        }
        watchdog.resume()
    }

    private static func videoSettings(
        plan: VideoEncodePlan,
        codec: AVVideoCodecType,
        isHDR: Bool,
        isPQ: Bool
    ) -> [String: Any] {
        var compression: [String: Any] = [
            AVVideoAverageBitRateKey: codec == .h264 ? Int(Double(plan.videoBitrate) * 1.4) : plan.videoBitrate,
            AVVideoExpectedSourceFrameRateKey: Int(plan.frameRate.rounded()),
            AVVideoMaxKeyFrameIntervalKey: max(1, Int((plan.frameRate * 2).rounded())),
        ]
        if codec == .hevc {
            compression[AVVideoProfileLevelKey] = isHDR
                ? kVTProfileLevel_HEVC_Main10_AutoLevel as String
                : kVTProfileLevel_HEVC_Main_AutoLevel as String
        } else {
            compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel
        }

        let color: [String: Any] = isHDR
            ? [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020,
                AVVideoTransferFunctionKey: isPQ ? AVVideoTransferFunction_SMPTE_ST_2084_PQ : AVVideoTransferFunction_ITU_R_2100_HLG,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020,
            ]
            : [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ]

        return [
            AVVideoCodecKey: codec,
            AVVideoWidthKey: plan.width,
            AVVideoHeightKey: plan.height,
            AVVideoScalingModeKey: AVVideoScalingModeResizeAspectFill,
            AVVideoColorPropertiesKey: color,
            AVVideoCompressionPropertiesKey: compression,
        ]
    }

    private static func stereoLayoutData() -> Data {
        var layout = AudioChannelLayout()
        layout.mChannelLayoutTag = kAudioChannelLayoutTag_Stereo
        return Data(bytes: &layout, count: MemoryLayout<AudioChannelLayout>.size)
    }

    private static func isLocation(_ item: AVMetadataItem) -> Bool {
        item.commonKey == .commonKeyLocation
            || item.identifier == .commonIdentifierLocation
            || item.identifier == .quickTimeMetadataLocationISO6709
    }
}
