import Darwin
import Foundation
import IOKit
import IOKit.pwr_mgt

// MARK: - Battery health

public struct BatteryHealth: Sendable, Equatable {
    /// Charge cycles completed.
    public let cycleCount: Int
    /// Cycles the battery is rated for, when the hardware reports it.
    public let designCycleCount: Int?
    /// Present capacity as a percentage of the original design capacity.
    public let healthPercent: Availability<Double>
    public let currentCapacityMAh: Int?
    public let designCapacityMAh: Int?
    public let voltage: Double?
    public let temperature: Availability<Double>
    public let isCharging: Bool

    public init(
        cycleCount: Int, designCycleCount: Int?, healthPercent: Availability<Double>,
        currentCapacityMAh: Int?, designCapacityMAh: Int?, voltage: Double?,
        temperature: Availability<Double>, isCharging: Bool
    ) {
        self.cycleCount = cycleCount
        self.designCycleCount = designCycleCount
        self.healthPercent = healthPercent
        self.currentCapacityMAh = currentCapacityMAh
        self.designCapacityMAh = designCapacityMAh
        self.voltage = voltage
        self.temperature = temperature
        self.isCharging = isCharging
    }

    /// A plain verdict, derived rather than reported.
    ///
    /// macOS's own "Condition: Normal" comes from a key this Mac does not publish, so
    /// rather than leave the field blank Spectra derives one and labels it as derived.
    /// Apple rates recent Mac batteries for 1000 cycles at 80% capacity, which is where
    /// these boundaries come from.
    public var derivedCondition: String {
        guard let health = healthPercent.value else { return "Unknown" }
        let cycleFraction = designCycleCount.map { Double(cycleCount) / Double($0) } ?? 0
        if health < 80 || cycleFraction >= 1 { return "Service recommended" }
        if health < 90 || cycleFraction > 0.8 { return "Showing wear" }
        return "Normal"
    }

    public var cycleFraction: Double? {
        guard let designCycleCount, designCycleCount > 0 else { return nil }
        return Swift.min(1, Double(cycleCount) / Double(designCycleCount))
    }
}

/// Battery health from the `AppleSmartBattery` IORegistry entry.
///
/// The usable capacity figures are **nested inside `BatteryData`**, not at the top level.
/// The top-level `MaxCapacity` reads a flat `100` on Apple Silicon and is a state-of-charge
/// scale, not a health percentage: taking it at face value reports a perfect battery
/// regardless of wear. Verified on an M4 Pro reading 8461 of 8579 mAh, which is 98.6%
/// health, while top-level `MaxCapacity` said 100.
public struct BatteryHealthCollector: Sendable {

    public init() {}

    public func sample() -> Availability<BatteryHealth> {
        let service = IOServiceGetMatchingService(
            kIOMainPortDefault, IOServiceMatching("AppleSmartBattery")
        )
        guard service != 0 else {
            return .unavailable(.notSupported("This Mac has no battery"))
        }
        defer { IOObjectRelease(service) }

        var unmanaged: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &unmanaged, kCFAllocatorDefault, 0)
                == KERN_SUCCESS,
              let properties = unmanaged?.takeRetainedValue() as? [String: Any]
        else {
            return .unavailable(.collectionFailed("Could not read AppleSmartBattery"))
        }
        guard (properties["BatteryInstalled"] as? Int) != 0 else {
            return .unavailable(.notSupported("No battery installed"))
        }

        let data = properties["BatteryData"] as? [String: Any]
        func nested(_ key: String) -> Int? { (data?[key] as? NSNumber)?.intValue }
        func top(_ key: String) -> Int? { (properties[key] as? NSNumber)?.intValue }

        let nominal = nested("NominalChargeCapacity")
        let design = nested("DesignCapacity")

        let health: Availability<Double>
        if let nominal, let design, design > 0 {
            health = .available(Swift.min(100, Double(nominal) / Double(design) * 100))
        } else {
            health = .unavailable(
                .notSupported("This Mac does not publish capacity figures")
            )
        }

