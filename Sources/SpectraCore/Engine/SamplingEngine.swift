import Darwin
import Foundation

/// Polling presets (AGENTS.md section 5).
public enum PollingPreset: String, Sendable, CaseIterable, Identifiable, Codable {
    case ultraFast, veryFast, fast, normal, balanced, activityMonitor, slow

    public var id: String { rawValue }

    public var interval: TimeInterval {
        switch self {
        case .ultraFast: 0.1
        case .veryFast: 0.25
        case .fast: 0.5
        case .normal: 1
        case .balanced: 2
        case .activityMonitor: 5
        case .slow: 10
        }
    }

    public var displayName: String {
        switch self {
        case .ultraFast: "Ultra Fast (100 ms)"
        case .veryFast: "Very Fast (250 ms)"
        case .fast: "Fast (500 ms)"
        case .normal: "Normal (1 s)"
        case .balanced: "Balanced (2 s)"
        case .activityMonitor: "Activity Monitor (5 s)"
        case .slow: "Slow (10 s)"
        }
    }

    /// Apple documents that raising Activity Monitor's update frequency can itself affect
    /// performance; the same is true here, and the UI says so.
    public var warnsAboutOverhead: Bool { interval < 0.5 }
}

/// Independent rates per category, because these metrics do not need the same frequency
/// (section 5). Process enumeration is by far the most expensive, so it defaults slower
/// than the cheap system counters.
public struct SamplingRates: Sendable, Equatable, Codable {
    public var system: TimeInterval
    public var processes: TimeInterval
    public var history: TimeInterval

    public static let `default` = SamplingRates(system: 1, processes: 2, history: 5)

    public init(system: TimeInterval, processes: TimeInterval, history: TimeInterval) {
        self.system = system
        self.processes = processes
        self.history = history
    }

    /// Clamped to a floor so a stuck slider cannot spin the sampler into a busy loop.
    public func clamped() -> SamplingRates {
        SamplingRates(
            system: Swift.max(0.1, system),
            processes: Swift.max(0.25, processes),
            history: Swift.max(1, history)
        )
    }
}

