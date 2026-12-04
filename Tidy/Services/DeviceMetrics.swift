import Foundation
import Darwin
import os

/// System-wide memory picture from `host_statistics64` — the same numbers Xcode's memory gauge uses.
struct MemorySnapshot: Equatable, Sendable {
    let total: UInt64
    let free: UInt64
    let appMemory: UInt64
    let wired: UInt64
    let compressed: UInt64
    let cached: UInt64

    /// "Memory Used" the way Activity Monitor defines it: app memory + wired + compressed.
    var used: UInt64 { min(total, appMemory + wired + compressed) }
    var usedFraction: Double { total > 0 ? Double(used) / Double(total) : 0 }
}

/// Resource usage of *this* process — what Tidy itself costs the phone.
struct ProcessSnapshot: Equatable, Sendable {
    let footprint: UInt64
    /// How much more memory iOS will let this app allocate before it is terminated.
    let availableToApp: UInt64
    /// Sum over threads, may exceed 100 % on multi-core devices.
    let cpuPercent: Double
}

/// Low-level probes. Every call is cheap (microseconds) and safe to call from any thread.
final class DeviceMetricsProbe: @unchecked Sendable {
    private let host: mach_port_t = mach_host_self()
    private let pageSize: UInt64
    private let lock = NSLock()
    private var previousTicks: (user: UInt64, system: UInt64, idle: UInt64, nice: UInt64)?

    init() {
        var size: vm_size_t = 0
        if host_page_size(mach_host_self(), &size) == KERN_SUCCESS, size > 0 {
            pageSize = UInt64(size)
        } else {
            pageSize = UInt64(vm_kernel_page_size)
        }
    }

    func memory() -> MemorySnapshot? {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &stats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(host, HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else {
            Log.metrics.error("host_statistics64 failed: \(result)")
            return nil
        }
        let page = pageSize
        let internalPages = UInt64(stats.internal_page_count)
        let purgeable = UInt64(stats.purgeable_count)
        return MemorySnapshot(
            total: ProcessInfo.processInfo.physicalMemory,
            free: UInt64(stats.free_count) * page,
            appMemory: (internalPages > purgeable ? internalPages - purgeable : 0) * page,
            wired: UInt64(stats.wire_count) * page,
            compressed: UInt64(stats.compressor_page_count) * page,
            cached: (UInt64(stats.external_page_count) + purgeable) * page
        )
    }

    func process() -> ProcessSnapshot {
        ProcessSnapshot(
            footprint: footprint(),
            availableToApp: UInt64(os_proc_available_memory()),
            cpuPercent: processCPU()
        )
    }

    /// Whole-device CPU load between this call and the previous one (0…1). `nil` on the first call
    /// or if the kernel refuses the query.
    func systemCPULoad() -> Double? {
        var load = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info_data_t>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &load) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(host, HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }

        let current = (
            user: UInt64(load.cpu_ticks.0),
            system: UInt64(load.cpu_ticks.1),
            idle: UInt64(load.cpu_ticks.2),
            nice: UInt64(load.cpu_ticks.3)
        )
        lock.lock()
        let previous = previousTicks
        previousTicks = current
        lock.unlock()

        guard let previous else { return nil }
        let user = current.user &- previous.user
        let system = current.system &- previous.system
        let idle = current.idle &- previous.idle
        let nice = current.nice &- previous.nice
        let busy = user + system + nice
        let total = busy + idle
        guard total > 0 else { return nil }
        return min(1, max(0, Double(busy) / Double(total)))
    }

    // MARK: - Private

    private func footprint() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.stride / MemoryLayout<natural_t>.stride)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? UInt64(info.phys_footprint) : 0
    }

    private func processCPU() -> Double {
        var threadList: thread_act_array_t?
        var threadCount = mach_msg_type_number_t(0)
        guard task_threads(mach_task_self_, &threadList, &threadCount) == KERN_SUCCESS,
              let threads = threadList else { return 0 }
        defer {
            for index in 0..<Int(threadCount) {
                mach_port_deallocate(mach_task_self_, threads[index])
            }
            let size = vm_size_t(Int(threadCount) * MemoryLayout<thread_t>.stride)
            vm_deallocate(mach_task_self_, vm_address_t(bitPattern: threads), size)
        }

        var total: Double = 0
        for index in 0..<Int(threadCount) {
            var info = thread_basic_info()
            var count = mach_msg_type_number_t(MemoryLayout<thread_basic_info_data_t>.stride / MemoryLayout<integer_t>.stride)
            let result = withUnsafeMutablePointer(to: &info) { pointer in
                pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                    thread_info(threads[index], thread_flavor_t(THREAD_BASIC_INFO), $0, &count)
                }
            }
            guard result == KERN_SUCCESS, info.flags & TH_FLAGS_IDLE == 0 else { continue }
            total += Double(info.cpu_usage) / Double(TH_USAGE_SCALE) * 100
        }
        return total
    }
}
