import Darwin
import Foundation
import IOKit
import IOKit.ps
import SystemConfiguration

// MARK: - Disk

/// Whole-machine block IO from the IORegistry.
///
/// Source: every `IOBlockStorageDriver` service publishes a `Statistics` dictionary with
/// cumulative byte and operation counters. Rates are deltas over elapsed time.
public final class DiskCollector {
    private var readBytes = RateTracker()
    private var writeBytes = RateTracker()
    private var readOps = RateTracker()
    private var writeOps = RateTracker()

    private enum Key {
        static let statistics = "Statistics"
        static let bytesRead = "Bytes (Read)"
        static let bytesWrite = "Bytes (Write)"
        static let opsRead = "Operations (Read)"
        static let opsWrite = "Operations (Write)"
        static let bsdName = "BSD Name"
    }

    public init() {}

    public func reset() {
        readBytes.reset(); writeBytes.reset(); readOps.reset(); writeOps.reset()
    }

    public func sample(at now: Date) -> Availability<DiskSample> {
        var totalRead: UInt64 = 0, totalWrite: UInt64 = 0
        var totalReadOps: UInt64 = 0, totalWriteOps: UInt64 = 0
        var devices: [DiskDevice] = []

        var iterator: io_iterator_t = 0
        let matching = IOServiceMatching("IOBlockStorageDriver")
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS
        else {
            return .unavailable(.collectionFailed("IOBlockStorageDriver lookup failed"))
        }
        defer { IOObjectRelease(iterator) }

        var service = IOIteratorNext(iterator)
        var found = false
        while service != 0 {
            defer {
                IOObjectRelease(service)
                service = IOIteratorNext(iterator)
            }
            guard let stats = IORegistryEntryCreateCFProperty(
                service, Key.statistics as CFString, kCFAllocatorDefault, 0
            )?.takeRetainedValue() as? [String: Any] else { continue }

            found = true
            let r = (stats[Key.bytesRead] as? NSNumber)?.uint64Value ?? 0
            let w = (stats[Key.bytesWrite] as? NSNumber)?.uint64Value ?? 0
            totalRead += r
            totalWrite += w
            totalReadOps += (stats[Key.opsRead] as? NSNumber)?.uint64Value ?? 0
            totalWriteOps += (stats[Key.opsWrite] as? NSNumber)?.uint64Value ?? 0

            let bsd = IORegistryEntrySearchCFProperty(
                service, kIOServicePlane, Key.bsdName as CFString, kCFAllocatorDefault,
                IOOptionBits(kIORegistryIterateRecursively)
            ) as? String
            // Fall back to the product name from the parent storage device before
            // resorting to a positional label.
            let product = IORegistryEntrySearchCFProperty(
                service, kIOServicePlane, "Product Name" as CFString, kCFAllocatorDefault,
                IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents)
            ) as? String
            let identifier = bsd ?? product ?? "storage\(devices.count)"
            devices.append(
                DiskDevice(
                    id: identifier,
                    name: bsd ?? product ?? "Storage device \(devices.count + 1)",
                    readBytes: r, writeBytes: w
                )
            )
        }

        guard found else {
            return .unavailable(.notSupported("No block storage drivers publish statistics"))
        }

        return .available(
            DiskSample(
                readBytesTotal: totalRead,
                writeBytesTotal: totalWrite,
                readOpsTotal: totalReadOps,
                writeOpsTotal: totalWriteOps,
                readRate: readBytes.rate(for: totalRead, at: now).value ?? 0,
                writeRate: writeBytes.rate(for: totalWrite, at: now).value ?? 0,
                readOpsRate: readOps.rate(for: totalReadOps, at: now).value ?? 0,
                writeOpsRate: writeOps.rate(for: totalWriteOps, at: now).value ?? 0,
                devices: devices
            )
        )
    }
}

// MARK: - Network

