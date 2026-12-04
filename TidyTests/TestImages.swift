import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Deterministic synthetic images for tests.
enum TestImages {
    /// Diagonal gradient with a few shapes; `variant` changes the content substantially.
    static func make(width: Int, height: Int, variant: Int = 0, noiseSeed: UInt64? = nil) -> CGImage {
        let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        let colors: [CGColor] = variant == 0
            ? [CGColor(red: 0.1, green: 0.2, blue: 0.9, alpha: 1), CGColor(red: 0.9, green: 0.9, blue: 0.2, alpha: 1)]
            : [CGColor(red: 0.9, green: 0.1, blue: 0.1, alpha: 1), CGColor(red: 0.1, green: 0.8, blue: 0.3, alpha: 1)]
        let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: [0, 1])!
        let start = variant == 0 ? CGPoint.zero : CGPoint(x: width, y: 0)
        let end = variant == 0 ? CGPoint(x: width, y: height) : CGPoint(x: 0, y: height)
        context.drawLinearGradient(gradient, start: start, end: end, options: [])

        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        if variant == 0 {
            context.fillEllipse(in: CGRect(x: width / 4, y: height / 4, width: width / 3, height: height / 3))
        } else {
            context.fill(CGRect(x: width / 2, y: height / 8, width: width / 3, height: height / 2))
        }

        if let seed = noiseSeed {
            var state = seed
            for _ in 0..<(width * height / 40) {
                state = state &* 6364136223846793005 &+ 1442695040888963407
                let x = Int(state >> 33) % width
                state = state &* 6364136223846793005 &+ 1442695040888963407
                let y = Int(state >> 33) % height
                let shade = CGFloat(state % 255) / 255
                context.setFillColor(CGColor(red: shade, green: 1 - shade, blue: shade / 2, alpha: 1))
                context.fill(CGRect(x: x, y: y, width: 2, height: 2))
            }
        }
        return context.makeImage()!
    }

    static func encode(_ image: CGImage, as type: UTType, quality: Double = 1) -> Data {
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data as CFMutableData, type.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        CGImageDestinationFinalize(destination)
        return data as Data
    }
}
