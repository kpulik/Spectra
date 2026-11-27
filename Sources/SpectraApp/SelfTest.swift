import Darwin
import Foundation
import SpectraCore

/// Data-layer validation harness, run with `Spectra --selftest`.
///
/// This exists because the UI must never be the thing that tells us whether the numbers
/// are right (AGENTS.md section 99). It samples the live machine twice so interval
/// metrics have a real delta, prints what every collector produced, and asserts the
/// invariants that would indicate broken maths. Exits non-zero on any failure.
enum SelfTest {

    private nonisolated(unsafe) static var failures: [String] = []

    static func run() async {
        setvbuf(stdout, nil, _IONBF, 0)
        print("Spectra data-layer self-test")
        print("machine: \(Sys.machineModel ?? "unknown")  cpu: \(Sys.cpuBrand ?? "unknown")")
        print("cores: \(Sys.processorCount) active: \(Sys.activeProcessorCount)")
        print("page size: \(Sys.pageSize) bytes   physical memory: \(Format.bytes(Sys.physicalMemory))")
        print(String(repeating: "-", count: 72))

        let sampler = MetricsSampler()

        // nettop needs several seconds to produce its first sample, so start it up front.
        await sampler.setNetworkMonitoring(enabled: true, interval: 1)

        // First pass seeds the deltas; interval metrics are expected to be unavailable.
        _ = await sampler.sampleSystem()
        _ = await sampler.sampleProcesses()
        try? await Task.sleep(nanoseconds: 900_000_000)

        _ = await sampler.sampleSystem()
        _ = await sampler.sampleProcesses()
        // nettop takes about five seconds to produce its first sample, and rates need a
        // second one, so this wait is deliberately generous.
        try? await Task.sleep(nanoseconds: 25_000_000_000)

        let system = await sampler.sampleSystem()
        let processes = await sampler.sampleProcesses()

        reportCPU(system)
        reportMemory(system)
        reportGPU(system)
        reportDisk(system)
        reportDiskHealth(system)
        reportNetwork(system)
        reportPower(system)
        reportProcesses(processes)
        reportSensors(system)
        reportBatteryAndAssertions(system)
        await reportAttribution(processes, sampler: sampler)
        reportSafety(processes)
        reportHistory()
        await sampler.setNetworkMonitoring(enabled: false)

        print(String(repeating: "-", count: 72))
        if failures.isEmpty {
            print("PASS: all invariants held")
            exit(0)
        } else {
            print("FAIL (\(failures.count)):")
            for failure in failures { print("  - \(failure)") }
            exit(1)
        }
    }

    private static func check(_ condition: Bool, _ message: String) {
        if !condition { failures.append(message) }
    }

    // MARK: - Reports

    private static func reportCPU(_ system: SystemSnapshot) {
        print("\nCPU")
        guard let cpu = system.cpu.value else {
            check(false, "CPU unavailable on second sample: \(system.cpu.reason?.displayText ?? "")")
            print("  unavailable: \(system.cpu.reason?.displayText ?? "")")
            return
        }
        let t = cpu.total
        print("  total busy \(Format.percentFraction(t.busy))  user \(Format.percentFraction(t.user)) system \(Format.percentFraction(t.system)) idle \(Format.percentFraction(t.idle))")
        print("  interval \(String(format: "%.3f", cpu.interval))s  cores reported \(cpu.perCore.count)")
        if let load = cpu.loadAverage {
            print("  load average \(load.map { String(format: "%.2f", $0) }.joined(separator: " "))")
        }

        let sum = t.user + t.system + t.nice + t.idle
        check(abs(sum - 1.0) < 0.01, "CPU fractions sum to \(sum), expected 1.0")
        check(t.busy >= 0 && t.busy <= 1, "CPU busy fraction out of range: \(t.busy)")
        check(cpu.perCore.count == Sys.processorCount,
              "per-core count \(cpu.perCore.count) != processorCount \(Sys.processorCount)")
        for (index, core) in cpu.perCore.enumerated() {
            let coreSum = core.user + core.system + core.nice + core.idle
            check(abs(coreSum - 1.0) < 0.01, "core \(index) fractions sum to \(coreSum)")
        }
    }

