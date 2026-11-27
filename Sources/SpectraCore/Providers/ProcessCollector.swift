import Darwin
import Foundation

/// Raw BSD process-table access.
enum KernProc {
    /// P_LP64 from `sys/proc.h`; the macro is not importable into Swift.
    static let flagLP64: Int32 = 0x0000_0004

    static func all() -> [kinfo_proc] {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0]
        var size = 0
        guard sysctl(&mib, 4, nil, &size, nil, 0) == 0, size > 0 else { return [] }

        // The table can grow between sizing and reading, so over-allocate and trust the
        // size the second call reports.
        let capacity = size / MemoryLayout<kinfo_proc>.stride + 64
        var buffer = [kinfo_proc](repeating: kinfo_proc(), count: capacity)
        var actualSize = capacity * MemoryLayout<kinfo_proc>.stride
        guard sysctl(&mib, 4, &buffer, &actualSize, nil, 0) == 0 else { return [] }
        return Array(buffer.prefix(actualSize / MemoryLayout<kinfo_proc>.stride))
    }

    /// Single-process lookup, used to revalidate identity immediately before a
    /// destructive action.
    static func one(pid: pid_t) -> kinfo_proc? {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var proc = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.size
        guard sysctl(&mib, 4, &proc, &size, nil, 0) == 0, size == MemoryLayout<kinfo_proc>.size
        else { return nil }
        // A pid with no live process still returns success with a zeroed record.
        guard proc.kp_proc.p_pid == pid else { return nil }
        return proc
    }

    static func identity(of proc: kinfo_proc) -> ProcessIdentity {
        let start = proc.kp_proc.p_starttime
        let micros = UInt64(max(0, start.tv_sec)) * 1_000_000 + UInt64(max(0, start.tv_usec))
        return ProcessIdentity(pid: proc.kp_proc.p_pid, startTimeMicroseconds: micros)
    }

    static func command(of proc: kinfo_proc) -> String {
        var comm = proc.kp_proc.p_comm
        let capacity = MemoryLayout.size(ofValue: comm)
        return withUnsafePointer(to: &comm) { pointer in
            pointer.withMemoryRebound(to: CChar.self, capacity: capacity) {
                String(cString: $0)
            }
        }
    }

    static func path(pid: pid_t) -> String? {
        // PROC_PIDPATHINFO_MAXSIZE (4 * MAXPATHLEN); the macro is not importable.
        var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
        guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return nil }
        return String(cString: buffer)
    }

    /// `proc_pid_rusage` is declared as taking `rusage_info_t *` (`void **`) but the kernel
    /// treats the argument as the buffer address itself, matching the documented C idiom
    /// `proc_pid_rusage(pid, flavor, (rusage_info_t *)&buf)`. Passing the address of a
    /// pointer variable instead makes the kernel write 296 bytes over an 8-byte stack slot
    /// and abort the process.
    static func rusage(pid: pid_t) -> rusage_info_v4? {
        var info = rusage_info_v4()
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
            }
        }
        return result == 0 ? info : nil
    }

    static func taskInfo(pid: pid_t) -> proc_taskinfo? {
        var info = proc_taskinfo()
        let size = Int32(MemoryLayout<proc_taskinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, size) == size else { return nil }
        return info
    }
}

/// Enumerates processes and derives per-process rates.
///
/// Permission reality on macOS 27, measured unprivileged: `proc_pidinfo` and
/// `proc_pid_rusage` answer for user-owned processes but return nothing for **every**
/// root-owned process (0 of 114 in testing). Identity data (`sysctl`, `proc_pidpath`)
/// still works for essentially all of them, so those rows show full metadata with
/// resource columns marked restricted rather than zero.
public final class ProcessCollector: ProcessMetricsProviding {

    private struct PreviousSample {
        let time: Date
        let cpuNanoseconds: UInt64
        let diskRead: UInt64
        let diskWritten: UInt64
        let idleWakeups: UInt64
        let contextSwitches: UInt64
    }

    private var previous: [ProcessIdentity: PreviousSample] = [:]
    private let metadata = ProcessMetadataCache()

    public init() {}

    public func reset() { previous.removeAll() }

    public func sampleProcesses(at now: Date) -> ProcessSnapshotSet {
        sampleProcesses(at: now, gpu: [:], network: [:], networkTotals: [:])
    }