/// Interface counters from `sysctl(NET_RT_IFLIST2)`.
///
/// Loopback is excluded from machine totals: `lo0` carries local IPC traffic, and folding
/// it in would make idle machines look busy.
public final class NetworkCollector {
    private var bytesIn = RateTracker()
    private var bytesOut = RateTracker()
    private var packetsIn = RateTracker()
    private var packetsOut = RateTracker()
    private var perInterface: [String: (inRate: RateTracker, outRate: RateTracker)] = [:]
    private var interfaceKinds: [String: NetworkInterface.Kind] = [:]
    private var kindsResolved = false

    public init() {}

    public func reset() {
        bytesIn.reset(); bytesOut.reset(); packetsIn.reset(); packetsOut.reset()
        perInterface.removeAll()
        // Interface set may have changed across sleep; re-resolve names (section 86).
        kindsResolved = false
    }

    public func sample(at now: Date) -> Availability<NetworkSample> {
        guard let raw = Self.readInterfaceList() else {
            return .unavailable(.collectionFailed("NET_RT_IFLIST2 read failed"))
        }
        if !kindsResolved {
            interfaceKinds = Self.resolveInterfaceKinds()
            kindsResolved = true
        }

        var totalIn: UInt64 = 0, totalOut: UInt64 = 0
        var totalPacketsIn: UInt64 = 0, totalPacketsOut: UInt64 = 0
        var interfaces: [NetworkInterface] = []

        for entry in raw {
            let kind = interfaceKinds[entry.name] ?? Self.classify(name: entry.name)
            if kind == .loopback { continue }

            totalIn += entry.bytesIn
            totalOut += entry.bytesOut
            totalPacketsIn += entry.packetsIn
            totalPacketsOut += entry.packetsOut

            var trackers = perInterface[entry.name] ?? (RateTracker(), RateTracker())
            let inRate = trackers.inRate.rate(for: entry.bytesIn, at: now).value ?? 0
            let outRate = trackers.outRate.rate(for: entry.bytesOut, at: now).value ?? 0
            perInterface[entry.name] = trackers

            // Only surface interfaces that have actually carried traffic.
            if entry.bytesIn > 0 || entry.bytesOut > 0 {
                interfaces.append(
                    NetworkInterface(
                        id: entry.name, kind: kind,
                        bytesIn: entry.bytesIn, bytesOut: entry.bytesOut,
                        bytesInRate: inRate, bytesOutRate: outRate
                    )
                )
            }
        }

        return .available(
            NetworkSample(
                bytesInTotal: totalIn,
                bytesOutTotal: totalOut,
                packetsInTotal: totalPacketsIn,
                packetsOutTotal: totalPacketsOut,
                bytesInRate: bytesIn.rate(for: totalIn, at: now).value ?? 0,
                bytesOutRate: bytesOut.rate(for: totalOut, at: now).value ?? 0,
                packetsInRate: packetsIn.rate(for: totalPacketsIn, at: now).value ?? 0,
                packetsOutRate: packetsOut.rate(for: totalPacketsOut, at: now).value ?? 0,
                interfaces: interfaces.sorted { ($0.bytesIn + $0.bytesOut) > ($1.bytesIn + $1.bytesOut) }
            )
        )
    }

    struct RawInterface {
        let name: String
        let bytesIn: UInt64
        let bytesOut: UInt64
        let packetsIn: UInt64
        let packetsOut: UInt64
    }

