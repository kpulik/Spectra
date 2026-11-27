import Foundation

/// SMART/NVMe health information for the startup disk, reported by `diskutil`.
///
/// This is deliberately separate from throughput. Health counters change slowly, and
/// `diskutil` is a command-line interface rather than a per-second sampling source.
public struct DiskHealthSample: Sendable, Equatable {
    public let deviceIdentifier: String
    public let smartStatus: String
    public let isSolidState: Bool?
    /// NVMe's percentage used. This is wear consumed, not current storage capacity.
    public let percentageUsed: Int?
    public let availableSpare: Int?
    public let availableSpareThreshold: Int?
    public let mediaErrors: UInt64?
    public let errorLogEntries: UInt64?
    public let powerOnHours: UInt64?
    public let unsafeShutdowns: UInt64?

    public init(
        deviceIdentifier: String, smartStatus: String, isSolidState: Bool?, percentageUsed: Int?,
        availableSpare: Int?, availableSpareThreshold: Int?, mediaErrors: UInt64?,
        errorLogEntries: UInt64?, powerOnHours: UInt64?, unsafeShutdowns: UInt64?
    ) {
        self.deviceIdentifier = deviceIdentifier
        self.smartStatus = smartStatus
        self.isSolidState = isSolidState
        self.percentageUsed = percentageUsed
        self.availableSpare = availableSpare
        self.availableSpareThreshold = availableSpareThreshold
        self.mediaErrors = mediaErrors
        self.errorLogEntries = errorLogEntries
        self.powerOnHours = powerOnHours
        self.unsafeShutdowns = unsafeShutdowns
    }

    /// A convenience display value only. Apple/NVMe does not publish a universal health
    /// formula, so the raw SMART result and individual counters remain visible too.
    public var remainingLifePercent: Int? { percentageUsed.map { max(0, 100 - $0) } }
}

/// Reads startup-disk SMART/NVMe fields from the macOS-owned `diskutil` utility.
///
/// API tier: Tier 4. The result is collected only every five minutes by `MetricsSampler`,
/// and an unsupported drive stays unavailable instead of being labelled healthy.
public struct DiskHealthCollector: Sendable {
    private static let toolPath = "/usr/sbin/diskutil"

    public init() {}

    public func sample() -> Availability<DiskHealthSample> {
        guard FileManager.default.isExecutableFile(atPath: Self.toolPath) else {
            return .unavailable(.notSupported("diskutil is not present"))
        }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: Self.toolPath)
        task.arguments = ["info", "-plist", "/"]
        let output = Pipe()
        task.standardOutput = output
        task.standardError = FileHandle.nullDevice
        do {
            try task.run()
        } catch {
            return .unavailable(.collectionFailed(error.localizedDescription))
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        guard task.terminationStatus == 0,
              let root = try? PropertyListSerialization.propertyList(from: data, format: nil)
                as? [String: Any]
        else {
            return .unavailable(.collectionFailed("Could not read diskutil health information"))
        }
        return Self.parse(root)
    }

    static func parse(_ root: [String: Any]) -> Availability<DiskHealthSample> {
        guard let status = root["SMARTStatus"] as? String,
              !status.isEmpty,
              !status.localizedCaseInsensitiveContains("not supported")
        else {
            return .unavailable(.notSupported("SMART health is not available for the startup disk"))
        }
        let smart = root["SMARTDeviceSpecificKeysMayVaryNotGuaranteed"] as? [String: Any] ?? [:]
        func integer(_ key: String) -> Int? { (smart[key] as? NSNumber)?.intValue }
        func counter(_ key: String) -> UInt64? {
            guard let low = (smart[key + "_0"] as? NSNumber)?.uint64Value else { return nil }
            let high = (smart[key + "_1"] as? NSNumber)?.uint64Value ?? 0
            return (high << 32) | low
        }
        return .available(
            DiskHealthSample(
                deviceIdentifier: (root["ParentWholeDisk"] as? String)
                    ?? (root["DeviceIdentifier"] as? String) ?? "startup disk",
                smartStatus: status,
                isSolidState: root["SolidState"] as? Bool,
                percentageUsed: integer("PERCENTAGE_USED"),
                availableSpare: integer("AVAILABLE_SPARE"),
                availableSpareThreshold: integer("AVAILABLE_SPARE_THRESHOLD"),
                mediaErrors: counter("MEDIA_ERRORS"),
                errorLogEntries: counter("NUM_ERROR_INFO_LOG_ENTRIES"),
                powerOnHours: counter("POWER_ON_HOURS"),
                unsafeShutdowns: counter("UNSAFE_SHUTDOWNS")
            )
        )
    }
}