/// Owns every collector and performs sampling off the main thread.
///
/// All mutable interval state (previous tick counters, previous per-process CPU time)
/// lives inside this actor, so the collectors are never touched concurrently and no
/// locking is needed. Callers receive immutable `Sendable` snapshots.
public actor MetricsSampler {
    private let cpu = CPUCollector()
    private let memory = MemoryCollector()
    private let disk = DiskCollector()
    private let diskHealthCollector = DiskHealthCollector()
    private let network = NetworkCollector()
    private let gpu = GPUCollector()
    private let powerThermal = PowerThermalCollector()
    private let processes = ProcessCollector()
    private let sensors = SensorCollector()
    private let gpuProcesses = GPUProcessCollector()
    private let networkProcesses = NetworkProcessCollector()
    private let energyModel = EnergyModel()
    private let batteryHealthCollector = BatteryHealthCollector()
    private let assertionCollector = WakeAssertionCollector()

    private var lastSampleTime: Date?
    private var lastSensorTime: Date?
    private var cachedSensors: Availability<SensorSample> = .unavailable(.warmingUp)
    private var cachedBatteryHealth: Availability<BatteryHealth> = .unavailable(.warmingUp)
    private var cachedDiskHealth: Availability<DiskHealthSample> = .unavailable(.warmingUp)
    private var cachedAssertions: [WakeAssertion] = []
    private var lastBatteryTime: Date?
    private var lastDiskHealthTime: Date?
    private var lastAssertionTime: Date?
    /// Latest measured system power, used to anchor the energy model.
    private var systemPowerWatts: Double?

    /// Reading every SMC key costs a few hundred IOKit calls, which is wasteful at the
    /// system cadence, and sensors change slowly anyway.
    private static let sensorInterval: TimeInterval = 2
    /// Cycle count and capacity move over weeks; polling them often is pure waste.
    private static let batteryHealthInterval: TimeInterval = 60
    /// SMART/NVMe counters do not warrant a child-process launch at the normal cadence.
    private static let diskHealthInterval: TimeInterval = 300
    /// Assertions change when apps start and stop, so a few seconds is plenty.
    private static let assertionInterval: TimeInterval = 5

    public init() {}

    /// Collects one whole-machine snapshot.
    public func sampleSystem(at time: Date = Date()) -> SystemSnapshot {
        detectTimeDiscontinuity(at: time)

        if lastSensorTime.map({ time.timeIntervalSince($0) >= Self.sensorInterval }) ?? true {
            cachedSensors = sensors.sample()
            lastSensorTime = time
            systemPowerWatts = cachedSensors.value?.systemPower.value
        }

        if lastBatteryTime.map({ time.timeIntervalSince($0) >= Self.batteryHealthInterval }) ?? true {
            cachedBatteryHealth = batteryHealthCollector.sample()
            lastBatteryTime = time
        }
        if lastDiskHealthTime.map({ time.timeIntervalSince($0) >= Self.diskHealthInterval }) ?? true {
            cachedDiskHealth = diskHealthCollector.sample()
            lastDiskHealthTime = time
        }
        if lastAssertionTime.map({ time.timeIntervalSince($0) >= Self.assertionInterval }) ?? true {
            cachedAssertions = assertionCollector.sample()
            lastAssertionTime = time
        }

        return SystemSnapshot(
            timestamp: time,
            cpu: cpu.sample(at: time),
            memory: memory.sample(at: time),
            swap: memory.sampleSwap(),
            gpu: gpu.sample(at: time),
            disk: disk.sample(at: time),
            diskHealth: cachedDiskHealth,
            network: network.sample(at: time),
            thermal: powerThermal.thermal(),
            power: powerThermal.power(),
            sensors: cachedSensors,
            batteryHealth: cachedBatteryHealth,
            wakeAssertions: cachedAssertions
        )
    }

    public func sampleProcesses(at time: Date = Date()) -> ProcessSnapshotSet {
        let gpuUsage = gpuProcesses.sample(at: time)
        let networkRates = networkProcesses.isRunning ? networkProcesses.rates(at: time) : [:]
        let networkTotals = networkProcesses.isRunning ? networkProcesses.cumulative() : [:]

        let set = processes.sampleProcesses(
            at: time, gpu: gpuUsage, network: networkRates, networkTotals: networkTotals
        )

        // Second pass: energy can only be apportioned once the whole population is known.
        var demands: [ProcessIdentity: Double] = [:]
        demands.reserveCapacity(set.processes.count)
        for process in set.processes {
            let diskRate = (process.diskReadRate.value ?? 0) + (process.diskWriteRate.value ?? 0)
            guard let demand = EnergyModel.demand(
                cpuPercent: process.cpuPercent.value,
                gpuPercent: process.gpuPercent.value,
                idleWakeupsPerSecond: process.idleWakeupsPerSecond.value,
                diskBytesPerSecond: process.diskReadRate.isAvailable ? diskRate : nil
            ) else { continue }
            demands[process.identity] = demand
        }

        let energies = energyModel.evaluate(demands: demands, systemPowerWatts: systemPowerWatts)
        let scored = set.processes.map { process in
            energies[process.identity].map { process.withEnergy(.available($0)) } ?? process
        }

        return ProcessSnapshotSet(
            timestamp: set.timestamp,
            processes: scored,
            restrictedCount: set.restrictedCount,
            collectionDuration: set.collectionDuration
        )
    }

    /// Per-process network needs a `nettop` child process, so it is opt-in.
    public func setNetworkMonitoring(enabled: Bool, interval: TimeInterval = 2) {
        enabled ? networkProcesses.start(interval: interval) : networkProcesses.stop()
    }

    public var networkMonitoringActive: Bool { networkProcesses.isRunning }

    /// Diagnostic: how many nettop rows have been parsed since it started.
    public var networkRowsParsed: Int { networkProcesses.parsedRowCount }

    /// The unattributable baseline power the energy model is currently subtracting.
    public var energyIdleFloorWatts: Double? { energyModel.idleFloorWatts }

    /// Drops all interval state. Called on wake, and whenever the caller knows the
    /// timeline broke.
    public func reset() {
        cpu.reset()
        memory.reset()
        disk.reset()
        network.reset()
        gpu.reset()
        processes.reset()
        sensors.reset()
        gpuProcesses.reset()
        networkProcesses.reset()
        energyModel.reset()
        lastSampleTime = nil
        lastSensorTime = nil
        lastBatteryTime = nil
        lastDiskHealthTime = nil
        lastAssertionTime = nil
    }

    /// Sleep/wake protection (section 86). If wall-clock jumped far more than the
    /// expected cadence, the counters either did not advance or advanced for hours;
    /// either way the delta is meaningless, so reseed rather than draw a fake spike.
    private func detectTimeDiscontinuity(at time: Date) {
        defer { lastSampleTime = time }
        guard let last = lastSampleTime else { return }
        let elapsed = time.timeIntervalSince(last)
        if elapsed < 0 || elapsed > RateTracker.maximumPlausibleInterval {
            cpu.reset()
            memory.reset()
            disk.reset()
            network.reset()
            processes.reset()
        }
    }
}

/// Spectra's own footprint, so the monitor can be held to the budget it enforces on
/// others (AGENTS.md sections 30 and 83).
public struct SelfUsage: Sendable, Equatable {
    public let cpuPercent: Double
    public let memoryFootprint: UInt64
    public let threadCount: Int

    public init(cpuPercent: Double, memoryFootprint: UInt64, threadCount: Int) {
        self.cpuPercent = cpuPercent
        self.memoryFootprint = memoryFootprint
        self.threadCount = threadCount
    }
}

public final class SelfUsageCollector {
    private var previousCPU: UInt64?
    private var previousTime: Date?

    public init() {}

    public func sample(at time: Date = Date()) -> SelfUsage? {
        let pid = getpid()
        guard let usage = KernProc.rusage(pid: pid) else { return nil }
        let taskInfo = KernProc.taskInfo(pid: pid)
        let cpuNanoseconds = usage.ri_user_time + usage.ri_system_time

        var percent: Double = 0
        if let previousCPU, let previousTime {
            let elapsed = time.timeIntervalSince(previousTime)
            if elapsed > 0, cpuNanoseconds >= previousCPU {
                percent = Double(cpuNanoseconds - previousCPU) / (elapsed * 1_000_000_000) * 100
            }
        }
        previousCPU = cpuNanoseconds
        previousTime = time

        return SelfUsage(
            cpuPercent: percent,
            memoryFootprint: usage.ri_phys_footprint,
            threadCount: taskInfo.map { Int($0.pti_threadnum) } ?? 0
        )
    }
}
