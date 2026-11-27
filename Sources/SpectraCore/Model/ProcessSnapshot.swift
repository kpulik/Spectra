import Darwin
import Foundation

/// A stable identity for an observed process.
///
/// A PID alone is **not** an identity: the kernel recycles PIDs, so a stale row can point
/// at a completely different program by the time a user clicks Quit (AGENTS.md sections 31
/// and 68). Pairing the PID with the process start time makes reuse detectable, because a
/// recycled PID always has a later start time.
public struct ProcessIdentity: Sendable, Hashable, Equatable {
    public let pid: pid_t
    /// `kp_proc.p_starttime` in microseconds since the epoch. Fixed for the life of the
    /// process and unaffected by clock drift during the process's lifetime.
    public let startTimeMicroseconds: UInt64

    public init(pid: pid_t, startTimeMicroseconds: UInt64) {
        self.pid = pid
        self.startTimeMicroseconds = startTimeMicroseconds
    }

    public var startDate: Date {
        Date(timeIntervalSince1970: Double(startTimeMicroseconds) / 1_000_000)
    }
}

public enum ProcessState: String, Sendable, Equatable, CaseIterable {
    case running = "Running"
    case sleeping = "Sleeping"
    case stopped = "Stopped"
    case zombie = "Terminated"
    case idle = "Idle"
    case unknown = "Unknown"

    /// Maps BSD `p_stat` (SIDL/SRUN/SSLEEP/SSTOP/SZOMB).
    public init(pStat: Int32) {
        switch pStat {
        case 1: self = .idle       // SIDL
        case 2: self = .running    // SRUN
        case 3: self = .sleeping   // SSLEEP
        case 4: self = .stopped    // SSTOP
        case 5: self = .zombie     // SZOMB
        default: self = .unknown
        }
    }
}

/// Per-process metrics that come from sources other than `libproc`: the GPU accelerator
/// registry, `nettop`, and Spectra's energy model.
///
/// Grouped into one value so adding an attribution source does not ripple through every
/// `ProcessSnapshot` construction site, and so a process with no attribution data is
/// explicitly "not measured" rather than silently zero.
public struct ProcessAttribution: Sendable, Equatable {
    public let gpuPercent: Availability<Double>
    public let networkInRate: Availability<Double>
    public let networkOutRate: Availability<Double>
    public let networkBytesIn: Availability<UInt64>
    public let networkBytesOut: Availability<UInt64>
    public let energy: Availability<ProcessEnergy>

    public init(
        gpuPercent: Availability<Double> = .unavailable(.warmingUp),
        networkInRate: Availability<Double> = .unavailable(.notEnabled("Per-process network monitoring is off")),
        networkOutRate: Availability<Double> = .unavailable(.notEnabled("Per-process network monitoring is off")),
        networkBytesIn: Availability<UInt64> = .unavailable(.notEnabled("Per-process network monitoring is off")),
        networkBytesOut: Availability<UInt64> = .unavailable(.notEnabled("Per-process network monitoring is off")),
        energy: Availability<ProcessEnergy> = .unavailable(.warmingUp)
    ) {
        self.gpuPercent = gpuPercent
        self.networkInRate = networkInRate
        self.networkOutRate = networkOutRate
        self.networkBytesIn = networkBytesIn
        self.networkBytesOut = networkBytesOut
        self.energy = energy
    }

    public static let none = ProcessAttribution()
}

/// Per-process observation. Resource fields are `Availability` because an unprivileged
/// Spectra cannot read task info for root-owned processes — measured on macOS 27:
/// 0 of 114 root processes answered, versus 389 of 456 user processes.
///
/// This is a **final class, not a struct**, and that is a performance decision backed by a
/// profile. As a struct it carried roughly eight individually refcounted fields (five
/// optional Strings plus `Availability` payloads), so every filter, sort and array copy of
/// the ~630-process table triggered a storm of ARC traffic; sampling the running app put
/// `outlined init with copy of ProcessSnapshot` among the hottest symbols and idle CPU at
/// around 7%. Immutable reference semantics make those copies a single retain each.
/// All properties are `let`, so it is safely `Sendable` and behaves like a value.
public final class ProcessSnapshot: Sendable, Identifiable {
    public let identity: ProcessIdentity
    public var id: ProcessIdentity { identity }
    public var pid: pid_t { identity.pid }

    // Identity / metadata
    public let name: String
    /// Kernel `p_comm`, truncated to 16 bytes. Kept because it is always available.
    public let shortName: String
    public let executablePath: String?
    public let bundleIdentifier: String?
    public let applicationName: String?
    public let parentPID: pid_t
    public let uid: uid_t
    public let userName: String?
    public let state: ProcessState
    public let isApplication: Bool
    public let is64Bit: Bool
    public let architecture: String?

    // Resources
    public let cpuPercent: Availability<Double>
    public let cpuTimeSeconds: Availability<Double>
    public let memoryFootprint: Availability<UInt64>
    public let residentSize: Availability<UInt64>
    public let virtualSize: Availability<UInt64>
    public let threadCount: Availability<Int>
    public let diskBytesRead: Availability<UInt64>
    public let diskBytesWritten: Availability<UInt64>
    public let diskReadRate: Availability<Double>
    public let diskWriteRate: Availability<Double>
    /// Idle wakeups per second. Spectra shows this instead of Apple's Energy Impact,
    /// which has no public API (see LIMITATIONS.md).
    public let idleWakeupsPerSecond: Availability<Double>
    public let contextSwitchesPerSecond: Availability<Double>