    /// - Parameters:
    ///   - gpu: GPU busy percentage per pid, from `GPUProcessCollector`.
    ///   - network: byte rates per pid, from `NetworkProcessCollector`.
    ///   - networkTotals: cumulative bytes per pid.
    public func sampleProcesses(
        at now: Date,
        gpu: [pid_t: Double],
        network: [pid_t: (inRate: Double, outRate: Double)],
        networkTotals: [pid_t: (inBytes: UInt64, outBytes: UInt64)]
    ) -> ProcessSnapshotSet {
        let started = Date()
        let table = KernProc.all()

        // One shared reason value rather than rebuilding the string per process per sample.
        let networkUnavailable = MetricUnavailableReason.notEnabled(
            "Per-process network monitoring is off"
        )

        var snapshots: [ProcessSnapshot] = []
        snapshots.reserveCapacity(table.count)
        var nextPrevious: [ProcessIdentity: PreviousSample] = [:]
        nextPrevious.reserveCapacity(table.count)
        var restricted = 0

        for proc in table where proc.kp_proc.p_pid > 0 {
            let pid = proc.kp_proc.p_pid
            let identity = KernProc.identity(of: proc)
            let uid = proc.kp_eproc.e_ucred.cr_uid
            let shortName = KernProc.command(of: proc)
            let path = KernProc.path(pid: pid)
            let info = metadata.info(forExecutablePath: path)

            let taskInfo = KernProc.taskInfo(pid: pid)
            let usage = KernProc.rusage(pid: pid)

            // Prefer rusage for CPU time: it survives thread churn better than taskinfo
            // and is the same clock the kernel bills to the process.
            let cpuNanoseconds: UInt64? = usage.map { $0.ri_user_time + $0.ri_system_time }
                ?? taskInfo.map { $0.pti_total_user + $0.pti_total_system }

            var cpuPercent: Availability<Double> = .unavailable(.permissionDenied)
            var cpuTime: Availability<Double> = .unavailable(.permissionDenied)
            var diskReadRate: Availability<Double> = .unavailable(.permissionDenied)
            var diskWriteRate: Availability<Double> = .unavailable(.permissionDenied)
            var wakeupRate: Availability<Double> = .unavailable(.permissionDenied)
            var switchRate: Availability<Double> = .unavailable(.permissionDenied)

            if let cpuNanoseconds {
                cpuTime = .available(Double(cpuNanoseconds) / 1_000_000_000)

                let diskRead = usage?.ri_diskio_bytesread ?? 0
                let diskWritten = usage?.ri_diskio_byteswritten ?? 0
                let wakeups = usage.map { $0.ri_interrupt_wkups + $0.ri_pkg_idle_wkups } ?? 0
                let switches = taskInfo.map { UInt64($0.pti_csw) } ?? 0

                if let last = previous[identity] {
                    let elapsed = now.timeIntervalSince(last.time)
                    if elapsed > 0, elapsed <= RateTracker.maximumPlausibleInterval {
                        // % of a single core, matching Activity Monitor: a process using
                        // four cores fully reads as 400%.
                        let deltaCPU = cpuNanoseconds >= last.cpuNanoseconds
                            ? Double(cpuNanoseconds - last.cpuNanoseconds) : 0
                        cpuPercent = .available(deltaCPU / (elapsed * 1_000_000_000) * 100)

                        func rate(_ current: UInt64, _ prior: UInt64) -> Availability<Double> {
                            guard current >= prior else { return .unavailable(.warmingUp) }
                            return .available(Double(current - prior) / elapsed)
                        }
                        if usage != nil {
                            diskReadRate = rate(diskRead, last.diskRead)
                            diskWriteRate = rate(diskWritten, last.diskWritten)
                            wakeupRate = rate(wakeups, last.idleWakeups)
                        }
                        if taskInfo != nil {
                            switchRate = rate(switches, last.contextSwitches)
                        }
                    } else {
                        cpuPercent = .unavailable(.warmingUp)
                    }
                } else {
                    cpuPercent = .unavailable(.warmingUp)
                    diskReadRate = .unavailable(.warmingUp)
                    diskWriteRate = .unavailable(.warmingUp)
                    wakeupRate = .unavailable(.warmingUp)
                    switchRate = .unavailable(.warmingUp)
                }

                nextPrevious[identity] = PreviousSample(
                    time: now,
                    cpuNanoseconds: cpuNanoseconds,
                    diskRead: diskRead,
                    diskWritten: diskWritten,
                    idleWakeups: wakeups,
                    contextSwitches: switches
                )
            } else {
                restricted += 1
            }

            let name = info.applicationName
                ?? path.map { ($0 as NSString).lastPathComponent }
                ?? shortName

            snapshots.append(
                ProcessSnapshot(
                    identity: identity,
                    name: name,
                    shortName: shortName,
                    executablePath: path,
                    bundleIdentifier: info.bundleIdentifier,
                    applicationName: info.applicationName,
                    parentPID: proc.kp_eproc.e_ppid,
                    uid: uid,
                    userName: Sys.userName(uid: uid),
                    state: ProcessState(pStat: Int32(proc.kp_proc.p_stat)),
                    isApplication: info.isApplication,
                    is64Bit: (proc.kp_proc.p_flag & KernProc.flagLP64) != 0,
                    architecture: info.architecture,
                    cpuPercent: cpuPercent,
                    cpuTimeSeconds: cpuTime,
                    memoryFootprint: usage.map { .available($0.ri_phys_footprint) }
                        ?? .unavailable(.permissionDenied),
                    residentSize: taskInfo.map { .available($0.pti_resident_size) }
                        ?? usage.map { .available($0.ri_resident_size) }
                        ?? .unavailable(.permissionDenied),
                    virtualSize: taskInfo.map { .available($0.pti_virtual_size) }
                        ?? .unavailable(.permissionDenied),
                    threadCount: taskInfo.map { .available(Int($0.pti_threadnum)) }
                        ?? .unavailable(.permissionDenied),
                    diskBytesRead: usage.map { .available($0.ri_diskio_bytesread) }
                        ?? .unavailable(.permissionDenied),
                    diskBytesWritten: usage.map { .available($0.ri_diskio_byteswritten) }
                        ?? .unavailable(.permissionDenied),
                    diskReadRate: diskReadRate,
                    diskWriteRate: diskWriteRate,
                    idleWakeupsPerSecond: wakeupRate,
                    contextSwitchesPerSecond: switchRate,
                    attribution: ProcessAttribution(
                        gpuPercent: gpu[pid].map { .available($0) }
                            ?? .unavailable(.notSupported("This process is not using the GPU")),
                        networkInRate: network[pid].map { .available($0.inRate) }
                            ?? .unavailable(networkUnavailable),
                        networkOutRate: network[pid].map { .available($0.outRate) }
                            ?? .unavailable(networkUnavailable),
                        networkBytesIn: networkTotals[pid].map { .available($0.inBytes) }
                            ?? .unavailable(networkUnavailable),
                        networkBytesOut: networkTotals[pid].map { .available($0.outBytes) }
                            ?? .unavailable(networkUnavailable),
                        // Energy needs the whole population; applied in a second pass.
                        energy: .unavailable(.warmingUp)
                    )
                )
            )
        }

        // Replacing the map wholesale prunes dead processes; keeping it would leak a slot
        // per exited process for the lifetime of the app.
        previous = nextPrevious

        return ProcessSnapshotSet(
            timestamp: now,
            processes: snapshots,
            restrictedCount: restricted,
            collectionDuration: Date().timeIntervalSince(started)
        )
    }
}

