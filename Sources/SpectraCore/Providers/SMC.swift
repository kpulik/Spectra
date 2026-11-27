import Darwin
import Foundation
import IOKit

// MARK: - Sensor model

public enum SensorCategory: String, Sendable, CaseIterable, Identifiable {
    case cpu, gpu, memory, battery, ambient, power, fan, voltage, current, other
    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .cpu: "CPU"
        case .gpu: "GPU"
        case .memory: "Memory"
        case .battery: "Battery"
        case .ambient: "Ambient"
        case .power: "Power"
        case .fan: "Fans"
        case .voltage: "Voltage"
        case .current: "Current"
        case .other: "Other"
        }
    }
}

public enum SensorUnit: String, Sendable {
    case celsius = "°C"
    case rpm = "RPM"
    case watts = "W"
    case volts = "V"
    case amps = "A"
    case none = ""
}

public struct SensorReading: Sendable, Identifiable, Equatable {
    public let key: String
    public let name: String
    public let category: SensorCategory
    public let unit: SensorUnit
    public let value: Double

    public var id: String { key }

    public init(key: String, name: String, category: SensorCategory, unit: SensorUnit, value: Double) {
        self.key = key
        self.name = name
        self.category = category
        self.unit = unit
        self.value = value
    }

    public var formattedValue: String {
        switch unit {
        case .celsius: String(format: "%.1f °C", value)
        case .rpm: String(format: "%.0f RPM", value)
        case .watts: String(format: "%.2f W", value)
        case .volts: String(format: "%.2f V", value)
        case .amps: String(format: "%.2f A", value)
        case .none: String(format: "%.2f", value)
        }
    }
}

public struct FanReading: Sendable, Identifiable, Equatable {
    public let index: Int
    public let actual: Double
    public let minimum: Double?
    public let maximum: Double?

    public var id: Int { index }

    public init(index: Int, actual: Double, minimum: Double?, maximum: Double?) {
        self.index = index
        self.actual = actual
        self.minimum = minimum
        self.maximum = maximum
    }

    /// Where the fan sits between its documented minimum and maximum.
    public var fraction: Double? {
        guard let minimum, let maximum, maximum > minimum else { return nil }
        return Swift.max(0, Swift.min(1, (actual - minimum) / (maximum - minimum)))
    }
}

/// Hardware sensor readings. Activity Monitor exposes none of this; every comparable
/// third-party monitor does, so it is the clearest place to go beyond parity.
public struct SensorSample: Sendable, Equatable {
    public let cpuTemperature: Availability<Double>
    public let gpuTemperature: Availability<Double>
    public let batteryTemperature: Availability<Double>
    /// Total system power draw in watts, straight from the SMC.
    public let systemPower: Availability<Double>
    public let fans: [FanReading]
    public let all: [SensorReading]

    public init(
        cpuTemperature: Availability<Double>, gpuTemperature: Availability<Double>,
        batteryTemperature: Availability<Double>, systemPower: Availability<Double>,
        fans: [FanReading], all: [SensorReading]
    ) {
        self.cpuTemperature = cpuTemperature
        self.gpuTemperature = gpuTemperature
        self.batteryTemperature = batteryTemperature
        self.systemPower = systemPower
        self.fans = fans
        self.all = all
    }
}

// MARK: - SMC client

/// Apple System Management Controller client.
///
/// API tier (AGENTS.md section 35): this is **Tier 3**. The transport is entirely public
/// IOKit (`IOServiceOpen` on `AppleSMC`, `IOConnectCallStructMethod`), but the key names,
/// selector and struct layout are undocumented and reverse engineered. There is no public
/// API for machine temperatures, fan speed or power draw at all, and every comparable
/// monitor (iStat Menus, Stats, smcFanControl) uses this same interface.
///
/// Consequences are handled rather than assumed: nothing is hardcoded about which sensors
/// exist. Keys are discovered at runtime, read, and kept only if they return a physically
/// plausible value, so a machine with a different sensor set degrades to fewer readings
/// instead of showing nonsense. If the connection cannot be opened the whole subsystem
/// reports unavailable.
///
/// Spectra only ever **reads** the SMC. Fan control is deliberately not implemented:
/// writing SMC keys can override thermal management, and that is not a risk a monitoring
/// tool should take on a user's behalf.
public final class SMCService {