    private static func reportMemory(_ system: SystemSnapshot) {
        print("\nMemory")
        let m = system.memory
        print("  used \(Format.bytes(m.used)) of \(Format.bytes(m.total)) (\(Format.percentFraction(m.usedFraction)))")
        print("  app \(Format.bytes(m.appMemory))  wired \(Format.bytes(m.wired))  compressed \(Format.bytes(m.compressed))  cached files \(Format.bytes(m.cachedFiles))")
        switch m.pressureLevel {
        case .available(let level): print("  pressure: \(level.displayName)")
        case .unavailable(let reason): print("  pressure unavailable: \(reason.displayText)")
        }
        if let free = m.freePercentage.value { print("  kernel free level: \(Format.percent(free))") }
        if let swapIn = m.swapInRate.value, let swapOut = m.swapOutRate.value {
            print("  swap in \(Format.count(swapIn))/s  out \(Format.count(swapOut))/s")
        }
        if let swap = system.swap.value {
            print("  swap file: \(Format.bytes(swap.used)) used of \(Format.bytes(swap.total))")
            check(swap.used <= swap.total || swap.total == 0, "swap used exceeds total")
        }

        check(m.total > 0, "physical memory reported as zero")
        check(m.used <= m.total, "memory used \(m.used) exceeds total \(m.total)")
        check(m.pressureLevel.isAvailable, "memory pressure level unavailable")
        // Page accounting should land near physical memory; a wrong page-size constant
        // shows up here as a factor-of-four error.
        let accounted = m.free + m.active + m.inactive + m.speculative + m.wired + m.compressed
        let ratio = Double(accounted) / Double(m.total)
        print("  page accounting covers \(Format.percentFraction(ratio)) of physical memory")
        check(ratio > 0.75 && ratio < 1.10,
              "page accounting is \(Format.percentFraction(ratio)) of RAM, page size likely wrong")
    }

    private static func reportGPU(_ system: SystemSnapshot) {
        print("\nGPU")
        guard let gpu = system.gpu.value else {
            print("  unavailable: \(system.gpu.reason?.displayText ?? "")")
            return
        }
        print("  \(gpu.name)")
        func show(_ label: String, _ value: Availability<Double>) {
            switch value {
            case .available(let v):
                print("  \(label): \(Format.percent(v))")
                check(v >= 0 && v <= 100, "\(label) out of range: \(v)")
            case .unavailable(let r): print("  \(label): unavailable (\(r.displayText))")
            }
        }
        show("device utilisation", gpu.deviceUtilization)
        show("renderer utilisation", gpu.rendererUtilization)
        show("tiler utilisation", gpu.tilerUtilization)
        if let inUse = gpu.inUseMemory.value { print("  in-use memory: \(Format.bytes(inUse))") }
    }

    private static func reportDisk(_ system: SystemSnapshot) {
        print("\nDisk")
        guard let disk = system.disk.value else {
            check(false, "disk unavailable: \(system.disk.reason?.displayText ?? "")")
            print("  unavailable")
            return
        }
        print("  read \(Format.byteRate(disk.readRate))  write \(Format.byteRate(disk.writeRate))")
        print("  ops read \(Format.countRate(disk.readOpsRate))  write \(Format.countRate(disk.writeOpsRate))")
        print("  lifetime read \(Format.bytes(disk.readBytesTotal))  written \(Format.bytes(disk.writeBytesTotal))")
        print("  devices: \(disk.devices.map(\.name).joined(separator: ", "))")
        check(disk.readRate >= 0 && disk.writeRate >= 0, "negative disk rate")
        check(!disk.devices.isEmpty, "no disk devices found")
    }

    private static func reportDiskHealth(_ system: SystemSnapshot) {
        print("\nStartup disk health")
        switch system.diskHealth {
        case .available(let health):
            print("  \(health.deviceIdentifier): SMART \(health.smartStatus)")
            if let used = health.percentageUsed {
                print("  wear used: \(used)%\(health.remainingLifePercent.map { ", remaining life \($0)%" } ?? "")")
                check((0...100).contains(used), "implausible startup-disk wear \(used)%")
            }
            if let spare = health.availableSpare {
                print("  available spare: \(spare)%")
                check((0...100).contains(spare), "implausible startup-disk spare \(spare)%")
            }
            if let errors = health.mediaErrors { print("  media errors: \(errors)") }
            if let hours = health.powerOnHours { print("  power-on hours: \(hours)") }
        case .unavailable(let reason):
            print("  unavailable: \(reason.displayText)")
        }
    }

    private static func reportNetwork(_ system: SystemSnapshot) {
        print("\nNetwork")
        guard let net = system.network.value else {
            check(false, "network unavailable: \(system.network.reason?.displayText ?? "")")
            print("  unavailable")
            return
        }
        print("  in \(Format.byteRate(net.bytesInRate))  out \(Format.byteRate(net.bytesOutRate))")
        print("  packets in \(Format.countRate(net.packetsInRate))  out \(Format.countRate(net.packetsOutRate))")
        for interface in net.interfaces.prefix(4) {
            print("  \(interface.id) [\(interface.kind.rawValue)] in \(Format.bytes(interface.bytesIn)) out \(Format.bytes(interface.bytesOut))")
        }
        check(net.bytesInRate >= 0 && net.bytesOutRate >= 0, "negative network rate")
        check(!net.interfaces.contains { $0.kind == .loopback },
              "loopback leaked into machine network totals")
    }