/// Caches everything derivable from an executable path: bundle identity and CPU
/// architecture. Paths are stable for a process's lifetime and heavily repeated across
/// samples (600 processes typically share ~200 unique paths), so this turns per-sample
/// plist parsing and file IO into a one-off cost.
final class ProcessMetadataCache {
    struct Info {
        let bundleIdentifier: String?
        let applicationName: String?
        let isApplication: Bool
        let architecture: String?

        static let unknown = Info(
            bundleIdentifier: nil, applicationName: nil, isApplication: false, architecture: nil
        )
    }

    private var cache: [String: Info] = [:]

    func info(forExecutablePath path: String?) -> Info {
        guard let path else { return .unknown }
        if let hit = cache[path] { return hit }

        var bundleIdentifier: String?
        var applicationName: String?
        var isApplication = false

        // /Applications/Safari.app/Contents/MacOS/Safari -> /Applications/Safari.app
        if let range = path.range(of: ".app/Contents/MacOS/") {
            let bundlePath = String(path[path.startIndex..<range.lowerBound]) + ".app"
            isApplication = true
            if let bundle = Bundle(path: bundlePath) {
                bundleIdentifier = bundle.bundleIdentifier
                applicationName = (bundle.infoDictionary?["CFBundleDisplayName"] as? String)
                    ?? (bundle.infoDictionary?["CFBundleName"] as? String)
                    ?? (bundlePath as NSString).lastPathComponent
                        .replacingOccurrences(of: ".app", with: "")
            }
        }

        let info = Info(
            bundleIdentifier: bundleIdentifier,
            applicationName: applicationName,
            isApplication: isApplication,
            architecture: MachOArchitecture.read(path: path)
        )
        cache[path] = info
        return info
    }
}

/// Reads the CPU type straight out of the Mach-O header.
///
/// `sysctl.proc_translated` only answers for the calling process, so it cannot tell us
/// whether an arbitrary pid is running under Rosetta. The binary's own header can.
enum MachOArchitecture {
    private static let magic64: UInt32 = 0xfeed_facf
    private static let magic32: UInt32 = 0xfeed_face
    private static let fatMagic: UInt32 = 0xcafe_babe
    private static let fatMagic64: UInt32 = 0xcafe_babf
    private static let cpuTypeARM64: UInt32 = 0x0100_000C
    private static let cpuTypeX86_64: UInt32 = 0x0100_0007

    static func read(path: String) -> String? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        guard let data = try? handle.read(upToCount: 8), data.count == 8 else { return nil }

        let magic = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 0, as: UInt32.self) }
        if magic == fatMagic.byteSwapped || magic == fatMagic64.byteSwapped
            || magic == fatMagic || magic == fatMagic64 {
            return "Universal"
        }
        guard magic == magic64 || magic == magic32 else { return nil }
        let cpuType = data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: UInt32.self) }
        switch cpuType {
        case cpuTypeARM64: return "Apple silicon"
        case cpuTypeX86_64: return "Intel"
        default: return nil
        }
    }
}
