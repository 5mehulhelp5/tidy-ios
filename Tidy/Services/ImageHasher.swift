import CoreGraphics
import Foundation
import Vision

/// Perceptual fingerprints used to find duplicate and similar photos.
enum ImageHasher {
    /// 64-bit difference hash (dHash). Robust to resizing, re-compression and small color shifts;
    /// two copies of the same photo typically differ by 0–3 bits.
    static func differenceHash(_ image: CGImage) -> UInt64? {
        let width = 9, height = 8
        var pixels = [UInt8](repeating: 0, count: width * height)
        let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(),
                bitmapInfo: CGImageAlphaInfo.none.rawValue
            ) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        return differenceHash(grayscale9x8: pixels)
    }

    /// dHash over a 9×8 row-major grayscale buffer: bit = left pixel brighter than right pixel.
    static func differenceHash(grayscale9x8 pixels: [UInt8]) -> UInt64 {
        precondition(pixels.count == 72, "dHash needs a 9×8 buffer")
        var hash: UInt64 = 0
        var bit: UInt64 = 1
        for row in 0..<8 {
            for column in 0..<8 {
                if pixels[row * 9 + column] > pixels[row * 9 + column + 1] {
                    hash |= bit
                }
                bit <<= 1
            }
        }
        return hash
    }

    @inline(__always)
    static func hammingDistance(_ a: UInt64, _ b: UInt64) -> Int {
        (a ^ b).nonzeroBitCount
    }

    /// Vision embedding used to compare visually similar (not identical) photos, e.g. bursts.
    /// Returns `nil` where Vision is unavailable (some simulators); callers fall back to dHash.
    static func featurePrint(_ image: CGImage) -> VNFeaturePrintObservation? {
        let request = VNGenerateImageFeaturePrintRequest()
        request.revision = VNGenerateImageFeaturePrintRequestRevision2
        request.imageCropAndScaleOption = .scaleFill
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do {
            try handler.perform([request])
            return request.results?.first
        } catch {
            Log.scan.debug("Feature print failed: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    static func distance(_ a: VNFeaturePrintObservation, _ b: VNFeaturePrintObservation) -> Float? {
        var distance: Float = 0
        do {
            try a.computeDistance(&distance, to: b)
            return distance
        } catch {
            return nil
        }
    }
}