    private static func reportPower(_ system: SystemSnapshot) {
        print("\nPower and thermal")
        print("  thermal state: \(system.thermal.state.displayName)  low power mode: \(system.thermal.lowPowerMode)")
        guard let power = system.power.value else {
            print("  power unavailable: \(system.power.reason?.displayText ?? "")")
            return
        }
        print("  source: \(power.source.rawValue)  battery present: \(power.hasBattery)")
        if let percentage = power.percentage.value {
            print("  charge: \(Format.percent(percentage))  charging: \(power.isCharging)")
            check(percentage >= 0 && percentage <= 100, "battery percentage out of range")
        }
        if let minutes = power.timeToEmptyMinutes.value { print("  time to empty: \(minutes) min") }
    }

    private static func reportProcesses(_ set: ProcessSnapshotSet) {
        print("\nProcesses")
        print("  \(set.processes.count) processes, \(set.restrictedCount) restricted by permissions")
        print("  enumeration took \(String(format: "%.1f", set.collectionDuration * 1000)) ms")

        check(!set.processes.isEmpty, "process enumeration returned nothing")
        check(set.processes.contains { $0.pid == 1 }, "launchd (pid 1) missing from process list")

        let identities = Set(set.processes.map(\.identity))
        check(identities.count == set.processes.count,
              "duplicate process identities: \(set.processes.count - identities.count)")

        let withCPU = set.processes.filter { $0.cpuPercent.isAvailable }
        print("  \(withCPU.count) processes reported CPU, \(set.processes.count - withCPU.count) did not")
        check(!withCPU.isEmpty, "no process reported a CPU percentage")

        let totalCPU = withCPU.compactMap { $0.cpuPercent.value }.reduce(0, +)
        let ceiling = Double(Sys.processorCount) * 100
        print("  summed process CPU: \(Format.percent(totalCPU)) (ceiling \(Format.percent(ceiling)))")
        check(totalCPU <= ceiling * 1.2,
              "summed process CPU \(totalCPU)% exceeds \(ceiling)% ceiling, delta maths likely wrong")
        for process in withCPU {
            let value = process.cpuPercent.value ?? 0
            check(value >= 0, "\(process.name) reported negative CPU \(value)")
        }

        print("\n  Top CPU:")
        for process in set.processes
            .filter({ $0.cpuPercent.isAvailable })
            .sorted(by: { ($0.cpuPercent.value ?? 0) > ($1.cpuPercent.value ?? 0) })
            .prefix(5) {
            let memory = process.memoryFootprint.value.map { Format.bytes($0) } ?? "restricted"
            print("    \(pad(process.name, 34)) pid \(pad(String(process.pid), 7)) cpu \(pad(Format.percent(process.cpuPercent.value ?? 0), 7)) mem \(memory)")
        }

        print("\n  Top memory:")
        for process in set.processes
            .filter({ $0.memoryFootprint.isAvailable })
            .sorted(by: { ($0.memoryFootprint.value ?? 0) > ($1.memoryFootprint.value ?? 0) })
            .prefix(5) {
            print("    \(pad(process.name, 34)) pid \(pad(String(process.pid), 7)) mem \(Format.bytes(process.memoryFootprint.value ?? 0))")
        }

        // Restricted rows must still carry usable identity, or the table is useless for
        // the ~30% of processes owned by root.
        let restricted = set.processes.filter(\.isRestricted)
        let restrictedWithPath = restricted.filter { $0.executablePath != nil }
        print("\n  restricted processes with an executable path: \(restrictedWithPath.count)/\(restricted.count)")
        if !restricted.isEmpty {
            check(Double(restrictedWithPath.count) / Double(restricted.count) > 0.8,
                  "most restricted processes lack identity data")
            check(restricted.allSatisfy { $0.cpuPercent.value == nil },
                  "a restricted process reported a CPU value")
        }
    }

