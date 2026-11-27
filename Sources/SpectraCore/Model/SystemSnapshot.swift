import Foundation

/// One timestamped observation of the whole machine.
///
/// Every field is a value type so snapshots can cross actor boundaries freely and be
/// retained in history without aliasing live collector state.
public struct SystemSnapshot: Sendable, Equatable {
    public let timestamp: Date
    public let cpu: Availability<CPUSample>
    public let memory: MemorySample
    public let swap: Availability<SwapSample>
    public let gpu: Availability<GPUSample>
    public let disk: Availability<DiskSample>
    /// Startup-disk SMART/NVMe health. Collected infrequently because it is static data.
    public let diskHealth: Availability<DiskHealthSample>
    public let network: Availability<NetworkSample>
    public let thermal: ThermalSample
    public let power: Availability<PowerSample>
    /// Hardware sensors from the SMC: temperatures, fans, power draw.
    public let sensors: Availability<SensorSample>
    /// Cycle count and capacity health, where a battery exists.
    public let batteryHealth: Availability<BatteryHealth>
    /// Everything currently holding the Mac awake.
    public let wakeAssertions: [WakeAssertion]

    public init(
        timestamp: Date,
        cpu: Availability<CPUSample>,
        memory: MemorySample,
        swap: Availability<SwapSample>,
        gpu: Availability<GPUSample>,
        disk: Availability<DiskSample>,
        diskHealth: Availability<DiskHealthSample> = .unavailable(.warmingUp),
        network: Availability<NetworkSample>,
        thermal: ThermalSample,
        power: Availability<PowerSample>,
        sensors: Availability<SensorSample> = .unavailable(.warmingUp),
        batteryHealth: Availability<BatteryHealth> = .unavailable(.warmingUp),
        wakeAssertions: [WakeAssertion] = []
    ) {
        self.sensors = sensors
        self.batteryHealth = batteryHealth
        self.wakeAssertions = wakeAssertions
        self.timestamp = timestamp
        self.cpu = cpu
        self.memory = memory
        self.swap = swap
        self.gpu = gpu
        self.disk = disk
        self.diskHealth = diskHealth
        self.network = network
        self.thermal = thermal
        self.power = power
    }
}

// MARK: - CPU

/// CPU load over the interval between two samples. All shares are 0...1 fractions of
/// total machine capacity (all cores), so `user + system + nice + idle == 1`.
public struct CPULoad: Sendable, Equatable {
    public let user: Double
    public let system: Double
    public let nice: Double
    public let idle: Double

    public init(user: Double, system: Double, nice: Double, idle: Double) {
        self.user = user
        self.system = system
        self.nice = nice
        self.idle = idle
    }

    /// Everything that is not idle.
    public var busy: Double { max(0, min(1, user + system + nice)) }

    public static let zero = CPULoad(user: 0, system: 0, nice: 0, idle: 1)
}

public struct CPUSample: Sendable, Equatable {
    public let total: CPULoad
    public let perCore: [CPULoad]
    /// Interval the load was averaged over. Displayed so users can tell a 100 ms sample
    /// from a 5 s one.
    public let interval: TimeInterval
    /// `getloadavg(3)` 1/5/15-minute run-queue averages. Not a percentage.
    public let loadAverage: [Double]?

    public init(total: CPULoad, perCore: [CPULoad], interval: TimeInterval, loadAverage: [Double]?) {
        self.total = total
        self.perCore = perCore
        self.interval = interval
        self.loadAverage = loadAverage
    }
}

// MARK: - Memory

public enum MemoryPressureLevel: Int, Sendable, Equatable, CaseIterable {
    case normal = 1
    case warning = 2
    case critical = 4

    public var displayName: String {
        switch self {
        case .normal: "Normal"
        case .warning: "Elevated"
        case .critical: "Critical"
        }
    }

    /// Severity ordering for UI emphasis; `.warning` is Apple's "yellow" band.
    public var severity: Int {
        switch self {
        case .normal: 0
        case .warning: 1
        case .critical: 2
        }
    }
}