        // Temperature is in hundredths of a degree Celsius when present.
        let temperature: Availability<Double>
        if let raw = top("Temperature"), raw > 0 {
            temperature = .available(Double(raw) / 100)
        } else {
            temperature = .unavailable(.notSupported("No battery temperature sensor"))
        }

        return .available(
            BatteryHealth(
                cycleCount: top("CycleCount") ?? 0,
                designCycleCount: top("DesignCycleCount9C"),
                healthPercent: health,
                currentCapacityMAh: nominal,
                designCapacityMAh: design,
                voltage: top("Voltage").map { Double($0) / 1000 },
                temperature: temperature,
                isCharging: (properties["IsCharging"] as? Int ?? 0) != 0
            )
        )
    }
}

// MARK: - Wake assertions

/// Something holding the Mac awake.
public struct WakeAssertion: Sendable, Equatable, Identifiable {
    public let pid: pid_t
    public let processName: String
    /// Raw assertion type, for example `PreventUserIdleSystemSleep`.
    public let type: String
    /// The reason string the holder supplied.
    public let name: String

    public var id: String { "\(pid)-\(type)-\(name)" }

    public init(pid: pid_t, processName: String, type: String, name: String) {
        self.pid = pid
        self.processName = processName
        self.type = type
        self.name = name
    }

    /// Whether this assertion actually blocks idle sleep, as opposed to merely recording
    /// that the user is present.
    public var preventsSleep: Bool {
        switch type {
        case "PreventUserIdleSystemSleep", "NoIdleSleepAssertion",
             "PreventSystemSleep", "InternalPreventSleep", "ApplePushServiceTask",
             "BackgroundTask":
            true
        default:
            false
        }
    }

    /// Plain explanation of what the assertion type does.
    public var explanation: String {
        switch type {
        case "PreventUserIdleSystemSleep":
            "Stops the Mac going to sleep on its own, though the display may still turn off."
        case "NoIdleSleepAssertion":
            "Stops the Mac going to sleep while this program is doing something."
        case "PreventUserIdleDisplaySleep":
            "Stops the display turning off, usually while playing video."
        case "PreventSystemSleep":
            "Stops the whole system sleeping, even with the lid closed."
        case "UserIsActive":
            "Records that you are using the Mac. Does not by itself prevent sleep."
        case "NetworkClientActive":
            "Keeps the network awake so this program can stay connected."
        default:
            "Holds a power assertion of type \(type)."
        }
    }
}

/// Reads the power assertions currently held (AGENTS.md section 34).
///
/// Source: `IOPMCopyAssertionsByProcess`, a **documented public API** in `IOPMLib.h`. This
/// is the same data `pmset -g assertions` prints, without shelling out to it.
///
/// This answers "why will my Mac not sleep", which every Mac owner eventually asks and
/// which no comparable monitor surfaces.
public struct WakeAssertionCollector: Sendable {

    public init() {}

    public func sample() -> [WakeAssertion] {
        var byProcess: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&byProcess) == kIOReturnSuccess,
              let dictionary = byProcess?.takeRetainedValue() as? [NSNumber: [[String: Any]]]
        else { return [] }

        var result: [WakeAssertion] = []
        for (pidNumber, assertions) in dictionary {
            let pid = pid_t(truncatingIfNeeded: pidNumber.intValue)
            for assertion in assertions {
                guard let type = assertion["AssertType"] as? String else { continue }
                result.append(
                    WakeAssertion(
                        pid: pid,
                        processName: (assertion["Process Name"] as? String) ?? "PID \(pid)",
                        type: type,
                        name: (assertion["AssertName"] as? String) ?? type
                    )
                )
            }
        }
        return result.sorted {
            // Things actually blocking sleep first; that is what the user came to find.
            ($0.preventsSleep ? 0 : 1, $0.processName) < ($1.preventsSleep ? 0 : 1, $1.processName)
        }
    }
}