    private static func reportSensors(_ system: SystemSnapshot) {
        print("\nHardware sensors (SMC)")
        guard let sensors = system.sensors.value else {
            print("  unavailable: \(system.sensors.reason?.displayText ?? "")")
            return
        }
        func show(_ label: String, _ value: Availability<Double>, _ unit: String) {
            switch value {
            case .available(let v): print(String(format: "  %@: %.1f %@", label, v, unit))
            case .unavailable(let r): print("  \(label): unavailable (\(r.displayText))")
            }
        }
        show("CPU temperature", sensors.cpuTemperature, "C")
        show("GPU temperature", sensors.gpuTemperature, "C")
        show("Battery temperature", sensors.batteryTemperature, "C")
        show("System power draw", sensors.systemPower, "W")
        for fan in sensors.fans {
            let range = fan.minimum.map { min in
                fan.maximum.map { " (range \(Int(min))-\(Int($0)))" } ?? ""
            } ?? ""
            print("  Fan \(fan.index): \(Int(fan.actual)) RPM\(range)")
        }
        let byCategory = Dictionary(grouping: sensors.all, by: \.category)
        print("  \(sensors.all.count) sensors readable: "
              + byCategory.map { "\($0.key.displayName) \($0.value.count)" }
                  .sorted().joined(separator: ", "))

        check(!sensors.all.isEmpty, "SMC reported no sensors")
        if let cpu = sensors.cpuTemperature.value {
            check(cpu > 5 && cpu < 130, "implausible CPU temperature \(cpu)")
        }
        if let watts = sensors.systemPower.value {
            check(watts > 0 && watts < 500, "implausible system power \(watts) W")
        }
        for fan in sensors.fans {
            check(fan.actual >= 0 && fan.actual < 12000, "implausible fan speed \(fan.actual)")
        }
    }

    private static func reportAttribution(
        _ set: ProcessSnapshotSet, sampler: MetricsSampler
    ) async {
        print("\nPer-process GPU")
        let gpuUsers = set.processes.filter { $0.gpuPercent.isAvailable }
            .sorted { ($0.gpuPercent.value ?? 0) > ($1.gpuPercent.value ?? 0) }
        print("  \(gpuUsers.count) processes reported GPU time")
        for process in gpuUsers.prefix(5) {
            print("    \(pad(process.name, 34)) \(Format.percent(process.gpuPercent.value ?? 0))")
        }
        for process in gpuUsers {
            check((process.gpuPercent.value ?? 0) >= 0, "\(process.name) negative GPU")
        }

        print("\nPer-process network (nettop)")
        let active = await sampler.networkMonitoringActive
        print("  nettop child running: \(active)")
        print("  nettop rows parsed: \(await sampler.networkRowsParsed)")
        let netUsers = set.processes.filter { ($0.networkInRate.value ?? 0) > 0 || ($0.networkOutRate.value ?? 0) > 0 }
            .sorted { ($0.networkInRate.value ?? 0) > ($1.networkInRate.value ?? 0) }
        print("  \(netUsers.count) processes reported network traffic")
        for process in netUsers.prefix(5) {
            print("    \(pad(process.name, 34)) in \(Format.byteRate(process.networkInRate.value ?? 0))  out \(Format.byteRate(process.networkOutRate.value ?? 0))")
        }
        // The whole point of nettop over libproc is that it answers for root processes.
        let restrictedWithNetwork = netUsers.filter(\.isRestricted).count
        print("  of those, \(restrictedWithNetwork) are processes libproc refused")

        print("\nEnergy model")
        let floor = await sampler.energyIdleFloorWatts
        print("  idle floor: \(floor.map { String(format: "%.2f W", $0) } ?? "not established")")
        let ranked = set.processes.filter { $0.energy.isAvailable }
            .sorted { ($0.energy.value?.score ?? 0) > ($1.energy.value?.score ?? 0) }
        print("  \(ranked.count) processes scored")
        for process in ranked.prefix(5) {
            let energy = process.energy.value
            let watts = energy?.estimatedWatts.map { String(format: "%.2f W", $0) } ?? "n/a"
            print(String(format: "    %@ score %.1f  est %@",
                         pad(process.name, 34), energy?.score ?? 0, watts))
        }
        for process in ranked {
            check((process.energy.value?.score ?? 0) >= 0, "\(process.name) negative energy score")
        }
    }

