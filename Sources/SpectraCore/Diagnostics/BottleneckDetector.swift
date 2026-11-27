import Foundation

/// One diagnostic conclusion, always carrying its evidence (AGENTS.md sections 41, 73).
public struct Finding: Sendable, Identifiable, Equatable {
    public enum Confidence: String, Sendable, Equatable {
        case likely = "Likely"
        case possible = "Possible"
        case noEvidence = "No evidence detected"
    }

    public let id: String
    public let title: String
    public let evidence: [String]
    public let confidence: Confidence
    public let recommendation: String?

    public init(
        id: String, title: String, evidence: [String], confidence: Confidence,
        recommendation: String? = nil
    ) {
        self.id = id
        self.title = title
        self.evidence = evidence
        self.confidence = confidence
        self.recommendation = recommendation
    }
}

/// Heuristic bottleneck detection.
///
/// Every finding must cite a measured value, and nothing claims certainty: the vocabulary
/// is Likely / Possible / No evidence detected (section 41). Recommendations only appear
/// when the evidence supports them, and never suggest killing system processes
/// (section 74).
public struct BottleneckDetector: Sendable {

    /// Sustained saturation threshold; a brief spike is not a bottleneck (section 51).
    public static let cpuSaturationFraction = 0.85
    public static let sustainedSampleFraction = 0.6

    public init() {}

    public func analyse(
        system: SystemSnapshot?,
        processes: ProcessSnapshotSet,
        cpuHistory: [TimeSeriesPoint]
    ) -> [Finding] {
        guard let system else {
            return [
                Finding(
                    id: "warmup", title: "Still collecting data",
                    evidence: ["Spectra has not yet taken enough samples."],
                    confidence: .noEvidence
                )
            ]
        }

        var findings: [Finding] = []
        findings.append(memoryFinding(system, processes))
        findings.append(cpuFinding(system, processes, cpuHistory))
        findings.append(thermalFinding(system))
        findings.append(diskFinding(system, processes))
        findings.append(swapFinding(system))

        // Most serious first, and never lead with a non-finding.
        return findings.sorted { rank($0.confidence) < rank($1.confidence) }
    }

    private func rank(_ confidence: Finding.Confidence) -> Int {
        switch confidence {
        case .likely: 0
        case .possible: 1
        case .noEvidence: 2
        }
    }

    private func memoryFinding(
        _ system: SystemSnapshot, _ processes: ProcessSnapshotSet
    ) -> Finding {
        let memory = system.memory
        guard let level = memory.pressureLevel.value else {
            return Finding(
                id: "memory", title: "Memory pressure",
                evidence: ["The kernel did not report a pressure level."],
                confidence: .noEvidence
            )
        }

        let topMemory = processes.processes
            .filter { $0.memoryFootprint.isAvailable }
            .sorted { ($0.memoryFootprint.value ?? 0) > ($1.memoryFootprint.value ?? 0) }
            .prefix(3)
        var evidence = [
            "Kernel memory pressure: \(level.displayName).",
            "Memory in use: \(Format.bytes(memory.used)) of \(Format.bytes(memory.total)).",
        ]
        for process in topMemory {
            evidence.append("\(process.name) is using \(Format.bytes(process.memoryFootprint.value ?? 0)).")
        }

        switch level {
        case .critical:
            return Finding(
                id: "memory", title: "Memory pressure is critical", evidence: evidence,
                confidence: .likely,
                recommendation: topMemory.first.map {
                    "Closing \($0.name), which is using \(Format.bytes($0.memoryFootprint.value ?? 0)), would free the most memory."
                } ?? "Close an application that is using a large amount of memory."
            )
        case .warning:
            return Finding(
                id: "memory", title: "Memory pressure is elevated", evidence: evidence,
                confidence: .possible,
                recommendation: "Closing a large application would give macOS more room, though it is currently coping."
            )
        case .normal:
            return Finding(
                id: "memory", title: "Memory pressure", evidence: evidence,
                confidence: .noEvidence
            )
        }
    }