    // The kernel struct is 80 bytes. Swift packs `SMCKeyInfoData` to 9 bytes where C pads
    // it to 12, which silently makes every call fail, so the padding is explicit.
    private struct SMCVersion {
        var major: UInt8 = 0, minor: UInt8 = 0, build: UInt8 = 0, reserved: UInt8 = 0
        var release: UInt16 = 0
    }
    private struct SMCPLimitData {
        var version: UInt16 = 0, length: UInt16 = 0
        var cpuPLimit: UInt32 = 0, gpuPLimit: UInt32 = 0, memPLimit: UInt32 = 0
    }
    private struct SMCKeyInfoData {
        var dataSize: UInt32 = 0
        var dataType: UInt32 = 0
        var dataAttributes: UInt8 = 0
        var pad0: UInt8 = 0, pad1: UInt8 = 0, pad2: UInt8 = 0
    }
    private struct SMCKeyData {
        var key: UInt32 = 0
        var vers = SMCVersion()
        var pLimitData = SMCPLimitData()
        var keyInfo = SMCKeyInfoData()
        var result: UInt8 = 0
        var status: UInt8 = 0
        var data8: UInt8 = 0
        var data32: UInt32 = 0
        var bytes: (UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,
                    UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,
                    UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,
                    UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8,UInt8) =
            (0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0,0)
    }

    private enum Selector {
        static let handleYPCEvent: UInt32 = 2
        static let readBytes: UInt8 = 5
        static let readIndex: UInt8 = 8
        static let readKeyInfo: UInt8 = 9
    }

    private var connection: io_connect_t = 0
    /// key -> keyInfo, cached at discovery so each sample costs one IOKit call, not two.
    private var known: [String: SMCKeyInfoData] = [:]
    private var discovered = false

    public init?() {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        guard IOServiceOpen(service, mach_task_self_, 0, &connection) == KERN_SUCCESS else {
            return nil
        }
    }

    deinit {
        if connection != 0 { IOServiceClose(connection) }
    }

    // MARK: FourCC

    private static func fourCC(_ text: String) -> UInt32 {
        var result: UInt32 = 0
        for byte in text.utf8.prefix(4) { result = (result << 8) | UInt32(byte) }
        return result
    }

    private static func string(from value: UInt32) -> String {
        let bytes = [
            UInt8((value >> 24) & 0xff), UInt8((value >> 16) & 0xff),
            UInt8((value >> 8) & 0xff), UInt8(value & 0xff),
        ]
        return String(bytes: bytes, encoding: .ascii) ?? "????"
    }

    // MARK: Raw access

    private func call(_ input: inout SMCKeyData, _ output: inout SMCKeyData) -> Bool {
        var outputSize = MemoryLayout<SMCKeyData>.size
        let result = IOConnectCallStructMethod(
            connection, Selector.handleYPCEvent,
            &input, MemoryLayout<SMCKeyData>.size,
            &output, &outputSize
        )
        return result == KERN_SUCCESS && output.result == 0
    }

    private func keyInfo(for key: UInt32) -> SMCKeyInfoData? {
        var input = SMCKeyData(), output = SMCKeyData()
        input.key = key
        input.data8 = Selector.readKeyInfo
        return call(&input, &output) ? output.keyInfo : nil
    }

