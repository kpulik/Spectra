import Darwin
import Foundation
import IOKit

guard CommandLine.arguments.count == 2,
      let pid = pid_t(CommandLine.arguments[1]) else {
    fputs("usage: OverheadProbe <pid>\n", stderr)
    exit(EXIT_FAILURE)
}

var usage = rusage_info_v4()
let usageResult = withUnsafeMutablePointer(to: &usage) { pointer in
    pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
        proc_pid_rusage(pid, RUSAGE_INFO_V4, $0)
    }
}
guard usageResult == 0 else {
    fputs("process unavailable\n", stderr)
    exit(EXIT_FAILURE)
}

var task = proc_taskinfo()
let taskSize = Int32(MemoryLayout<proc_taskinfo>.size)
let taskResult = proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &task, taskSize)
let threads = taskResult == taskSize ? Int(task.pti_threadnum) : -1

let battery = batteryProperties()
// Charge must come from the nested BatteryData. Top-level CurrentCapacity/MaxCapacity read
// 76/100 on Apple Silicon: that is state of charge as a percentage, not mAh, so treating it
// as charge understates the energy change by about the battery's mAh-per-point. See CLAUDE.md.
let batteryData = battery["BatteryData"] as? [String: Any] ?? [:]
let wakeups = usage.ri_pkg_idle_wkups + usage.ri_interrupt_wkups
let fields: [String] = [
    String(format: "%.3f", Date().timeIntervalSince1970),
    String(usage.ri_user_time + usage.ri_system_time),
    String(usage.ri_phys_footprint),
    String(threads),
    String(wakeups),
    String(usage.ri_diskio_bytesread),
    String(usage.ri_diskio_byteswritten),
    batteryData.integer("RemainingCapacity"),
    batteryData.integer("FullChargeCapacity"),
    battery.integer("Amperage"),
    battery.integer("Voltage"),
    battery.boolean("ExternalConnected"),
]
print(fields.joined(separator: ","))

private func batteryProperties() -> [String: Any] {
    let service = IOServiceGetMatchingService(
        kIOMainPortDefault,
        IOServiceMatching("AppleSmartBattery")
    )
    guard service != 0 else { return [:] }
    defer { IOObjectRelease(service) }

    var properties: Unmanaged<CFMutableDictionary>?
    guard IORegistryEntryCreateCFProperties(
        service,
        &properties,
        kCFAllocatorDefault,
        0
    ) == KERN_SUCCESS else { return [:] }
    return properties?.takeRetainedValue() as? [String: Any] ?? [:]
}

private extension Dictionary where Key == String, Value == Any {
    func integer(_ key: String) -> String {
        (self[key] as? NSNumber).map { String($0.int64Value) } ?? ""
    }

    func boolean(_ key: String) -> String {
        (self[key] as? NSNumber).map { $0.boolValue ? "true" : "false" } ?? ""
    }
}