    private static func readInterfaceList() -> [RawInterface]? {
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var size = 0
        guard sysctl(&mib, 6, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 6, &buffer, &size, nil, 0) == 0 else { return nil }

        var results: [RawInterface] = []
        buffer.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var offset = 0
            while offset < size {
                let header = base.advanced(by: offset).assumingMemoryBound(to: if_msghdr.self)
                let length = Int(header.pointee.ifm_msglen)
                guard length > 0 else { break }
                if header.pointee.ifm_type == RTM_IFINFO2 {
                    let h2 = base.advanced(by: offset).assumingMemoryBound(to: if_msghdr2.self)
                    var nameBuffer = [CChar](repeating: 0, count: Int(IFNAMSIZ))
                    if if_indextoname(UInt32(h2.pointee.ifm_index), &nameBuffer) != nil {
                        let data = h2.pointee.ifm_data
                        results.append(
                            RawInterface(
                                name: String(cString: nameBuffer),
                                bytesIn: data.ifi_ibytes,
                                bytesOut: data.ifi_obytes,
                                packetsIn: data.ifi_ipackets,
                                packetsOut: data.ifi_opackets
                            )
                        )
                    }
                }
                offset += length
            }
        }
        return results
    }

    /// Wi-Fi and Ethernet both report `IFT_ETHER`, so the BSD name alone cannot tell them
    /// apart. SystemConfiguration knows the real interface type.
    private static func resolveInterfaceKinds() -> [String: NetworkInterface.Kind] {
        var kinds: [String: NetworkInterface.Kind] = [:]
        guard let all = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] else { return kinds }

        let wifiType = kSCNetworkInterfaceTypeIEEE80211 as String
        let ethernetType = kSCNetworkInterfaceTypeEthernet as String
        let wwanType = kSCNetworkInterfaceTypeWWAN as String

        for interface in all {
            guard let bsd = SCNetworkInterfaceGetBSDName(interface) as String? else { continue }
            guard let type = SCNetworkInterfaceGetInterfaceType(interface) as String? else {
                kinds[bsd] = classify(name: bsd)
                continue
            }
            if type == wifiType {
                kinds[bsd] = .wifi
            } else if type == ethernetType {
                kinds[bsd] = .ethernet
            } else if type == wwanType {
                kinds[bsd] = .cellular
            } else {
                kinds[bsd] = classify(name: bsd)
            }
        }
        return kinds
    }

    private static func classify(name: String) -> NetworkInterface.Kind {
        if name.hasPrefix("lo") { return .loopback }
        if name.hasPrefix("utun") || name.hasPrefix("ipsec") || name.hasPrefix("gif")
            || name.hasPrefix("stf") { return .tunnel }
        if name.hasPrefix("bridge") || name.hasPrefix("ap") { return .bridge }
        if name.hasPrefix("en") { return .ethernet }
        return .other
    }
}

// MARK: - GPU

/// GPU utilisation from the accelerator's `PerformanceStatistics` dictionary.
///
/// This is IORegistry data, not a documented Apple API contract: the keys are stable in
/// practice across Apple Silicon but Apple publishes no public GPU-utilisation API, so
/// every field degrades to `.unavailable` rather than guessing. See LIMITATIONS.md.
public final class GPUCollector {
    private enum Key {
        static let statistics = "PerformanceStatistics"
        static let deviceUtilisation = "Device Utilization %"
        static let rendererUtilisation = "Renderer Utilization %"
        static let tilerUtilisation = "Tiler Utilization %"
        static let inUseMemory = "In use system memory"
        static let allocatedMemory = "Alloc system memory"
    }

    public init() {}

    public func reset() {}

    public func sample(at now: Date) -> Availability<GPUSample> {
        // "IOAccelerator" matches the accelerator class and its subclasses (AGXAccelerator
        // on Apple Silicon), so one match string covers both architectures.
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(
            kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator
        ) == KERN_SUCCESS else {
            return .unavailable(.notSupported("No GPU accelerator service found"))
        }
        defer { IOObjectRelease(iterator) }

        var service = IOIteratorNext(iterator)
        while service != 0 {
            defer {
                IOObjectRelease(service)
                service = IOIteratorNext(iterator)
            }
            guard let stats = IORegistryEntryCreateCFProperty(
                service, Key.statistics as CFString, kCFAllocatorDefault, 0
            )?.takeRetainedValue() as? [String: Any] else { continue }

            var name = "GPU"
            var nameBuffer = [CChar](repeating: 0, count: 128)
            if IORegistryEntryGetName(service, &nameBuffer) == KERN_SUCCESS {
                name = String(cString: nameBuffer)
            }

            func percent(_ key: String) -> Availability<Double> {
                guard let raw = (stats[key] as? NSNumber)?.doubleValue else {
                    return .unavailable(.notSupported("\(key) not published by this GPU"))
                }
                return .available(min(100, max(0, raw)))
            }
            func bytes(_ key: String) -> Availability<UInt64> {
                guard let raw = (stats[key] as? NSNumber)?.uint64Value else {
                    return .unavailable(.notSupported("\(key) not published by this GPU"))
                }
                return .available(raw)
            }

            return .available(
                GPUSample(
                    name: name,
                    deviceUtilization: percent(Key.deviceUtilisation),
                    rendererUtilization: percent(Key.rendererUtilisation),
                    tilerUtilization: percent(Key.tilerUtilisation),
                    inUseMemory: bytes(Key.inUseMemory),
                    allocatedMemory: bytes(Key.allocatedMemory)
                )
            )
        }
        return .unavailable(.notSupported("GPU does not publish PerformanceStatistics"))
    }
}

