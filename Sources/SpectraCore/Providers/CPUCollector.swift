import Darwin
import Foundation

/// Total and per-core CPU load from Mach tick counters.
///
/// Source: `host_statistics(HOST_CPU_LOAD_INFO)` for the machine total and
/// `host_processor_info(PROCESSOR_CPU_LOAD_INFO)` for each core. Both return cumulative
/// ticks since boot in four buckets (user, system, idle, nice), so load is the delta
/// between consecutive samples normalised by the total delta. The very first sample
/// reports `.warmingUp` rather than a since-boot average, which would be misleading.
public final class CPUCollector {
    private var previousTotal: [UInt32]?
    private var previousPerCore: [[UInt32]]?
    private var previousTime: Date?

    public init() {}

    public func reset() {
        previousTotal = nil
        previousPerCore = nil
        previousTime = nil
    }

    public func sample(at now: Date) -> Availability<CPUSample> {
        guard let total = Self.readTotalTicks() else {
            return .unavailable(.collectionFailed("host_statistics returned no CPU sample"))
        }
        let perCore = Self.readPerCoreTicks()

        defer {
            previousTotal = total
            previousPerCore = perCore
            previousTime = now
        }

        guard let prevTotal = previousTotal, let prevTime = previousTime else {
            return .unavailable(.warmingUp)
        }
        let interval = now.timeIntervalSince(prevTime)
        guard interval > 0 else { return .unavailable(.warmingUp) }

        guard let totalLoad = Self.load(from: prevTotal, to: total) else {
            return .unavailable(.warmingUp)
        }

        var coreLoads: [CPULoad] = []
        if let prevCores = previousPerCore, let cores = perCore, prevCores.count == cores.count {
            coreLoads = zip(prevCores, cores).compactMap { Self.load(from: $0, to: $1) }
        }

        return .available(
            CPUSample(
                total: totalLoad,
                perCore: coreLoads,
                interval: interval,
                loadAverage: Self.loadAverage()
            )
        )
    }

    // MARK: - Tick maths

    /// Normalises a tick delta into fractions that sum to 1. Returns nil when the
    /// counters did not advance (or went backwards), so callers can stay in warm-up
    /// instead of dividing by zero.
    static func load(from previous: [UInt32], to current: [UInt32]) -> CPULoad? {
        guard previous.count == 4, current.count == 4 else { return nil }
        var deltas = [Double](repeating: 0, count: 4)
        for i in 0..<4 {
            // Ticks are unsigned and wrap; a backwards move means a reset, not negative work.
            guard current[i] >= previous[i] else { return nil }
            deltas[i] = Double(current[i] - previous[i])
        }
        let sum = deltas.reduce(0, +)
        guard sum > 0 else { return nil }
        return CPULoad(
            user: deltas[Int(CPU_STATE_USER)] / sum,
            system: deltas[Int(CPU_STATE_SYSTEM)] / sum,
            nice: deltas[Int(CPU_STATE_NICE)] / sum,
            idle: deltas[Int(CPU_STATE_IDLE)] / sum
        )
    }

    // MARK: - Kernel reads

    private static func readTotalTicks() -> [UInt32]? {
        var size = mach_msg_type_number_t(
            MemoryLayout<host_cpu_load_info_data_t>.size / MemoryLayout<integer_t>.size
        )
        var info = host_cpu_load_info_data_t()
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(size)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &size)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        return [info.cpu_ticks.0, info.cpu_ticks.1, info.cpu_ticks.2, info.cpu_ticks.3]
    }

    private static func readPerCoreTicks() -> [[UInt32]]? {
        var coreCount: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0

        let result = host_processor_info(
            mach_host_self(), PROCESSOR_CPU_LOAD_INFO, &coreCount, &info, &infoCount
        )
        guard result == KERN_SUCCESS, let info else { return nil }
        defer {
            vm_deallocate(
                mach_task_self_,
                vm_address_t(bitPattern: info),
                vm_size_t(Int(infoCount) * MemoryLayout<integer_t>.stride)
            )
        }

        let statesPerCore = Int(CPU_STATE_MAX)
        var cores: [[UInt32]] = []
        cores.reserveCapacity(Int(coreCount))
        for core in 0..<Int(coreCount) {
            let base = core * statesPerCore
            guard base + 3 < Int(infoCount) else { break }
            cores.append([
                UInt32(bitPattern: info[base + Int(CPU_STATE_USER)]),
                UInt32(bitPattern: info[base + Int(CPU_STATE_SYSTEM)]),
                UInt32(bitPattern: info[base + Int(CPU_STATE_IDLE)]),
                UInt32(bitPattern: info[base + Int(CPU_STATE_NICE)]),
            ])
        }
        // Reorder to the canonical [user, system, idle, nice] index layout used above.
        return cores.map { [$0[0], $0[1], $0[2], $0[3]] }
    }

    private static func loadAverage() -> [Double]? {
        var averages = [Double](repeating: 0, count: 3)
        guard getloadavg(&averages, 3) == 3 else { return nil }
        return averages
    }
}
