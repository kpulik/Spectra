import Foundation

/// Snapshot and process-table export (AGENTS.md section 53).
///
/// Exports are always explicit user actions and are written only where the user chooses;
/// nothing leaves the machine on its own (section 57).
public enum Exporter {

    public enum Format: String, Sendable, CaseIterable, Identifiable {
        case csv, json, jsonLines, text
        public var id: String { rawValue }

        public var displayName: String {
            switch self {
            case .csv: "CSV"
            case .json: "JSON"
            case .jsonLines: "JSON Lines"
            case .text: "Plain text"
            }
        }

        public var fileExtension: String {
            switch self {
            case .csv: "csv"
            case .json: "json"
            case .jsonLines: "jsonl"
            case .text: "txt"
            }
        }
    }

    public enum ProcessPrivacy: String, CaseIterable, Identifiable {
        case redacted, full
        public var id: String { rawValue }
        public var displayName: String { self == .redacted ? "Remove identifying details" : "Include identifying details" }
    }

    private static let columns = [
        "pid", "name", "user", "state", "cpu_percent", "cpu_time_seconds",
        "memory_footprint_bytes", "resident_bytes", "threads", "idle_wakeups_per_second",
        "disk_read_bytes", "disk_write_bytes", "parent_pid", "bundle_identifier",
        "executable_path", "start_time",
    ]

    public static func processes(_ set: ProcessSnapshotSet, format: Format, privacy: ProcessPrivacy = .full) -> String {
        switch format {
        case .csv: csv(set, privacy: privacy)
        case .json: json(set, privacy: privacy)
        case .jsonLines: jsonLines(set, privacy: privacy)
        case .text: text(set, privacy: privacy)
        }
    }

    // MARK: - Encoders

    /// Unavailable metrics are written as empty fields, never as 0, so an export cannot
    /// imply a measurement that was never taken.
    private static func fields(_ process: ProcessSnapshot, privacy: ProcessPrivacy) -> [String] {
        [
            String(process.pid),
            privacy == .redacted ? "Process \(process.pid)" : process.name,
            privacy == .redacted ? "" : (process.userName ?? ""),
            process.state.rawValue,
            process.cpuPercent.value.map { String(format: "%.2f", $0) } ?? "",
            process.cpuTimeSeconds.value.map { String(format: "%.3f", $0) } ?? "",
            process.memoryFootprint.value.map(String.init) ?? "",
            process.residentSize.value.map(String.init) ?? "",
            process.threadCount.value.map(String.init) ?? "",
            process.idleWakeupsPerSecond.value.map { String(format: "%.2f", $0) } ?? "",
            process.diskBytesRead.value.map(String.init) ?? "",
            process.diskBytesWritten.value.map(String.init) ?? "",
            String(process.parentPID),
            privacy == .redacted ? "" : (process.bundleIdentifier ?? ""),
            privacy == .redacted ? "" : (process.executablePath ?? ""),
            ISO8601DateFormatter().string(from: process.identity.startDate),
        ]
    }

    private static func csv(_ set: ProcessSnapshotSet, privacy: ProcessPrivacy) -> String {
        var lines = [columns.joined(separator: ",")]
        for process in set.processes {
            lines.append(fields(process, privacy: privacy).map(escapeCSV).joined(separator: ","))
        }
        return lines.joined(separator: "\n")
    }

