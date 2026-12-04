import Foundation
import Observation
import UIKit

enum MemoryPressureLevel: String, Sendable {
    case normal, warning, critical

    var title: String {
        switch self {
        case .normal: return String(localized: "Normal")
        case .warning: return String(localized: "Elevated")
        case .critical: return String(localized: "Critical")
        }
    }
}

struct MetricSample: Identifiable, Equatable, Sendable {
    let id = UUID()
    let date: Date
    let memoryUsedFraction: Double
    let systemCPU: Double?
    let appCPU: Double
}

/// Live, observable view of device health. Polls once per second while at least one screen is
/// subscribed, and listens for thermal, power and memory-pressure notifications.
@MainActor
@Observable
final class MetricsMonitor {
    private(set) var memory: MemorySnapshot?
    private(set) var process: ProcessSnapshot?
    private(set) var systemCPU: Double?
    private(set) var storage: StorageSnapshot = .empty
    private(set) var thermalState: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState
    private(set) var isLowPowerMode: Bool = ProcessInfo.processInfo.isLowPowerModeEnabled
    private(set) var batteryLevel: Float = -1
    private(set) var batteryState: UIDevice.BatteryState = .unknown
    private(set) var pressure: MemoryPressureLevel = .normal
    private(set) var history: [MetricSample] = []

    @ObservationIgnored private let probe = DeviceMetricsProbe()
    @ObservationIgnored private let storageService = StorageService()
    @ObservationIgnored private var pollTask: Task<Void, Never>?
    @ObservationIgnored private var subscribers = 0
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var pressureSource: DispatchSourceMemoryPressure?
    @ObservationIgnored private let historyLimit = 60

    init() {
        UIDevice.current.isBatteryMonitoringEnabled = true
        installObservers()
        refresh()
    }

    /// Call from `onAppear`. Balanced by `unsubscribe()`.
    func subscribe() {
        subscribers += 1
        guard pollTask == nil else { return }
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.refresh()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    func unsubscribe() {
        subscribers = max(0, subscribers - 1)
        if subscribers == 0 {
            pollTask?.cancel()
            pollTask = nil
        }
    }

    func refresh() {
        memory = probe.memory()
        process = probe.process()
        if let load = probe.systemCPULoad() { systemCPU = load }
        storage = storageService.snapshot()
        thermalState = ProcessInfo.processInfo.thermalState
        isLowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
        batteryLevel = UIDevice.current.batteryLevel
        batteryState = UIDevice.current.batteryState

        let sample = MetricSample(
            date: .now,
            memoryUsedFraction: memory?.usedFraction ?? 0,
            systemCPU: systemCPU,
            appCPU: process?.cpuPercent ?? 0
        )
        history.append(sample)
        if history.count > historyLimit { history.removeFirst(history.count - historyLimit) }
    }

    func healthScore(reclaimableBytes: Int64) -> HealthScore {
        HealthScore.compute(
            storageFreeFraction: storage.freeFraction,
            memoryUsedFraction: memory?.usedFraction,
            thermal: HealthScore.Thermal(thermalState),
            reclaimableBytes: reclaimableBytes,
            totalStorageBytes: storage.totalBytes
        )
    }

    // MARK: - Observers

    private func installObservers() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.thermalState = ProcessInfo.processInfo.thermalState }
        })
        observers.append(center.addObserver(
            forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.isLowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled }
        })
        observers.append(center.addObserver(
            forName: UIDevice.batteryLevelDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.batteryLevel = UIDevice.current.batteryLevel }
        })
        observers.append(center.addObserver(
            forName: UIDevice.batteryStateDidChangeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.batteryState = UIDevice.current.batteryState }
        })

        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let event = self.pressureSource?.data else { return }
                if event.contains(.critical) { self.pressure = .critical }
                else if event.contains(.warning) { self.pressure = .warning }
                else { self.pressure = .normal }
            }
        }
        source.resume()
        pressureSource = source
    }
}

extension ProcessInfo.ThermalState {
    var title: String {
        switch self {
        case .nominal: return String(localized: "Cool")
        case .fair: return String(localized: "Warm")
        case .serious: return String(localized: "Hot — throttling")
        case .critical: return String(localized: "Critical")
        @unknown default: return String(localized: "Unknown")
        }
    }
}
