import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum ImageOutputFormat: String, CaseIterable, Identifiable, Sendable {
    case heic, jpeg
    var id: String { rawValue }

    var title: String {
        switch self {
        case .heic: return "HEIC"
        case .jpeg: return "JPEG"
        }
    }

    var utType: UTType { self == .heic ? .heic : .jpeg }
    var fileExtension: String { self == .heic ? "heic" : "jpg" }

    /// HEIC encoding needs hardware support; fall back to JPEG where it is missing (old simulators).
    static var isHEICEncodingSupported: Bool {
        let types = CGImageDestinationCopyTypeIdentifiers() as? [String] ?? []
        return types.contains(UTType.heic.identifier)
    }
}

enum ImageCompressionPreset: String, CaseIterable, Identifiable, Sendable {
    case high, balanced, maximum
    var id: String { rawValue }

    var title: String {
        switch self {
        case .high: return String(localized: "High quality")
        case .balanced: return String(localized: "Balanced")
        case .maximum: return String(localized: "Max savings")
        }
    }

    var detail: String {
        switch self {
        case .high: return String(localized: "Full resolution, visually lossless")
        case .balanced: return String(localized: "Up to 12 MP, great for viewing and sharing")
        case .maximum: return String(localized: "Up to 6 MP, smallest files")
        }
    }

    var quality: Double {
        switch self {
        case .high: return 0.82
        case .balanced: return 0.72
        case .maximum: return 0.6
        }
    }

    /// Longest side in pixels; `nil` keeps the original resolution.
    var maxPixelDimension: Int? {
        switch self {
        case .high: return nil
        case .balanced: return 4032   // 12 MP at 4:3
        case .maximum: return 2880    // ~6 MP at 4:3
        }
    }

    /// Rough expected output/input ratio for estimates before compressing.
    var estimatedRatio: Double {
        switch self {
        case .high: return 0.65
        case .balanced: return 0.45
        case .maximum: return 0.25
        }
    }
}

struct ImageCompressionSettings: Sendable {
    var quality: Double
    var maxPixelDimension: Int?
    var format: ImageOutputFormat
    var keepMetadata: Bool = true
    var keepLocation: Bool = true

    init(preset: ImageCompressionPreset, format: ImageOutputFormat, keepLocation: Bool) {
        self.quality = preset.quality
        self.maxPixelDimension = preset.maxPixelDimension
        self.format = format
        self.keepLocation = keepLocation
    }

    init(quality: Double, maxPixelDimension: Int?, format: ImageOutputFormat, keepMetadata: Bool = true, keepLocation: Bool = true) {
        self.quality = quality
        self.maxPixelDimension = maxPixelDimension
        self.format = format
        self.keepMetadata = keepMetadata
        self.keepLocation = keepLocation
    }
}

struct CompressedImage: Sendable {
    let data: Data
    let format: ImageOutputFormat
    let pixelWidth: Int
    let pixelHeight: Int
}

/// Re-encodes images with ImageIO. Downscaling uses `CGImageSourceCreateThumbnailAtIndex`, which
/// decodes directly at the target size, so a 48 MP photo never has to be fully decoded when
/// it is being reduced.
enum ImageCompressor {
    static func compressOffMain(_ data: Data, settings: ImageCompressionSettings) async throws -> CompressedImage {
        try Task.checkCancellation()
        return try compress(data, settings: settings)
    }

    static func compress(_ data: Data, settings: ImageCompressionSettings) throws -> CompressedImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0 else {
            throw AppError.unsupportedMedia
        }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
        let width = properties[kCGImagePropertyPixelWidth] as? Int ?? 0
        let height = properties[kCGImagePropertyPixelHeight] as? Int ?? 0
        let longSide = max(width, height)
        guard longSide > 0 else { throw AppError.unsupportedMedia }

        let targetLongSide = settings.maxPixelDimension.map { min($0, longSide) } ?? longSide
        let decodeOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: targetLongSide,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, decodeOptions as CFDictionary) else {
            throw AppError.encodingFailed(String(localized: "The image couldn’t be decoded."))
        }

        var format = settings.format
        if format == .heic && !ImageOutputFormat.isHEICEncodingSupported { format = .jpeg }

        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            output as CFMutableData, format.utType.identifier as CFString, 1, nil
        ) else {
            throw AppError.encodingFailed(String(localized: "\(format.title) encoding isn’t available."))
        }

        var destinationProperties = settings.keepMetadata
            ? metadata(from: properties, keepLocation: settings.keepLocation)
            : [:]
        destinationProperties[kCGImageDestinationLossyCompressionQuality] = min(max(settings.quality, 0), 1)
        // Pixels were already rotated upright by the thumbnail transform.
        destinationProperties[kCGImagePropertyOrientation] = 1

        CGImageDestinationAddImage(destination, image, destinationProperties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw AppError.encodingFailed(String(localized: "The encoder couldn’t finish."))
        }
        return CompressedImage(data: output as Data, format: format, pixelWidth: image.width, pixelHeight: image.height)
    }

    /// Copies EXIF/TIFF/IPTC (and optionally GPS) dictionaries, dropping fields that would be
    /// wrong after re-encoding (orientation, pixel dimensions, embedded thumbnails).
    static func metadata(from properties: [CFString: Any], keepLocation: Bool) -> [CFString: Any] {
        var result: [CFString: Any] = [:]
        if var exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any] {
            exif.removeValue(forKey: kCGImagePropertyExifPixelXDimension)
            exif.removeValue(forKey: kCGImagePropertyExifPixelYDimension)
            exif.removeValue(forKey: kCGImagePropertyExifSubjectArea)
            result[kCGImagePropertyExifDictionary] = exif
        }
        if var tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            tiff.removeValue(forKey: kCGImagePropertyTIFFOrientation)
            result[kCGImagePropertyTIFFDictionary] = tiff
        }
        if let iptc = properties[kCGImagePropertyIPTCDictionary] {
            result[kCGImagePropertyIPTCDictionary] = iptc
        }
        if keepLocation, let gps = properties[kCGImagePropertyGPSDictionary] {
            result[kCGImagePropertyGPSDictionary] = gps
        }
        if let profile = properties[kCGImagePropertyProfileName] {
            result[kCGImagePropertyProfileName] = profile
        }
        return result
    }
}