    private static func escapeCSV(_ value: String) -> String {
        // Process metadata is untrusted. Quoting alone does not prevent spreadsheets
        // from evaluating =, +, -, or @ cells as formulas.
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let formula = trimmed.first.map { "=+-@".contains($0) } ?? false
        let safe = formula || value.first == "\t" || value.first == "\r"
            ? "'" + value : value
        guard safe.contains(",") || safe.contains("\"") || safe.contains("\n") || safe.contains("\r") else {
            return safe
        }
        return "\"" + safe.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    private static func dictionary(_ process: ProcessSnapshot, privacy: ProcessPrivacy) -> [String: Any] {
        var result: [String: Any] = [:]
        for (key, value) in zip(columns, fields(process, privacy: privacy)) where !value.isEmpty {
            result[key] = value
        }
        return result
    }

    private static func json(_ set: ProcessSnapshotSet, privacy: ProcessPrivacy) -> String {
        let payload: [String: Any] = [
            "timestamp": ISO8601DateFormatter().string(from: set.timestamp),
            "process_count": set.processes.count,
            "restricted_count": set.restrictedCount,
            "privacy": privacy.rawValue,
            "processes": set.processes.map { dictionary($0, privacy: privacy) },
        ]
        guard let data = try? JSONSerialization.data(
            withJSONObject: payload, options: [.prettyPrinted, .sortedKeys]
        ) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }

    private static func jsonLines(_ set: ProcessSnapshotSet, privacy: ProcessPrivacy) -> String {
        set.processes.compactMap { process in
            guard let data = try? JSONSerialization.data(
                withJSONObject: dictionary(process, privacy: privacy), options: [.sortedKeys]
            ) else { return nil }
            return String(decoding: data, as: UTF8.self)
        }.joined(separator: "\n")
    }

    private static func text(_ set: ProcessSnapshotSet, privacy: ProcessPrivacy) -> String {
        var lines = [
            "Spectra process snapshot",
            "Taken: \(set.timestamp.formatted())",
            "Processes: \(set.processes.count) (\(set.restrictedCount) restricted by permissions)",
            "",
        ]
        for process in set.processes.sorted(by: { ($0.cpuPercent.value ?? -1) > ($1.cpuPercent.value ?? -1) }) {
            let cpu = process.cpuPercent.value.map { Spectra.Format.percent($0) } ?? "restricted"
            let memory = process.memoryFootprint.value.map { Spectra.Format.bytes($0) } ?? "restricted"
            let name = privacy == .redacted ? "Process \(process.pid)" : process.name
            lines.append("\(process.pid)\t\(cpu)\t\(memory)\t\(name)")
        }
        return lines.joined(separator: "\n")
    }

    /// System snapshot summary, for attaching to a bug report. Redaction excludes the
    /// machine model and CPU branding, which can narrow down the owner's hardware.
    public static func system(_ snapshot: SystemSnapshot, privacy: ProcessPrivacy = .full) -> String {
        var lines = ["Spectra system snapshot", "Taken: \(snapshot.timestamp.formatted())", ""]
        if privacy == .full {
            lines.append("Machine: \(Sys.machineModel ?? "unknown") (\(Sys.cpuBrand ?? "unknown"))")
        } else {
            lines.append("Machine: redacted")
        }
        lines.append("Cores: \(Sys.processorCount)")
        if let cpu = snapshot.cpu.value {
            lines.append("CPU busy: \(Spectra.Format.percentFraction(cpu.total.busy))")
            lines.append("CPU user: \(Spectra.Format.percentFraction(cpu.total.user))")
            lines.append("CPU system: \(Spectra.Format.percentFraction(cpu.total.system))")
        }
        let memory = snapshot.memory
        lines.append("Memory used: \(Spectra.Format.bytes(memory.used)) of \(Spectra.Format.bytes(memory.total))")
        lines.append("Memory pressure: \(memory.pressureLevel.value?.displayName ?? "unavailable")")
        if let swap = snapshot.swap.value {
            lines.append("Swap used: \(Spectra.Format.bytes(swap.used)) of \(Spectra.Format.bytes(swap.total))")
        }
        if let disk = snapshot.disk.value {
            lines.append("Disk: \(Spectra.Format.byteRate(disk.readRate)) read, \(Spectra.Format.byteRate(disk.writeRate)) written")
        }
        if let network = snapshot.network.value {
            lines.append("Network: \(Spectra.Format.byteRate(network.bytesInRate)) in, \(Spectra.Format.byteRate(network.bytesOutRate)) out")
        }
        if let gpu = snapshot.gpu.value {
            let utilisation = gpu.deviceUtilization.value.map { Spectra.Format.percent($0) } ?? "unavailable"
            lines.append("GPU (\(gpu.name)): \(utilisation)")
        }
        lines.append("Thermal state: \(snapshot.thermal.state.displayName)")
        return lines.joined(separator: "\n")
    }
}

/// Disambiguates `Format` (the formatter) from `Exporter.Format` (the file type) inside
/// this file, where both names are in scope.
private enum Spectra {
    typealias Format = SpectraCore.Format
}