    private static func reportBatteryAndAssertions(_ system: SystemSnapshot) {
        print("\nBattery health")
        switch system.batteryHealth {
        case .available(let health):
            print("  cycles: \(health.cycleCount)\(health.designCycleCount.map { " of \($0) rated" } ?? "")")
            if let percent = health.healthPercent.value {
                print(String(format: "  capacity health: %.1f%%", percent))
                check(percent > 0 && percent <= 100, "implausible battery health \(percent)")
                // The top-level MaxCapacity key reads a flat 100; a real worn battery must
                // not silently report perfect health.
                if let current = health.currentCapacityMAh, let design = health.designCapacityMAh {
                    print("  capacity: \(current) of \(design) mAh")
                    check(current <= design * 2, "capacity figures look wrong")
                }
            } else {
                print("  capacity health unavailable: \(health.healthPercent.reason?.displayText ?? "")")
            }
            print("  derived condition: \(health.derivedCondition)")
            check(health.cycleCount >= 0 && health.cycleCount < 20000,
                  "implausible cycle count \(health.cycleCount)")
        case .unavailable(let reason):
            print("  unavailable: \(reason.displayText)")
        }

        print("\nWake assertions")
        let assertions = system.wakeAssertions
        let blocking = assertions.filter(\.preventsSleep)
        print("  \(assertions.count) held, \(blocking.count) actually preventing sleep")
        for assertion in assertions.prefix(6) {
            let mark = assertion.preventsSleep ? "BLOCKS" : "      "
            print("    \(mark) \(pad(assertion.processName, 26)) [\(assertion.type)]")
        }
        for assertion in assertions {
            check(assertion.pid > 0, "assertion with invalid pid")
            check(!assertion.type.isEmpty, "assertion with no type")
        }
    }

    private static func reportSafety(_ set: ProcessSnapshotSet) {
        print("\nSafety classification")
        let classifier = SafetyClassifier()
        let database = ExplanationDatabase()
        var counts: [SafetyLevel: Int] = [:]
        for process in set.processes {
            counts[classifier.assess(process).level, default: 0] += 1
        }
        for level in SafetyLevel.allCases {
            print("  \(pad(level.displayName, 32)) \(counts[level] ?? 0)")
        }

        if let launchd = set.processes.first(where: { $0.pid == 1 }) {
            let assessment = classifier.assess(launchd)
            print("  launchd -> \(assessment.level.displayName) (\(assessment.confidence.displayName))")
            check(assessment.level == .criticalSystemProcess, "launchd not classified as critical")
            print("  launchd explanation: \(database.explanation(for: launchd).plainWhatItDoes)")
        }

        // Self-protection (section 69).
        if let selfProcess = set.processes.first(where: { $0.pid == getpid() }) {
            let assessment = classifier.assess(selfProcess, isSelf: true)
            check(assessment.reasons.contains { $0.contains("Spectra") },
                  "Spectra did not recognise itself")
            print("  self -> \(assessment.level.displayName): \(assessment.reasons.first ?? "")")
        }

        let control = ProcessControl()
        if let launchd = set.processes.first(where: { $0.pid == 1 }) {
            check(control.revalidate(launchd.identity) == .unchanged,
                  "revalidation of a live process failed")
        }
        // A pid that cannot exist must revalidate as gone, never as unchanged.
        let bogus = ProcessIdentity(pid: 999_999, startTimeMicroseconds: 1)
        check(control.revalidate(bogus) == .gone, "revalidation of a dead pid did not report gone")
        // Same pid, wrong start time is exactly the PID-reuse case.
        if let launchd = set.processes.first(where: { $0.pid == 1 }) {
            let impostor = ProcessIdentity(pid: 1, startTimeMicroseconds: launchd.identity.startTimeMicroseconds + 1)
            if case .identityChanged = control.revalidate(impostor) {
                print("  PID-reuse detection: correctly refused a mismatched start time")
            } else {
                check(false, "PID reuse was not detected for a mismatched start time")
            }
        }
    }

    private static func reportHistory() {
        print("\nHistory buffers")
        let history = MetricHistory(id: "test", fineCapacity: 10, coarseCapacity: 4, coarseBucketDuration: 1)
        let start = Date()
        for i in 0..<50 {
            history.record(Double(i), at: start.addingTimeInterval(Double(i) * 0.2))
        }
        let recent = history.points(over: 100, now: start.addingTimeInterval(10))
        print("  recorded 50 points into a 10-point fine buffer -> \(recent.count) returned")
        check(recent.count <= 20, "ring buffer exceeded its capacity: \(recent.count)")
        check(history.latest?.value == 49, "ring buffer lost the newest sample")

        var ring = RingBuffer<Int>(capacity: 3)
        for i in 1...5 { ring.append(i) }
        check(ring.elements == [3, 4, 5], "ring buffer order wrong: \(ring.elements)")
        print("  ring buffer wrap order: \(ring.elements)")
    }

    private static func pad(_ text: String, _ width: Int) -> String {
        text.count >= width
            ? String(text.prefix(width))
            : text + String(repeating: " ", count: width - text.count)
    }
}