    /// GPU, network and energy, which come from outside `libproc`.
    public let attribution: ProcessAttribution

    public var gpuPercent: Availability<Double> { attribution.gpuPercent }
    public var networkInRate: Availability<Double> { attribution.networkInRate }
    public var networkOutRate: Availability<Double> { attribution.networkOutRate }
    public var energy: Availability<ProcessEnergy> { attribution.energy }

    public init(
        identity: ProcessIdentity, name: String, shortName: String,
        executablePath: String?, bundleIdentifier: String?, applicationName: String?,
        parentPID: pid_t, uid: uid_t, userName: String?, state: ProcessState,
        isApplication: Bool, is64Bit: Bool, architecture: String?,
        cpuPercent: Availability<Double>, cpuTimeSeconds: Availability<Double>,
        memoryFootprint: Availability<UInt64>, residentSize: Availability<UInt64>,
        virtualSize: Availability<UInt64>, threadCount: Availability<Int>,
        diskBytesRead: Availability<UInt64>, diskBytesWritten: Availability<UInt64>,
        diskReadRate: Availability<Double>, diskWriteRate: Availability<Double>,
        idleWakeupsPerSecond: Availability<Double>,
        contextSwitchesPerSecond: Availability<Double>,
        attribution: ProcessAttribution = .none
    ) {
        self.attribution = attribution
        self.identity = identity
        self.name = name
        self.shortName = shortName
        self.executablePath = executablePath
        self.bundleIdentifier = bundleIdentifier
        self.applicationName = applicationName
        self.parentPID = parentPID
        self.uid = uid
        self.userName = userName
        self.state = state
        self.isApplication = isApplication
        self.is64Bit = is64Bit
        self.architecture = architecture
        self.cpuPercent = cpuPercent
        self.cpuTimeSeconds = cpuTimeSeconds
        self.memoryFootprint = memoryFootprint
        self.residentSize = residentSize
        self.virtualSize = virtualSize
        self.threadCount = threadCount
        self.diskBytesRead = diskBytesRead
        self.diskBytesWritten = diskBytesWritten
        self.diskReadRate = diskReadRate
        self.diskWriteRate = diskWriteRate
        self.idleWakeupsPerSecond = idleWakeupsPerSecond
        self.contextSwitchesPerSecond = contextSwitchesPerSecond
    }

    /// Returns a copy carrying an energy result.
    ///
    /// Energy can only be apportioned once every process has been measured, so it is
    /// applied in a second pass. Copying keeps the type immutable and safely `Sendable`;
    /// the extra allocation is small next to the sampling that produced the data.
    public func withEnergy(_ energy: Availability<ProcessEnergy>) -> ProcessSnapshot {
        ProcessSnapshot(
            identity: identity, name: name, shortName: shortName,
            executablePath: executablePath, bundleIdentifier: bundleIdentifier,
            applicationName: applicationName, parentPID: parentPID, uid: uid,
            userName: userName, state: state, isApplication: isApplication,
            is64Bit: is64Bit, architecture: architecture,
            cpuPercent: cpuPercent, cpuTimeSeconds: cpuTimeSeconds,
            memoryFootprint: memoryFootprint, residentSize: residentSize,
            virtualSize: virtualSize, threadCount: threadCount,
            diskBytesRead: diskBytesRead, diskBytesWritten: diskBytesWritten,
            diskReadRate: diskReadRate, diskWriteRate: diskWriteRate,
            idleWakeupsPerSecond: idleWakeupsPerSecond,
            contextSwitchesPerSecond: contextSwitchesPerSecond,
            attribution: ProcessAttribution(
                gpuPercent: attribution.gpuPercent,
                networkInRate: attribution.networkInRate,
                networkOutRate: attribution.networkOutRate,
                networkBytesIn: attribution.networkBytesIn,
                networkBytesOut: attribution.networkBytesOut,
                energy: energy
            )
        )
    }

    /// True when the kernel refused resource data for this process.
    public var isRestricted: Bool {
        cpuPercent.reason == .permissionDenied
    }

    public var isRoot: Bool { uid == 0 }
}

/// One sampling pass over every visible process.
///
/// Deliberately not `Equatable`: comparing two full process tables field by field would
/// cost more than the sampling that produced them, and nothing needs it.
public struct ProcessSnapshotSet: Sendable {
    public let timestamp: Date
    public let processes: [ProcessSnapshot]
    /// Processes the kernel listed but refused resource data for.
    public let restrictedCount: Int
    /// Wall-clock cost of the enumeration, surfaced in the app's own overhead panel.
    public let collectionDuration: TimeInterval

    public init(
        timestamp: Date, processes: [ProcessSnapshot],
        restrictedCount: Int, collectionDuration: TimeInterval
    ) {
        self.timestamp = timestamp
        self.processes = processes
        self.restrictedCount = restrictedCount
        self.collectionDuration = collectionDuration
    }

    public static let empty = ProcessSnapshotSet(
        timestamp: .distantPast, processes: [], restrictedCount: 0, collectionDuration: 0
    )
}
