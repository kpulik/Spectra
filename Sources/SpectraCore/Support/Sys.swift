import Darwin
import Foundation

/// Thin, safe wrappers over the BSD/Mach primitives Spectra depends on.
///
/// Every function here is a documented public interface (`sysctl(3)`, `sysctlbyname(3)`,
/// `host_statistics(3)`, `libproc`). No private frameworks or undocumented SPI.
public enum Sys {

    // MARK: - sysctl

    public static func int32(_ name: String) -> Int32? {
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
        return value
    }

    public static func uint64(_ name: String) -> UInt64? {
        var value: UInt64 = 0
        var size = MemoryLayout<UInt64>.size
        guard sysctlbyname(name, &value, &size, nil, 0) == 0 else { return nil }
        return value
    }

    public static func string(_ name: String) -> String? {
        var size = 0
        guard sysctlbyname(name, nil, &size, nil, 0) == 0, size > 0 else { return nil }
        var buf = [CChar](repeating: 0, count: size)
        guard sysctlbyname(name, &buf, &size, nil, 0) == 0 else { return nil }
        return String(cString: buf)
    }

    /// Reads a fixed-layout struct from a named sysctl.
    public static func value<T>(_ name: String, as type: T.Type) -> T? {
        let out = UnsafeMutablePointer<T>.allocate(capacity: 1)
        defer { out.deallocate() }
        var size = MemoryLayout<T>.size
        guard sysctlbyname(name, out, &size, nil, 0) == 0, size == MemoryLayout<T>.size else {
            return nil
        }
        return out.pointee
    }

    // MARK: - Host

    /// The page size that `host_statistics64` counts are expressed in.
    ///
    /// This is **not** safe to hardcode: verified 16384 on Apple Silicon (M4 Pro) against
    /// `vm_stat`, while Intel Macs report 4096. Always ask the kernel.
    public static let pageSize: UInt64 = {
        var size: vm_size_t = 0
        guard host_page_size(mach_host_self(), &size) == KERN_SUCCESS, size > 0 else {
            return UInt64(vm_kernel_page_size)
        }
        return UInt64(size)
    }()

    public static var physicalMemory: UInt64 { ProcessInfo.processInfo.physicalMemory }
    public static var processorCount: Int { ProcessInfo.processInfo.processorCount }
    public static var activeProcessorCount: Int { ProcessInfo.processInfo.activeProcessorCount }
    public static var systemUptime: TimeInterval { ProcessInfo.processInfo.systemUptime }

    public static var machineModel: String? { string("hw.model") }
    public static var cpuBrand: String? { string("machdep.cpu.brand_string") }

    /// Boot time, used to derive absolute process start dates.
    public static var bootTime: Date? {
        guard let tv = value("kern.boottime", as: timeval.self) else { return nil }
        return Date(timeIntervalSince1970: Double(tv.tv_sec) + Double(tv.tv_usec) / 1_000_000)
    }

    /// `1` normal, `2` warn, `4` critical — the kernel's own memory pressure level.
    public static var memoryPressureRaw: Int32? { int32("kern.memorystatus_vm_pressure_level") }

    /// Percentage of memory the kernel considers free.
    public static var memoryStatusLevel: Int32? { int32("kern.memorystatus_level") }

    // MARK: - Users

    private static let userNameCache = UserNameCache()

    public static func userName(uid: uid_t) -> String? { userNameCache.name(for: uid) }
}

/// `getpwuid` hits the directory service; cache it. Process lists resolve the same
/// handful of uids hundreds of times per sample.
private final class UserNameCache: @unchecked Sendable {
    private var cache: [uid_t: String?] = [:]
    private let lock = NSLock()

    func name(for uid: uid_t) -> String? {
        lock.lock()
        if let hit = cache[uid] { lock.unlock(); return hit }
        lock.unlock()

        var resolved: String?
        if let pw = getpwuid(uid) {
            resolved = String(cString: pw.pointee.pw_name)
        }
        lock.lock()
        cache[uid] = resolved
        lock.unlock()
        return resolved
    }
}