    private func decode(key: UInt32, info: SMCKeyInfoData) -> Double? {
        guard info.dataSize > 0, info.dataSize <= 32 else { return nil }
        var input = SMCKeyData(), output = SMCKeyData()
        input.key = key
        input.data8 = Selector.readBytes
        input.keyInfo = info
        guard call(&input, &output) else { return nil }

        let bytes = withUnsafeBytes(of: output.bytes) { Array($0.prefix(Int(info.dataSize))) }
        switch Self.string(from: info.dataType) {
        case "flt ":
            guard bytes.count == 4 else { return nil }
            let value = bytes.withUnsafeBytes { $0.loadUnaligned(as: Float.self) }
            return value.isFinite ? Double(value) : nil
        case "ui8 ", "ui16", "ui32":
            var value: UInt32 = 0
            for byte in bytes { value = (value << 8) | UInt32(byte) }
            return Double(value)
        case "sp78":
            // Intel-era fixed point: signed 8.8.
            guard bytes.count == 2 else { return nil }
            let raw = Int16(bitPattern: (UInt16(bytes[0]) << 8) | UInt16(bytes[1]))
            return Double(raw) / 256.0
        default:
            return nil
        }
    }

    /// Reads a key by name, using the cached descriptor when discovery has run.
    public func read(_ key: String) -> Double? {
        let code = Self.fourCC(key)
        if let info = known[key] { return decode(key: code, info: info) }
        guard let info = keyInfo(for: code) else { return nil }
        known[key] = info
        return decode(key: code, info: info)
    }

    /// Enumerates every SMC key once and keeps those that decode to a usable number.
    ///
    /// Runs a single time; the descriptor cache makes subsequent samples cheap.
    @discardableResult
    public func discoverKeys() -> [String] {
        guard !discovered else { return Array(known.keys) }
        discovered = true

        guard let countInfo = keyInfo(for: Self.fourCC("#KEY")),
              let rawCount = decode(key: Self.fourCC("#KEY"), info: countInfo),
              rawCount > 0, rawCount < 20000
        else { return [] }

        for index in 0..<UInt32(rawCount) {
            var input = SMCKeyData(), output = SMCKeyData()
            input.data8 = Selector.readIndex
            input.data32 = index
            guard call(&input, &output) else { continue }

            let name = Self.string(from: output.key)
            // Only sensor families are of interest; the rest are configuration keys.
            guard let first = name.first, "TFPVI".contains(first) else { continue }
            guard let info = keyInfo(for: output.key) else { continue }
            known[name] = info
        }
        return Array(known.keys)
    }

    /// Every discovered key that currently returns a plausible reading.
    public func readAll() -> [SensorReading] {
        discoverKeys()
        var readings: [SensorReading] = []
        readings.reserveCapacity(known.count)

        for (key, info) in known {
            guard let value = decode(key: Self.fourCC(key), info: info) else { continue }
            guard let descriptor = SensorNaming.describe(key: key, value: value) else { continue }
            readings.append(
                SensorReading(
                    key: key, name: descriptor.name, category: descriptor.category,
                    unit: descriptor.unit, value: value
                )
            )
        }
        return readings.sorted { ($0.category.rawValue, $0.key) < ($1.category.rawValue, $1.key) }
    }
}

// MARK: - Key naming

/// Maps SMC keys to categories and human names.
///
/// Apple publishes no key list, so this classifies by the documented-by-convention prefix
/// families and validates by range. Anything outside a physically plausible range is
/// dropped rather than displayed, which is what keeps an unknown machine from showing
/// nonsense readings.
enum SensorNaming {
    struct Descriptor {
        let name: String
        let category: SensorCategory
        let unit: SensorUnit
    }

