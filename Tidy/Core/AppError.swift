import Foundation
import os

/// Single error type surfaced to the UI. Every service maps its failures into one of these cases
/// so screens can show a consistent, human-readable message.
enum AppError: LocalizedError, Equatable {
    case photoAccessDenied
    case assetUnavailable
    case iCloudDownloadFailed
    case encodingFailed(String)
    case notEnoughStorage(required: Int64)
    case userCancelled
    case cancelled
    case unsupportedMedia
    case saveFailed(String)
    case deleteFailed(String)
    case underlying(String)

    var errorDescription: String? {
        switch self {
        case .photoAccessDenied:
            return String(localized: "Tidy needs access to your photo library. You can allow it in Settings.")
        case .assetUnavailable:
            return String(localized: "This item is no longer available in your library.")
        case .iCloudDownloadFailed:
            return String(localized: "The original couldn’t be downloaded from iCloud. Check your connection and try again.")
        case .encodingFailed(let detail):
            return String(localized: "Compression failed: \(detail)")
        case .notEnoughStorage(let required):
            return String(localized: "Not enough free space. About \(ByteFormatter.string(required)) is needed.")
        case .userCancelled:
            return String(localized: "The request was declined.")
        case .cancelled:
            return String(localized: "The operation was cancelled.")
        case .unsupportedMedia:
            return String(localized: "This file type isn’t supported.")
        case .saveFailed(let detail):
            return String(localized: "Couldn’t save to your library: \(detail)")
        case .deleteFailed(let detail):
            return String(localized: "Couldn’t delete the items: \(detail)")
        case .underlying(let detail):
            return detail
        }
    }

    /// Maps arbitrary errors (PhotoKit, AVFoundation, cancellation) into `AppError`.
    static func wrap(_ error: Error) -> AppError {
        if let app = error as? AppError { return app }
        if error is CancellationError { return .cancelled }
        let ns = error as NSError
        // PHPhotosError.userCancelled == 3072 — the user tapped "Don't Allow" on the system sheet.
        if ns.domain == "PHPhotosErrorDomain" && ns.code == 3072 { return .userCancelled }
        if ns.domain == NSCocoaErrorDomain && ns.code == NSUserCancelledError { return .userCancelled }
        return .underlying(ns.localizedDescription)
    }
}

enum Log {
    private static let subsystem = Bundle.main.bundleIdentifier ?? "com.yourcompany.tidy"
    static let app = Logger(subsystem: subsystem, category: "app")
    static let scan = Logger(subsystem: subsystem, category: "scan")
    static let photos = Logger(subsystem: subsystem, category: "photos")
    static let compression = Logger(subsystem: subsystem, category: "compression")
    static let metrics = Logger(subsystem: subsystem, category: "metrics")
}
