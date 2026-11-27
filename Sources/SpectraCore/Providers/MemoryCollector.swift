import Darwin
import Foundation

/// Memory statistics from `host_statistics64(HOST_VM_INFO64)`, pressure from
/// `kern.memorystatus_vm_pressure_level`, swap from `vm.swapusage`.
///
/// Page counts are multiplied by `host_page_size()`, never a hardcoded constant: this is
/// 16384 on Apple Silicon and 4096 on Intel. Verified against `vm_stat` on an M4 Pro
/// (wired 1352920 pages read here vs 1352921 reported by `vm_stat` one sample later).
public final class MemoryCollector {
    private var swapInRate = RateTracker()
    private var swapOutRate = RateTracker()

    public init() {}

    public func reset() {
        swapInRate.reset()
        swapOutRate.reset()
    }

    public func sample(at now: Date) -> MemorySample {
        let page = Sys.pageSize
        let total = Sys.physicalMemory

        guard let vm = Self.readVMStatistics() else {
            // Extremely unlikely; report zeroed page data but keep pressure honest.
            return MemorySample(
                total: total, free: 0, active: 0, inactive: 0, speculative: 0,
                wired: 0, compressed: 0, appMemory: 0, cachedFiles: 0, used: 0,
                pressureLevel: .unavailable(.collectionFailed("host_statistics64 failed")),
                freePercentage: .unavailable(.collectionFailed("host_statistics64 failed")),
                pageIns: 0, pageOuts: 0, swapIns: 0, swapOuts: 0,
                compressions: 0, decompressions: 0,
                swapInRate: .unavailable(.collectionFailed("host_statistics64 failed")),
                swapOutRate: .unavailable(.collectionFailed("host_statistics64 failed"))
            )
        }

        let free = UInt64(vm.free_count) * page
        let active = UInt64(vm.active_count) * page
        let inactive = UInt64(vm.inactive_count) * page
        let speculative = UInt64(vm.speculative_count) * page
        let wired = UInt64(vm.wire_count) * page
        let compressed = UInt64(vm.compressor_page_count) * page
        let purgeable = UInt64(vm.purgeable_count) * page
        let external = UInt64(vm.external_page_count) * page
        let internalPages = UInt64(vm.internal_page_count) * page

        // Activity Monitor's published breakdown, as closely as public counters allow:
        //   App Memory   = internal (anonymous) pages minus purgeable
        //   Cached Files = file-backed pages plus purgeable
        //   Memory Used  = App + Wired + Compressed
        // Documented as an approximation in METRICS.md; Apple does not publish the exact
        // formula behind Activity Monitor's figures.
        let appMemory = internalPages >= purgeable ? internalPages - purgeable : internalPages
        let cachedFiles = external + purgeable
        let used = appMemory + wired + compressed

        let swapIns = vm.swapins
        let swapOuts = vm.swapouts

        return MemorySample(
            total: total,
            free: free,
            active: active,
            inactive: inactive,
            speculative: speculative,
            wired: wired,
            compressed: compressed,
            appMemory: appMemory,
            cachedFiles: cachedFiles,
            used: used,
            pressureLevel: Self.readPressureLevel(),
            freePercentage: Sys.memoryStatusLevel.map { .available(Double($0)) }
                ?? .unavailable(.notSupported("kern.memorystatus_level unavailable")),
            pageIns: vm.pageins,
            pageOuts: vm.pageouts,
            swapIns: swapIns,
            swapOuts: swapOuts,
            compressions: vm.compressions,
            decompressions: vm.decompressions,
            swapInRate: swapInRate.rate(for: swapIns, at: now),
            swapOutRate: swapOutRate.rate(for: swapOuts, at: now)
        )
    }

    public func sampleSwap() -> Availability<SwapSample> {
        guard let usage = Sys.value("vm.swapusage", as: xsw_usage.self) else {
            return .unavailable(.notSupported("vm.swapusage unavailable"))
        }
        return .available(
            SwapSample(
                total: usage.xsu_total,
                used: usage.xsu_used,
                free: usage.xsu_avail,
                encrypted: usage.xsu_encrypted != 0
            )
        )
    }

    // MARK: - Kernel reads

    static func readPressureLevel() -> Availability<MemoryPressureLevel> {
        guard let raw = Sys.memoryPressureRaw else {
            return .unavailable(.notSupported("kern.memorystatus_vm_pressure_level unavailable"))
        }
        guard let level = MemoryPressureLevel(rawValue: Int(raw)) else {
            return .unavailable(.collectionFailed("Unrecognised pressure level \(raw)"))
        }
        return .available(level)
    }

    private static func readVMStatistics() -> vm_statistics64_data_t? {
        var size = mach_msg_type_number_t(
            MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size
        )
        var stats = vm_statistics64_data_t()
        let result = withUnsafeMutablePointer(to: &stats) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(size)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &size)
            }
        }
        return result == KERN_SUCCESS ? stats : nil
    }
}