    static func describe(key: String, value: Double) -> Descriptor? {
        guard value.isFinite else { return nil }
        let prefix = String(key.prefix(2))

        switch key.first {
        case "T":
            // Temperatures: reject anything outside a range a real sensor can report.
            guard value > 5, value < 130 else { return nil }
            switch prefix {
            case "Tp": return Descriptor(name: "CPU performance core \(key)", category: .cpu, unit: .celsius)
            case "Te": return Descriptor(name: "CPU efficiency core \(key)", category: .cpu, unit: .celsius)
            case "TC": return Descriptor(name: "CPU \(key)", category: .cpu, unit: .celsius)
            case "Tg", "TG": return Descriptor(name: "GPU \(key)", category: .gpu, unit: .celsius)
            case "TB": return Descriptor(name: "Battery \(key)", category: .battery, unit: .celsius)
            case "Tm", "TM": return Descriptor(name: "Memory \(key)", category: .memory, unit: .celsius)
            case "Ts", "TA", "Ta": return Descriptor(name: "Ambient \(key)", category: .ambient, unit: .celsius)
            default: return Descriptor(name: "Sensor \(key)", category: .other, unit: .celsius)
            }
        case "F":
            // Fan keys are a mix of speeds and configuration; only speeds are useful here.
            guard value >= 0, value < 12000 else { return nil }
            guard key.count == 4, key.dropFirst(2).first != nil else { return nil }
            let suffix = String(key.suffix(2))
            let names = ["Ac": "actual", "Mn": "minimum", "Mx": "maximum", "Tg": "target"]
            guard let role = names[suffix] else { return nil }
            return Descriptor(name: "Fan \(key.dropFirst().prefix(1)) \(role)", category: .fan, unit: .rpm)
        case "P":
            guard value > 0.01, value < 500 else { return nil }
            return Descriptor(name: "Power \(key)", category: .power, unit: .watts)
        case "V":
            guard value > 0.01, value < 60 else { return nil }
            return Descriptor(name: "Voltage \(key)", category: .voltage, unit: .volts)
        case "I":
            guard value > 0.01, value < 100 else { return nil }
            return Descriptor(name: "Current \(key)", category: .current, unit: .amps)
        default:
            return nil
        }
    }
}

// MARK: - Collector

public final class SensorCollector {
    private let smc: SMCService?
    private var unavailableReason: MetricUnavailableReason?

    public init() {
        if let service = SMCService() {
            smc = service
            service.discoverKeys()
        } else {
            smc = nil
            unavailableReason = .notSupported("The system management controller is not reachable")
        }
    }

    public func reset() {}

    public func sample() -> Availability<SensorSample> {
        guard let smc else {
            return .unavailable(unavailableReason ?? .notSupported("No SMC"))
        }
        let readings = smc.readAll()
        guard !readings.isEmpty else {
            return .unavailable(.notSupported("This Mac reports no readable sensors"))
        }

        func average(_ category: SensorCategory) -> Availability<Double> {
            let values = readings.filter { $0.category == category && $0.unit == .celsius }
                .map(\.value)
            guard !values.isEmpty else {
                return .unavailable(.notSupported("No \(category.displayName.lowercased()) sensor on this Mac"))
            }
            return .available(values.reduce(0, +) / Double(values.count))
        }

        // PSTR is total system power on Apple Silicon; fall back to the largest plausible
        // power rail if it is absent rather than guessing a formula.
        let systemPower: Availability<Double>
        if let total = smc.read("PSTR"), total > 0.01, total < 500 {
            systemPower = .available(total)
        } else if let largest = readings.filter({ $0.category == .power }).map(\.value).max() {
            systemPower = .available(largest)
        } else {
            systemPower = .unavailable(.notSupported("No power sensor on this Mac"))
        }

        return .available(
            SensorSample(
                cpuTemperature: average(.cpu),
                gpuTemperature: average(.gpu),
                batteryTemperature: average(.battery),
                systemPower: systemPower,
                fans: readFans(smc),
                all: readings
            )
        )
    }

    private func readFans(_ smc: SMCService) -> [FanReading] {
        guard let count = smc.read("FNum"), count > 0, count < 10 else { return [] }
        return (0..<Int(count)).compactMap { index in
            guard let actual = smc.read("F\(index)Ac"), actual >= 0 else { return nil }
            return FanReading(
                index: index,
                actual: actual,
                minimum: smc.read("F\(index)Mn"),
                maximum: smc.read("F\(index)Mx")
            )
        }
    }
}
