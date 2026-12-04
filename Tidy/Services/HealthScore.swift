import Foundation

/// A 0–100 "phone health" score built from signals that actually affect how an iPhone feels:
/// free storage (iOS slows down and purges caches when storage is nearly full), memory pressure,
/// thermal state (iOS throttles the CPU when hot) and reclaimable clutter.
struct HealthScore: Equatable, Sendable {
    let value: Int
    let storagePoints: Int
    let memoryPoints: Int
    let thermalPoints: Int
    let clutterPoints: Int

    enum Grade: String, Sendable {
        case excellent, good, fair, poor

        var title: String {
            switch self {
            case .excellent: return String(localized: "Excellent")
            case .good: return String(localized: "Good")
            case .fair: return String(localized: "Fair")
            case .poor: return String(localized: "Needs attention")
            }
        }
    }

    var grade: Grade {
        switch value {
        case 85...: return .excellent
        case 70..<85: return .good
        case 50..<70: return .fair
        default: return .poor
        }
    }

    enum Thermal: Sendable {
        case nominal, fair, serious, critical

        init(_ state: ProcessInfo.ThermalState) {
            switch state {
            case .nominal: self = .nominal
            case .fair: self = .fair
            case .serious: self = .serious
            case .critical: self = .critical
            @unknown default: self = .fair
            }
        }
    }

    static func compute(
        storageFreeFraction: Double,
        memoryUsedFraction: Double?,
        thermal: Thermal,
        reclaimableBytes: Int64,
        totalStorageBytes: Int64
    ) -> HealthScore {
        // Storage: full marks at ≥ 25 % free, linear below that. (max 45)
        let free = min(max(storageFreeFraction, 0), 1)
        let storage = Int((min(free / 0.25, 1) * 45).rounded())

        // Memory: full marks ≤ 70 % used, 5 points at ≥ 95 %. Unknown → neutral 15. (max 20)
        let memory: Int
        if let used = memoryUsedFraction {
            let clamped = min(max(used, 0), 1)
            if clamped <= 0.70 { memory = 20 }
            else if clamped >= 0.95 { memory = 5 }
            else { memory = Int((20 - (clamped - 0.70) / 0.25 * 15).rounded()) }
        } else {
            memory = 15
        }

        // Thermal (max 20)
        let thermalPoints: Int
        switch thermal {
        case .nominal: thermalPoints = 20
        case .fair: thermalPoints = 15
        case .serious: thermalPoints = 6
        case .critical: thermalPoints = 0
        }

        // Clutter: 15 when nothing to reclaim, 0 when ≥ 5 % of the disk is reclaimable. (max 15)
        let clutter: Int
        if totalStorageBytes > 0 {
            let ratio = Double(max(reclaimableBytes, 0)) / Double(totalStorageBytes)
            clutter = Int((max(0, 1 - ratio / 0.05) * 15).rounded())
        } else {
            clutter = 15
        }

        return HealthScore(
            value: min(100, storage + memory + thermalPoints + clutter),
            storagePoints: storage,
            memoryPoints: memory,
            thermalPoints: thermalPoints,
            clutterPoints: clutter
        )
    }
}
