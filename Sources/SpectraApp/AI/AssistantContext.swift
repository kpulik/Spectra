import Foundation
import SpectraCore

struct AssistantProcessReference: Identifiable, Equatable, Sendable {
    let identity: ProcessIdentity
    let name: String
    let pid: pid_t

    var id: ProcessIdentity { identity }
}

struct AssistantContextSnapshot: Equatable, Sendable {
    let text: String
    let relatedProcesses: [AssistantProcessReference]
}

/// Converts Spectra's live model into a bounded, read-only prompt context.
///
/// Spectra may observe hundreds of processes. Sending every field for every process would
/// crowd the device model's context window and make the answer worse, not more informed.
/// The builder therefore includes every system category, current alerts and anomalies,
/// top consumers across each resource, and exact process matches from the user's question.
/// Selection is deterministic and happens in app code. The model cannot query more data or
/// execute anything.
enum AssistantContextBuilder {
    static let maximumCharacters = 14_000

    static func build(
        question: String,
        system: SystemSnapshot?,
        processSet: ProcessSnapshotSet,
        alerts: [AlertEvent],
        anomalies: [BaselineAnomaly],
        timeline: [TimelineEvent],
        paused: Bool,
        lastSampleTime: Date?
    ) -> AssistantContextSnapshot {
        var sections: [String] = []
        sections.append(header(paused: paused, lastSampleTime: lastSampleTime))
        sections.append(systemSection(system))

        if let system {
            sections.append(wakeSection(system.wakeAssertions))
        }
        sections.append(alertSection(alerts, anomalies: anomalies))
        sections.append(timelineSection(timeline))

        let selected = selectedProcesses(question: question, processes: processSet.processes)
        sections.append(processSection(processSet, selected: selected))

        var text = sections.filter { !$0.isEmpty }.joined(separator: "\n\n")
        if text.count > maximumCharacters {
            let index = text.index(text.startIndex, offsetBy: maximumCharacters)
            text = String(text[..<index]) + "\n[Context truncated by Spectra]"
        }
        return AssistantContextSnapshot(
            text: text,
            relatedProcesses: relatedProcesses(question: question, processes: processSet.processes)
                .prefix(5)
                .map { AssistantProcessReference(identity: $0.identity, name: $0.name, pid: $0.pid) }
        )
    }

    private static func header(paused: Bool, lastSampleTime: Date?) -> String {
        let freshness = lastSampleTime?.formatted(date: .omitted, time: .standard) ?? "no sample yet"
        return """
            SPECTRA TELEMETRY
            state=\(paused ? "PAUSED" : "LIVE") last_sample=\(freshness)
            Missing values are written as unavailable. They are never zero unless measured as zero.
            """
    }

    private static func systemSection(_ system: SystemSnapshot?) -> String {
        guard let system else { return "SYSTEM\nunavailable: collecting first sample" }
        let cpu = system.cpu.value
        let gpu = system.gpu.value
        let disk = system.disk.value
        let network = system.network.value
        let power = system.power.value
        let sensors = system.sensors.value
        let batteryHealth = system.batteryHealth.value

        return """
            SYSTEM
            cpu_total=\(cpu.map { Format.percentFraction($0.total.busy) } ?? "unavailable") cpu_user=\(cpu.map { Format.percentFraction($0.total.user) } ?? "unavailable") cpu_system=\(cpu.map { Format.percentFraction($0.total.system) } ?? "unavailable") load_average=\(cpu?.loadAverage?.map { String(format: "%.2f", $0) }.joined(separator: ",") ?? "unavailable")
            memory_used=\(Format.bytes(system.memory.used))/\(Format.bytes(system.memory.total)) memory_pressure=\(system.memory.pressureLevel.value?.displayName ?? "unavailable") compressed=\(Format.bytes(system.memory.compressed)) wired=\(Format.bytes(system.memory.wired))
            swap_used=\(system.swap.value.map { Format.bytes($0.used) } ?? "unavailable") swap_in=\(system.memory.swapInRate.value.map(Format.byteRate) ?? "unavailable") swap_out=\(system.memory.swapOutRate.value.map(Format.byteRate) ?? "unavailable")
            gpu=\(gpu?.deviceUtilization.value.map { Format.percent($0) } ?? "unavailable") gpu_memory=\(gpu?.inUseMemory.value.map(Format.bytes) ?? "unavailable")
            disk_read=\(disk.map { Format.byteRate($0.readRate) } ?? "unavailable") disk_write=\(disk.map { Format.byteRate($0.writeRate) } ?? "unavailable")
            network_in=\(network.map { Format.byteRate($0.bytesInRate) } ?? "unavailable") network_out=\(network.map { Format.byteRate($0.bytesOutRate) } ?? "unavailable")
            thermal=\(system.thermal.state.displayName) low_power_mode=\(system.thermal.lowPowerMode)
            power_source=\(power?.source.rawValue ?? "unavailable") battery=\(power?.percentage.value.map { Format.percent($0) } ?? "unavailable") charging=\(power.map { String($0.isCharging) } ?? "unavailable")
            system_power=\(sensors?.systemPower.value.map { String(format: "%.1f W", $0) } ?? "unavailable") cpu_temp=\(sensors?.cpuTemperature.value.map { String(format: "%.1f C", $0) } ?? "unavailable") gpu_temp=\(sensors?.gpuTemperature.value.map { String(format: "%.1f C", $0) } ?? "unavailable") fans=\(sensors?.fans.map { String(format: "%.0f RPM", $0.actual) }.joined(separator: ",") ?? "unavailable")
            battery_health=\(batteryHealth?.healthPercent.value.map { Format.percent($0) } ?? "unavailable") battery_cycles=\(batteryHealth.map { String($0.cycleCount) } ?? "unavailable")
            """
    }

