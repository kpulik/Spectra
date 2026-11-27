import Foundation

/// Which power of two or ten byte quantities are scaled by.
public enum ByteUnitSystem: String, Sendable, Codable, CaseIterable {
    /// 1 KiB = 1024 bytes. Labels are KiB/MiB/GiB.
    case binary
    /// 1 KB = 1000 bytes. Labels are KB/MB/GB.
    case decimal

    public var divisor: Double { self == .binary ? 1024 : 1000 }

    var units: [String] {
        self == .binary
            ? ["B", "KiB", "MiB", "GiB", "TiB", "PiB"]
            : ["B", "KB", "MB", "GB", "TB", "PB"]
    }

    public var displayName: String {
        self == .binary ? "Binary (KiB, MiB, GiB)" : "Decimal (KB, MB, GB)"
    }
}

/// Display formatting.
///
/// Unit convention (AGENTS.md section 60): one system is applied to **every** byte
/// quantity in the app, and the label always matches the arithmetic. The default is
/// binary, because memory is universally quoted that way: a Mac sold as "24 GB" has
/// 25,769,803,776 bytes, which decimal scaling would render as "25.8 GB" and look wrong
/// against About This Mac and Activity Monitor. Rendering throughput in MiB/s is the
/// price of never mixing conventions; users who prefer decimal can switch the whole app
/// at once in Preferences, which keeps it consistent either way.
///
/// Exact byte counts remain available in detail views and tooltips (section 61).
public enum Format {
    /// Set once at launch from preferences. Reads vastly outnumber writes and a torn read
    /// would at worst mislabel a single frame, so this is left unsynchronised deliberately.
    public nonisolated(unsafe) static var unitSystem: ByteUnitSystem = .binary

    /// `823 KiB`, `2.4 MiB`, `8.2 GiB`. Scales precision so values stay readable.
    public static func bytes(_ value: UInt64) -> String {
        byteString(Double(value), suffix: "")
    }

    public static func bytes(_ value: Double) -> String {
        byteString(value, suffix: "")
    }

    /// `2.4 MiB/s`
    public static func byteRate(_ value: Double) -> String {
        byteString(value, suffix: "/s")
    }

    private static func byteString(_ value: Double, suffix: String) -> String {
        let v = max(0, value)
        let system = unitSystem
        let units = system.units
        let divisor = system.divisor
        var scaled = v
        var idx = 0
        while scaled >= divisor, idx < units.count - 1 {
            scaled /= divisor
            idx += 1
        }
        let decimals: Int
        switch idx {
        case 0: decimals = 0                       // bytes are always whole
        default: decimals = scaled < 10 ? 1 : 0    // 4.2 MB but 842 MB
        }
        return "\(number(scaled, decimals: decimals)) \(units[idx])\(suffix)"
    }

    /// Exact byte count with thousands separators, for detail views.
    public static func exactBytes(_ value: UInt64) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        return (f.string(from: NSNumber(value: value)) ?? "\(value)") + " bytes"
    }

    /// `18%`, `7.4%`. Input is a percentage (0...100), not a fraction.
    public static func percent(_ value: Double, decimals: Int? = nil) -> String {
        let d = decimals ?? (value >= 10 || value == 0 ? 0 : 1)
        return "\(number(value, decimals: d))%"
    }

    /// Percentage from a 0...1 fraction.
    public static func percentFraction(_ value: Double, decimals: Int? = nil) -> String {
        percent(value * 100, decimals: decimals)
    }

    /// `4.2K/s` for packet and operation rates.
    public static func countRate(_ value: Double) -> String {
        count(value) + "/s"
    }

    public static func count(_ value: Double) -> String {
        let v = max(0, value)
        if v < 1000 { return number(v, decimals: v < 10 && v != rounded(v) ? 1 : 0) }
        if v < 1_000_000 { return number(v / 1000, decimals: v < 10_000 ? 1 : 0) + "K" }
        return number(v / 1_000_000, decimals: 1) + "M"
    }

    /// CPU time as `1:23:45.67` / `4:07.31` — Activity Monitor's format.
    public static func cpuTime(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "—" }
        let total = Int(seconds)
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        let hundredths = Int((seconds - Double(total)) * 100)
        if h > 0 {
            return String(format: "%d:%02d:%02d.%02d", h, m, s, hundredths)
        }
        return String(format: "%d:%02d.%02d", m, s, hundredths)
    }

    /// `3d 4h`, `2h 14m`, `47s` — for uptime and process age.
    public static func duration(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "—" }
        let t = Int(seconds)
        let d = t / 86400, h = (t % 86400) / 3600, m = (t % 3600) / 60, s = t % 60
        if d > 0 { return "\(d)d \(h)h" }
        if h > 0 { return "\(h)h \(m)m" }
        if m > 0 { return "\(m)m \(s)s" }
        return "\(s)s"
    }

    private static func number(_ v: Double, decimals: Int) -> String {
        String(format: "%.\(decimals)f", v)
    }

    private static func rounded(_ v: Double) -> Double { (v * 10).rounded() / 10 }
}