public struct MemorySample: Sendable, Equatable {
    public let total: UInt64
    public let free: UInt64
    public let active: UInt64
    public let inactive: UInt64
    public let speculative: UInt64
    public let wired: UInt64
    public let compressed: UInt64
    public let appMemory: UInt64
    public let cachedFiles: UInt64
    public let used: UInt64
    /// Kernel pressure level from `kern.memorystatus_vm_pressure_level`. This is the
    /// authoritative signal; never inferred from percent-used (AGENTS.md section 7).
    public let pressureLevel: Availability<MemoryPressureLevel>
    /// `kern.memorystatus_level` — percentage of memory the kernel considers free.
    public let freePercentage: Availability<Double>
    /// Cumulative counters, exposed so callers can derive rates.
    public let pageIns: UInt64
    public let pageOuts: UInt64
    public let swapIns: UInt64
    public let swapOuts: UInt64
    public let compressions: UInt64
    public let decompressions: UInt64
    /// Rates derived from the counters above, once two samples exist.
    public let swapInRate: Availability<Double>
    public let swapOutRate: Availability<Double>

    public init(
        total: UInt64, free: UInt64, active: UInt64, inactive: UInt64, speculative: UInt64,
        wired: UInt64, compressed: UInt64, appMemory: UInt64, cachedFiles: UInt64, used: UInt64,
        pressureLevel: Availability<MemoryPressureLevel>, freePercentage: Availability<Double>,
        pageIns: UInt64, pageOuts: UInt64, swapIns: UInt64, swapOuts: UInt64,
        compressions: UInt64, decompressions: UInt64,
        swapInRate: Availability<Double>, swapOutRate: Availability<Double>
    ) {
        self.total = total
        self.free = free
        self.active = active
        self.inactive = inactive
        self.speculative = speculative
        self.wired = wired
        self.compressed = compressed
        self.appMemory = appMemory
        self.cachedFiles = cachedFiles
        self.used = used
        self.pressureLevel = pressureLevel
        self.freePercentage = freePercentage
        self.pageIns = pageIns
        self.pageOuts = pageOuts
        self.swapIns = swapIns
        self.swapOuts = swapOuts
        self.compressions = compressions
        self.decompressions = decompressions
        self.swapInRate = swapInRate
        self.swapOutRate = swapOutRate
    }

    /// Fraction of physical memory in use (0...1). Presented as a secondary figure;
    /// pressure is the headline (AGENTS.md section 7).
    public var usedFraction: Double {
        total > 0 ? min(1, Double(used) / Double(total)) : 0
    }
}

public struct SwapSample: Sendable, Equatable {
    public let total: UInt64
    public let used: UInt64
    public let free: UInt64
    public let encrypted: Bool

    public init(total: UInt64, used: UInt64, free: UInt64, encrypted: Bool) {
        self.total = total
        self.used = used
        self.free = free
        self.encrypted = encrypted
    }
}

// MARK: - GPU

public struct GPUSample: Sendable, Equatable {
    public let name: String
    /// `Device Utilization %` from the accelerator's PerformanceStatistics.
    public let deviceUtilization: Availability<Double>
    public let rendererUtilization: Availability<Double>
    public let tilerUtilization: Availability<Double>
    public let inUseMemory: Availability<UInt64>
    public let allocatedMemory: Availability<UInt64>

    public init(
        name: String,
        deviceUtilization: Availability<Double>,
        rendererUtilization: Availability<Double>,
        tilerUtilization: Availability<Double>,
        inUseMemory: Availability<UInt64>,
        allocatedMemory: Availability<UInt64>
    ) {
        self.name = name
        self.deviceUtilization = deviceUtilization
        self.rendererUtilization = rendererUtilization
        self.tilerUtilization = tilerUtilization
        self.inUseMemory = inUseMemory
        self.allocatedMemory = allocatedMemory
    }
}

// MARK: - Disk

public struct DiskSample: Sendable, Equatable {
    public let readBytesTotal: UInt64
    public let writeBytesTotal: UInt64
    public let readOpsTotal: UInt64
    public let writeOpsTotal: UInt64
    public let readRate: Double        // bytes/sec
    public let writeRate: Double       // bytes/sec
    public let readOpsRate: Double     // ops/sec
    public let writeOpsRate: Double    // ops/sec
    public let devices: [DiskDevice]

    public init(
        readBytesTotal: UInt64, writeBytesTotal: UInt64,
        readOpsTotal: UInt64, writeOpsTotal: UInt64,
        readRate: Double, writeRate: Double, readOpsRate: Double, writeOpsRate: Double,
        devices: [DiskDevice]
    ) {
        self.readBytesTotal = readBytesTotal
        self.writeBytesTotal = writeBytesTotal
        self.readOpsTotal = readOpsTotal
        self.writeOpsTotal = writeOpsTotal
        self.readRate = readRate
        self.writeRate = writeRate
        self.readOpsRate = readOpsRate
        self.writeOpsRate = writeOpsRate
        self.devices = devices
    }
}