    private static func wakeSection(_ assertions: [WakeAssertion]) -> String {
        let blocking = assertions.filter(\.preventsSleep)
        guard !blocking.isEmpty else { return "WAKE ASSERTIONS\nnone blocking sleep" }
        let lines = blocking.prefix(10).map {
            "pid=\($0.pid) process=\(quoted($0.processName)) reason=\(quoted($0.explanation))"
        }
        return "WAKE ASSERTIONS\n" + lines.joined(separator: "\n")
    }

    private static func alertSection(
        _ alerts: [AlertEvent], anomalies: [BaselineAnomaly]
    ) -> String {
        var lines: [String] = []
        lines.append(contentsOf: alerts.prefix(8).map { "active_alert=\(quoted($0.message))" })
        lines.append(contentsOf: anomalies.prefix(8).map { "learned_anomaly=\(quoted($0.description))" })
        return lines.isEmpty ? "FINDINGS\nnone" : "FINDINGS\n" + lines.joined(separator: "\n")
    }

    private static func timelineSection(_ events: [TimelineEvent]) -> String {
        guard !events.isEmpty else { return "RECENT EVENTS\nnone" }
        return "RECENT EVENTS\n" + events.prefix(8).map {
            "\($0.date.formatted(date: .omitted, time: .standard)) \(quoted($0.title))"
        }.joined(separator: "\n")
    }

    private static func processSection(
        _ set: ProcessSnapshotSet, selected: [ProcessSnapshot]
    ) -> String {
        let measurable = set.processes.count - set.restrictedCount
        let header = "PROCESSES count=\(set.processes.count) measurable=\(measurable) restricted=\(set.restrictedCount)"
        guard !selected.isEmpty else { return header + "\nnone sampled yet" }
        return header + "\n" + selected.map(processLine).joined(separator: "\n")
    }

    private static func selectedProcesses(
        question: String, processes: [ProcessSnapshot]
    ) -> [ProcessSnapshot] {
        var selected: [ProcessIdentity: ProcessSnapshot] = [:]
        for process in exactMatches(question: question, processes: processes) {
            selected[process.identity] = process
        }

        func addTop(_ value: (ProcessSnapshot) -> Double?) {
            let ranked = processes.compactMap { process -> (ProcessSnapshot, Double)? in
                value(process).map { (process, $0) }
            }.sorted(by: { $0.1 > $1.1 }).prefix(5).map(\.0)
            for process in ranked {
                selected[process.identity] = process
            }
        }

        addTop { $0.cpuPercent.value }
        // Do not pass `Double.init` as a function reference for UInt64. Swift may resolve
        // that to `Double.init(bitPattern:)`, which silently reinterprets the bits.
        addTop { $0.memoryFootprint.value.map { Double($0) } }
        addTop { $0.gpuPercent.value }
        addTop { $0.energy.value?.score }
        addTop { process in
            guard let input = process.networkInRate.value,
                  let output = process.networkOutRate.value else { return nil }
            return input + output
        }
        addTop { process in
            guard let read = process.diskReadRate.value,
                  let write = process.diskWriteRate.value else { return nil }
            return read + write
        }
        return Array(selected.values).sorted {
            ($0.cpuPercent.value ?? 0) > ($1.cpuPercent.value ?? 0)
        }.prefix(40).map { $0 }
    }