    private func cpuFinding(
        _ system: SystemSnapshot, _ processes: ProcessSnapshotSet, _ history: [TimeSeriesPoint]
    ) -> Finding {
        guard let cpu = system.cpu.value else {
            return Finding(
                id: "cpu", title: "CPU load",
                evidence: ["No CPU sample available."], confidence: .noEvidence
            )
        }

        let saturatedSamples = history.filter { $0.value >= Self.cpuSaturationFraction * 100 }
        let sustained = !history.isEmpty
            && Double(saturatedSamples.count) / Double(history.count) >= Self.sustainedSampleFraction

        let topCPU = processes.processes
            .filter { $0.cpuPercent.isAvailable }
            .sorted { ($0.cpuPercent.value ?? 0) > ($1.cpuPercent.value ?? 0) }
            .prefix(3)
        var evidence = ["Total CPU in use: \(Format.percentFraction(cpu.total.busy))."]
        if let load = cpu.loadAverage?.first {
            evidence.append("Load average (1 min): \(String(format: "%.2f", load)) across \(Sys.processorCount) cores.")
        }
        for process in topCPU where (process.cpuPercent.value ?? 0) > 1 {
            evidence.append("\(process.name) is using \(Format.percent(process.cpuPercent.value ?? 0)) of one core.")
        }
        if processes.restrictedCount > 0 {
            evidence.append(
                "\(processes.restrictedCount) system processes did not report CPU usage, so some load may be unattributed."
            )
        }

        if sustained {
            return Finding(
                id: "cpu", title: "CPU has been saturated", evidence: evidence,
                confidence: .likely,
                recommendation: topCPU.first.map { "\($0.name) is the largest measurable contributor." }
            )
        }
        if cpu.total.busy >= Self.cpuSaturationFraction {
            return Finding(
                id: "cpu", title: "CPU is momentarily busy", evidence: evidence, confidence: .possible
            )
        }
        return Finding(id: "cpu", title: "CPU load", evidence: evidence, confidence: .noEvidence)
    }

    private func thermalFinding(_ system: SystemSnapshot) -> Finding {
        let state = system.thermal.state
        let evidence = ["macOS reports the thermal state as \(state.displayName)."]
        switch state {
        case .serious, .critical:
            return Finding(
                id: "thermal", title: "Your Mac is thermally constrained", evidence: evidence,
                confidence: .likely,
                recommendation: "macOS is reducing performance to manage heat. This resolves on its own as the machine cools."
            )
        case .fair:
            return Finding(
                id: "thermal", title: "Thermal state is slightly raised", evidence: evidence,
                confidence: .possible
            )
        case .nominal:
            return Finding(id: "thermal", title: "Thermal state", evidence: evidence, confidence: .noEvidence)
        }
    }

    private func diskFinding(
        _ system: SystemSnapshot, _ processes: ProcessSnapshotSet
    ) -> Finding {
        guard let disk = system.disk.value else {
            return Finding(
                id: "disk", title: "Disk activity",
                evidence: ["No disk statistics available."], confidence: .noEvidence
            )
        }
        let total = disk.readRate + disk.writeRate
        var evidence = [
            "Disk throughput: \(Format.byteRate(disk.readRate)) read, \(Format.byteRate(disk.writeRate)) written.",
            "IO operations: \(Format.countRate(disk.readOpsRate + disk.writeOpsRate)).",
        ]
        let topWriters = processes.processes
            .filter { ($0.diskWriteRate.value ?? 0) > 0 }
            .sorted { ($0.diskWriteRate.value ?? 0) > ($1.diskWriteRate.value ?? 0) }
            .prefix(2)
        for process in topWriters {
            evidence.append("\(process.name) is writing \(Format.byteRate(process.diskWriteRate.value ?? 0)).")
        }

        // 500 MB/s sustained is heavy for a consumer workload but trivial for an SSD
        // benchmark, so this is reported as "possible", never as a fault.
        if total > 500_000_000 {
            return Finding(
                id: "disk", title: "Disk activity is unusually high", evidence: evidence,
                confidence: .possible
            )
        }
        return Finding(id: "disk", title: "Disk activity", evidence: evidence, confidence: .noEvidence)
    }

    private func swapFinding(_ system: SystemSnapshot) -> Finding {
        guard let swap = system.swap.value, swap.total > 0 else {
            return Finding(
                id: "swap", title: "Swap activity",
                evidence: ["No swap file in use."], confidence: .noEvidence
            )
        }
        let inRate = system.memory.swapInRate.value ?? 0
        let outRate = system.memory.swapOutRate.value ?? 0
        let evidence = [
            "Swap in use: \(Format.bytes(swap.used)) of \(Format.bytes(swap.total)).",
            "Swap activity: \(Format.count(inRate)) pages/s in, \(Format.count(outRate)) pages/s out.",
        ]
        // Active paging, not merely a large swap file, is what correlates with slowness.
        if inRate + outRate > 100 {
            return Finding(
                id: "swap", title: "macOS is actively swapping to disk", evidence: evidence,
                confidence: .likely,
                recommendation: "Sustained swapping usually means the machine is short of memory. Closing a large application will reduce it."
            )
        }
        return Finding(id: "swap", title: "Swap activity", evidence: evidence, confidence: .noEvidence)
    }
}