public struct DiskDevice: Sendable, Equatable, Identifiable {
    public let id: String
    public let name: String
    public let readBytes: UInt64
    public let writeBytes: UInt64

    public init(id: String, name: String, readBytes: UInt64, writeBytes: UInt64) {
        self.id = id
        self.name = name
        self.readBytes = readBytes
        self.writeBytes = writeBytes
    }
}

// MARK: - Network

public struct NetworkSample: Sendable, Equatable {
    public let bytesInTotal: UInt64
    public let bytesOutTotal: UInt64
    public let packetsInTotal: UInt64
    public let packetsOutTotal: UInt64
    public let bytesInRate: Double
    public let bytesOutRate: Double
    public let packetsInRate: Double
    public let packetsOutRate: Double
    public let interfaces: [NetworkInterface]

    public init(
        bytesInTotal: UInt64, bytesOutTotal: UInt64,
        packetsInTotal: UInt64, packetsOutTotal: UInt64,
        bytesInRate: Double, bytesOutRate: Double,
        packetsInRate: Double, packetsOutRate: Double,
        interfaces: [NetworkInterface]
    ) {
        self.bytesInTotal = bytesInTotal
        self.bytesOutTotal = bytesOutTotal
        self.packetsInTotal = packetsInTotal
        self.packetsOutTotal = packetsOutTotal
        self.bytesInRate = bytesInRate
        self.bytesOutRate = bytesOutRate
        self.packetsInRate = packetsInRate
        self.packetsOutRate = packetsOutRate
        self.interfaces = interfaces
    }
}

public struct NetworkInterface: Sendable, Equatable, Identifiable {
    public enum Kind: String, Sendable, Equatable {
        case wifi = "Wi-Fi"
        case ethernet = "Ethernet"
        case loopback = "Loopback"
        case tunnel = "Tunnel"
        case cellular = "Cellular"
        case bridge = "Bridge"
        case other = "Other"
    }

    public let id: String          // BSD name, e.g. en0
    public let kind: Kind
    public let bytesIn: UInt64
    public let bytesOut: UInt64
    public let bytesInRate: Double
    public let bytesOutRate: Double

    public init(
        id: String, kind: Kind, bytesIn: UInt64, bytesOut: UInt64,
        bytesInRate: Double, bytesOutRate: Double
    ) {
        self.id = id
        self.kind = kind
        self.bytesIn = bytesIn
        self.bytesOut = bytesOut
        self.bytesInRate = bytesInRate
        self.bytesOutRate = bytesOutRate
    }
}

// MARK: - Thermal / power

public struct ThermalSample: Sendable, Equatable {
    public enum State: Int, Sendable, Equatable {
        case nominal, fair, serious, critical

        public var displayName: String {
            switch self {
            case .nominal: "Nominal"
            case .fair: "Fair"
            case .serious: "Serious"
            case .critical: "Critical"
            }
        }
    }

    public let state: State
    public let lowPowerMode: Bool

    public init(state: State, lowPowerMode: Bool) {
        self.state = state
        self.lowPowerMode = lowPowerMode
    }
}

public struct PowerSample: Sendable, Equatable {
    public enum Source: String, Sendable, Equatable {
        case battery = "Battery"
        case acPower = "Power Adapter"
        case unknown = "Unknown"
    }

    public let source: Source
    public let hasBattery: Bool
    public let percentage: Availability<Double>
    public let isCharging: Bool
    public let isCharged: Bool
    public let timeToEmptyMinutes: Availability<Int>
    public let timeToFullMinutes: Availability<Int>

    public init(
        source: Source, hasBattery: Bool, percentage: Availability<Double>,
        isCharging: Bool, isCharged: Bool,
        timeToEmptyMinutes: Availability<Int>, timeToFullMinutes: Availability<Int>
    ) {
        self.source = source
        self.hasBattery = hasBattery
        self.percentage = percentage
        self.isCharging = isCharging
        self.isCharged = isCharged
        self.timeToEmptyMinutes = timeToEmptyMinutes
        self.timeToFullMinutes = timeToFullMinutes
    }
}