    static func exactMatches(
        question: String, processes: [ProcessSnapshot]
    ) -> [ProcessSnapshot] {
        let lower = question.lowercased()
        let pidTokens = Set(
            lower.split(whereSeparator: { !$0.isNumber })
                .compactMap { pid_t(String($0)) }
        )
        let words = lower.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
            .filter { $0.count >= 3 && !stopWords.contains($0) }

        return processes.filter { process in
            if pidTokens.contains(process.pid) { return true }
            let haystack = [process.name, process.shortName, process.applicationName,
                            process.bundleIdentifier, process.executablePath]
                .compactMap { $0?.lowercased() }
                .joined(separator: " ")
            return words.contains { haystack.contains($0) }
        }.sorted { ($0.cpuPercent.value ?? 0) > ($1.cpuPercent.value ?? 0) }
    }

    private static func relatedProcesses(
        question: String, processes: [ProcessSnapshot]
    ) -> [ProcessSnapshot] {
        let exact = exactMatches(question: question, processes: processes)
        if !exact.isEmpty { return exact }

        let text = question.lowercased()
        let value: (ProcessSnapshot) -> Double?
        if text.contains("memory") || text.contains("ram") {
            value = { $0.memoryFootprint.value.map { Double($0) } }
        } else if text.contains("gpu") || text.contains("graphics") {
            value = { $0.gpuPercent.value }
        } else if text.contains("network") || text.contains("upload") || text.contains("download") {
            value = { process in
                guard let input = process.networkInRate.value,
                      let output = process.networkOutRate.value else { return nil }
                return input + output
            }
        } else if text.contains("disk") || text.contains("read") || text.contains("write") {
            value = { process in
                guard let read = process.diskReadRate.value,
                      let write = process.diskWriteRate.value else { return nil }
                return read + write
            }
        } else if text.contains("energy") || text.contains("power") || text.contains("battery") {
            value = { $0.energy.value?.score }
        } else if text.contains("wake") || text.contains("awake") {
            value = { $0.idleWakeupsPerSecond.value }
        } else if text.contains("cpu") || text.contains("slow") || text.contains("process") {
            value = { $0.cpuPercent.value }
        } else {
            return []
        }

        return processes.compactMap { process -> (ProcessSnapshot, Double)? in
            guard let measured = value(process), measured > 0 else { return nil }
            return (process, measured)
        }.sorted { $0.1 > $1.1 }.prefix(5).map(\.0)
    }

    private static let stopWords: Set<String> = [
        "and", "are", "can", "could", "does", "for", "from", "have", "help", "high",
        "how", "mac", "much", "should", "show", "spectra", "that", "the", "this",
        "using", "what", "when", "where", "which", "why", "with", "would", "your",
    ]

    private static func processLine(_ process: ProcessSnapshot) -> String {
        func value<T>(_ availability: Availability<T>, _ format: (T) -> String) -> String {
            availability.value.map(format) ?? "unavailable"
        }
        return """
            pid=\(process.pid) name=\(quoted(process.name)) state=\(process.state.rawValue) user=\(quoted(process.userName ?? "unknown")) cpu=\(value(process.cpuPercent) { Format.percent($0) }) memory=\(value(process.memoryFootprint, Format.bytes)) gpu=\(value(process.gpuPercent) { Format.percent($0) }) energy=\(value(process.energy) { String(format: "%.1f", $0.score) }) disk_read=\(value(process.diskReadRate, Format.byteRate)) disk_write=\(value(process.diskWriteRate, Format.byteRate)) network_in=\(value(process.networkInRate, Format.byteRate)) network_out=\(value(process.networkOutRate, Format.byteRate)) wakeups=\(value(process.idleWakeupsPerSecond) { String(format: "%.1f/s", $0) })
            """
    }

    /// Process names are untrusted telemetry. Quoting and escaping makes the boundary
    /// visible to the model instructions and prevents a newline in metadata from becoming
    /// a new pseudo-instruction.
    private static func quoted(_ value: String) -> String {
        let flattened = value.replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\"", with: "'")
        return "\"\(flattened.prefix(240))\""
    }
}