// MARK: - Power and thermal

/// Battery and AC state from IOPowerSources; thermal state and Low Power Mode from
/// `ProcessInfo`, which is the documented public API for both.
public final class PowerThermalCollector {
    public init() {}

    public func reset() {}

    public func thermal() -> ThermalSample {
        let state: ThermalSample.State
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: state = .nominal
        case .fair: state = .fair
        case .serious: state = .serious
        case .critical: state = .critical
        @unknown default: state = .nominal
        }
        return ThermalSample(
            state: state,
            lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled
        )
    }

    public func power() -> Availability<PowerSample> {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let sources = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef]
        else {
            return .unavailable(.collectionFailed("IOPowerSources unavailable"))
        }

        guard let first = sources.first,
              let info = IOPSGetPowerSourceDescription(blob, first)?.takeUnretainedValue()
                as? [String: Any]
        else {
            // Desktops with no battery: report AC cleanly rather than as a failure.
            return .available(
                PowerSample(
                    source: .acPower, hasBattery: false,
                    percentage: .unavailable(.notSupported("No battery in this Mac")),
                    isCharging: false, isCharged: false,
                    timeToEmptyMinutes: .unavailable(.notSupported("No battery in this Mac")),
                    timeToFullMinutes: .unavailable(.notSupported("No battery in this Mac"))
                )
            )
        }

        let currentCapacity = (info[kIOPSCurrentCapacityKey] as? NSNumber)?.doubleValue
        let maxCapacity = (info[kIOPSMaxCapacityKey] as? NSNumber)?.doubleValue
        let stateString = info[kIOPSPowerSourceStateKey] as? String
        let source: PowerSample.Source = stateString == (kIOPSACPowerValue as String)
            ? .acPower
            : (stateString == (kIOPSBatteryPowerValue as String) ? .battery : .unknown)

        let percentage: Availability<Double>
        if let currentCapacity, let maxCapacity, maxCapacity > 0 {
            let ratio: Double = currentCapacity / maxCapacity * 100
            percentage = .available(Swift.min(100.0, ratio))
        } else {
            percentage = .unavailable(.collectionFailed("Capacity not reported"))
        }

        func minutes(_ key: String) -> Availability<Int> {
            guard let raw = (info[key] as? NSNumber)?.intValue else {
                return .unavailable(.collectionFailed("\(key) not reported"))
            }
            // IOPS reports -1 while it is still estimating, and 0 for the estimate that
            // does not apply to the current power state (time-to-empty on AC power).
            guard raw > 0 else { return .unavailable(.warmingUp) }
            return .available(raw)
        }

        return .available(
            PowerSample(
                source: source,
                hasBattery: (info[kIOPSIsPresentKey] as? Bool) ?? true,
                percentage: percentage,
                isCharging: (info[kIOPSIsChargingKey] as? Bool) ?? false,
                isCharged: (info[kIOPSIsChargedKey] as? Bool) ?? false,
                timeToEmptyMinutes: minutes(kIOPSTimeToEmptyKey),
                timeToFullMinutes: minutes(kIOPSTimeToFullChargeKey)
            )
        )
    }
}
