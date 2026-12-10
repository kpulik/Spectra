import AppKit
import Foundation
import Observation
import SpectraCore

/// Central observable state. Owns the sampling loops and publishes immutable snapshots to
/// every surface (window, menu bar, overlay).
///
/// The collectors themselves live inside `MetricsSampler`, an actor, so enumeration never
/// runs on the main thread (AGENTS.md section 4). This type only receives finished
/// `Sendable` snapshots and stores them for SwiftUI to read.
@MainActor
@Observable
final class AppModel {
    private(set) var system: SystemSnapshot?
    private(set) var processes: ProcessSnapshotSet = .empty
    let history = TimeSeriesStore()
    private(set) var selfUsage: SelfUsage?

    /// Timestamp of the last live sample, kept separate from `system` so a paused UI can
    /// still say exactly how stale it is (section 79).
    private(set) var lastSampleTime: Date?

    /// Per-process history is kept for the inspected process only. Retaining series for
    /// all ~600 processes would cost far more memory than the whole rest of the app, and
    /// only one process is ever on screen in the detail panel (section 52).
    var trackedIdentity: ProcessIdentity? {
        didSet {
            guard trackedIdentity != oldValue else { return }
            trackedCPU.removeAll()
            trackedMemory.removeAll()
            trackedDisk.removeAll()
            trackedNetwork.removeAll()
            trackedEnergy.removeAll()
        }
    }
    let trackedCPU = MetricHistory(id: "process.cpu", fineCapacity: 360)
    let trackedMemory = MetricHistory(id: "process.memory", fineCapacity: 360)
    let trackedDisk = MetricHistory(id: "process.disk", fineCapacity: 360)
    let trackedNetwork = MetricHistory(id: "process.network", fineCapacity: 360)
    let trackedEnergy = MetricHistory(id: "process.energy", fineCapacity: 360)
    var isPaused = false {
        didSet {
            guard isPaused != oldValue else { return }
            restartSampling()
        }
    }
    /// Editing is a temporary interaction mode, not a persisted preference. Reopening
    /// Spectra never leaves an always-on-top panel covered in edit controls.
    var isOverlayEditing = false
    /// Centralized so any read-only entry point can reveal the same assistant inspector.
    var isAssistantPresented = false
    var globalShortcutStatus: GlobalShortcutRegistrationStatus = .disabled

    let preferences: PreferencesStore
    let assistantSettings = AssistantSettingsStore()
    let navigation = NavigationCoordinator()
    let chatGPTSubscription: ChatGPTSubscription
    let assistant: SpectraAssistant
    let classifier = SafetyClassifier()
    let explanations = ExplanationDatabase()
    let control = ProcessControl()
    // Cache fills are implementation details, not UI state. Observing the mutating
    // lookup would invalidate the table while it is rendering and cause a layout loop.
    @ObservationIgnored private var safetyAssessmentCache = SafetyAssessmentCache()

    private let sampler = MetricsSampler()
    private let selfCollector = SelfUsageCollector()
    private var systemTask: Task<Void, Never>?
    private var processTask: Task<Void, Never>?
    private var wakeObserver: NSObjectProtocol?
    private var mainWindowVisible = true
    private var needsLiveProcessMetrics = true
    private(set) var effectiveProcessSamplingInterval: TimeInterval = SamplingRates.default.processes

    var isUsingBackgroundProcessSampling: Bool {
        effectiveProcessSamplingInterval > preferences.values.rates.processes
    }

    init(preferences: PreferencesStore, chatGPTSubscription: ChatGPTSubscription? = nil) {
        self.preferences = preferences
        let subscription = chatGPTSubscription ?? ChatGPTSubscription()
        self.chatGPTSubscription = subscription
        assistant = SpectraAssistant(subscription: subscription)
        observeSleepWake()
        refreshAssistant()
    }

    // No deinit: the sampling loops hold `self` weakly and return once it is gone, and
    // AppModel lives for the whole app session. A deinit is nonisolated and could not
    // touch the main-actor task handles anyway.

    // MARK: - Sampling

    func start() {
        restartSampling()
        if preferences.values.perProcessNetworkEnabled {
            setNetworkMonitoring(true)
        }
    }

    func stop() {
        systemTask?.cancel()
        processTask?.cancel()
        systemTask = nil
        processTask = nil
    }

    /// Opens the read-only assistant with a fixed PID question. The assistant still has no
    /// process-control, settings, shell, network, or file tools.
    func askSpectraAbout(_ process: ProcessSnapshot) {
        isAssistantPresented = true
        let question = AssistantPrompt.about(process)
        Task { await assistant.send(question, model: self) }
    }

    func refreshAssistant() {
        assistant.refreshAvailability(settings: assistantSettings.values)
    }

    /// Rebuilt whenever the cadence changes, so a new polling rate takes effect at once
    /// rather than after the old sleep expires.
    func restartSampling() {
        stop()
        guard !isPaused else { return }
        let rates = preferences.values.rates
        let processInterval = ProcessSamplingPolicy.interval(
            configured: rates.processes,
            mainWindowVisible: mainWindowVisible,
            needsLiveProcessMetrics: needsLiveProcessMetrics
        )
        effectiveProcessSamplingInterval = processInterval

        systemTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let snapshot = await self.sampler.sampleSystem()
                if Task.isCancelled { return }
                self.apply(system: snapshot)
                try? await Task.sleep(nanoseconds: UInt64(rates.system * 1_000_000_000))
            }
        }

        processTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let snapshot = await self.sampler.sampleProcesses()
                if Task.isCancelled { return }
                self.processes = snapshot
                self.safetyAssessmentCache.retainOnly(Set(snapshot.processes.map(\.identity)))
                self.recomputeTops(from: snapshot)
                self.recordTrackedProcess(from: snapshot)
                self.updateBaselines(with: snapshot)
                self.energyIdleFloorWatts = await self.sampler.energyIdleFloorWatts
                try? await Task.sleep(nanoseconds: UInt64(processInterval * 1_000_000_000))
            }
        }
    }

    /// Reconfigures only when a surface transition actually changes the process-sampling
    /// policy. The menu bar and overlay remain live through the cheaper system sampler.
    func updateMonitoringSurface(
        mainWindowVisible: Bool,
        needsLiveProcessMetrics: Bool
    ) {
        guard self.mainWindowVisible != mainWindowVisible
                || self.needsLiveProcessMetrics != needsLiveProcessMetrics else { return }
        self.mainWindowVisible = mainWindowVisible
        self.needsLiveProcessMetrics = needsLiveProcessMetrics
        restartSampling()
    }

    // MARK: - Snapshots (sections 80, 81)

    /// Captures the current system and process state for later comparison.
    @discardableResult
    func captureSnapshot(named name: String? = nil) -> SystemSnapshotRecord? {
        guard let system else { return nil }
        let record = SystemSnapshotRecord(
            name: name ?? "Snapshot \(snapshots.count + 1)",
            capturedAt: system.timestamp,
            system: system,
            processes: processes
        )
        snapshots.append(record)
        // Each snapshot pins a full process table in memory, so keep only a few.
        if snapshots.count > 10 { snapshots.removeFirst(snapshots.count - 10) }
        timelineRecorder.record(
            TimelineEvent(date: record.capturedAt, kind: .alert, title: "Snapshot captured: \(record.name)")
        )
        timeline = timelineRecorder.recorded
        return record
    }

    func deleteSnapshot(_ id: UUID) {
        snapshots.removeAll { $0.id == id }
    }

    // MARK: - Favourites and ignore rules (section 50)

    func toggleFavourite(_ process: ProcessSnapshot) {
        preferences.values.processRules.toggleFavourite(process)
    }

    func toggleIgnored(_ process: ProcessSnapshot) {
        preferences.values.processRules.toggleIgnored(process)
    }

    /// Alerts raised this session, newest first.
    private(set) var alertHistory: [AlertEvent] = []
    /// Rules currently in the firing state, for the banner on Overview.
    private(set) var activeAlerts: [AlertEvent] = []
    private let alertEngine = AlertEngine()
    private let notifier = AlertNotifier()

    /// Captured snapshots for comparison (AGENTS.md sections 80 and 81).
    private(set) var snapshots: [SystemSnapshotRecord] = []
    /// Annotated history of what changed (section 82).
    private let timelineRecorder = TimelineRecorder()
    private(set) var timeline: [TimelineEvent] = []

    /// Learned per-process norms, persisted between sessions.
    let baselines = BaselineStore()
    /// Processes currently behaving unlike themselves.
    private(set) var anomalies: [BaselineAnomaly] = []
    private var lastBaselineSave = Date()

    private func evaluateAlerts(_ snapshot: SystemSnapshot) {
        let rules = preferences.values.alertRules
        guard !rules.isEmpty else {
            if !activeAlerts.isEmpty { activeAlerts = [] }
            return
        }
        let events = alertEngine.evaluate(
            rules: rules,
            values: AlertEngine.values(from: snapshot),
            now: snapshot.timestamp
        )
        guard !events.isEmpty else { return }

        for event in events {
            switch event.kind {
            case .triggered:
                activeAlerts.removeAll { $0.ruleID == event.ruleID }
                activeAlerts.append(event)
                if preferences.values.alertNotificationsEnabled {
                    notifier.post(event)
                }
                timelineRecorder.record(
                    TimelineEvent(
                        date: event.date, kind: .alert, title: event.message,
                        severity: .notable
                    )
                )
            case .resolved:
                activeAlerts.removeAll { $0.ruleID == event.ruleID }
            }
        }
        // Bounded so a long session cannot grow this without limit.
        alertHistory = Array((events.reversed() + alertHistory).prefix(200))
    }

    private func apply(system snapshot: SystemSnapshot) {
        system = snapshot
        lastSampleTime = snapshot.timestamp
        selfUsage = selfCollector.sample(at: snapshot.timestamp)
        evaluateAlerts(snapshot)
        timelineRecorder.observe(system: snapshot, processes: processes.processes.isEmpty ? nil : processes)
        timeline = timelineRecorder.recorded
        guard preferences.values.historyRetentionEnabled else { return }

        let time = snapshot.timestamp
        history.record(.cpuTotal, snapshot.cpu.value.map { $0.total.busy * 100 }, at: time)
        history.record(.cpuUser, snapshot.cpu.value.map { $0.total.user * 100 }, at: time)
        history.record(.cpuSystem, snapshot.cpu.value.map { $0.total.system * 100 }, at: time)
        history.record(.memoryUsed, snapshot.memory.usedFraction * 100, at: time)
        history.record(
            .memoryPressure,
            snapshot.memory.pressureLevel.value.map { Double($0.severity) },
            at: time
        )
        history.record(.swapUsed, snapshot.swap.value.map { Double($0.used) }, at: time)
        history.record(.gpuUtilisation, snapshot.gpu.value?.deviceUtilization.value, at: time)
        history.record(.diskRead, snapshot.disk.value.map(\.readRate), at: time)
        history.record(.diskWrite, snapshot.disk.value.map(\.writeRate), at: time)
        history.record(.diskTotal, snapshot.disk.value.map { $0.readRate + $0.writeRate }, at: time)
        history.record(.diskReadOperations, snapshot.disk.value.map(\.readOpsRate), at: time)
        history.record(.diskWriteOperations, snapshot.disk.value.map(\.writeOpsRate), at: time)
        history.record(.networkIn, snapshot.network.value.map(\.bytesInRate), at: time)
        history.record(.networkOut, snapshot.network.value.map(\.bytesOutRate), at: time)
        history.record(.networkTotal, snapshot.network.value.map { $0.bytesInRate + $0.bytesOutRate }, at: time)
        history.record(.networkPacketsIn, snapshot.network.value.map(\.packetsInRate), at: time)
        history.record(.networkPacketsOut, snapshot.network.value.map(\.packetsOutRate), at: time)
        let sensors = snapshot.sensors.value
        history.record(.systemPower, sensors?.systemPower.value, at: time)
        history.record(.cpuTemperature, sensors?.cpuTemperature.value, at: time)
        history.record(.gpuTemperature, sensors?.gpuTemperature.value, at: time)
        history.record(.fanSpeed, sensors?.fans.map(\.actual).max(), at: time)
        history.record(.selfCPU, selfUsage.map(\.cpuPercent), at: time)
        history.record(.selfMemory, selfUsage.map { Double($0.memoryFootprint) }, at: time)
    }

    private func recordTrackedProcess(from snapshot: ProcessSnapshotSet) {
        guard let identity = trackedIdentity,
              let process = snapshot.processes.first(where: { $0.identity == identity })
        else { return }
        // Restricted processes contribute no point at all, rather than a zero that would
        // draw a flat line implying it was measured.
        if let cpu = process.cpuPercent.value {
            trackedCPU.record(cpu, at: snapshot.timestamp)
        }
        if let memory = process.memoryFootprint.value {
            trackedMemory.record(Double(memory), at: snapshot.timestamp)
        }
        // A combined rate only exists when both directions were measured. Filling a
        // missing direction with zero would turn an unavailable metric into a false value.
        if let read = process.diskReadRate.value, let write = process.diskWriteRate.value {
            trackedDisk.record(read + write, at: snapshot.timestamp)
        }
        if let received = process.networkInRate.value, let sent = process.networkOutRate.value {
            trackedNetwork.record(received + sent, at: snapshot.timestamp)
        }
        if let energy = process.energy.value {
            trackedEnergy.record(energy.score, at: snapshot.timestamp)
        }
    }

    private func updateBaselines(with snapshot: ProcessSnapshotSet) {
        baselines.observe(snapshot.processes, now: snapshot.timestamp)
        anomalies = baselines.anomalies(in: snapshot.processes)
        // Persisting on every sample would write constantly; once a minute is plenty for
        // statistics that move this slowly.
        if snapshot.timestamp.timeIntervalSince(lastBaselineSave) > 60 {
            lastBaselineSave = snapshot.timestamp
            baselines.prune()
            baselines.save()
        }
    }

    /// Sleep/wake (section 86): drop every interval baseline so the first post-wake sample
    /// cannot render hours of counter movement as an instantaneous spike.
    private func observeSleepWake() {
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                await self.sampler.reset()
                self.history.removeAll()
                self.timelineRecorder.recordWake()
                self.timeline = self.timelineRecorder.recorded
                self.restartSampling()
            }
        }
    }

    // MARK: - Derived views of the process table

    /// Top-N lists, computed once per process sample.
    ///
    /// These were previously derived inside view bodies, which meant sorting the whole
    /// process table several times a second for lists that only change when a new sample
    /// arrives. Computing them at the source is the difference between doing this work
    /// once every couple of seconds and doing it on every SwiftUI invalidation.
    private(set) var tops: [TopMetric: [ProcessSnapshot]] = [:]

    private static let topLimit = 8

    func topProcesses(by metric: TopMetric, limit: Int = 5) -> [ProcessSnapshot] {
        Array((tops[metric] ?? []).prefix(limit))
    }

    private func recomputeTops(from snapshot: ProcessSnapshotSet) {
        var result: [TopMetric: [ProcessSnapshot]] = [:]
        for metric in TopMetric.allCases {
            result[metric] = TopRanker.highest(
                in: snapshot.processes,
                limit: Self.topLimit,
                score: metric.value(for:)
            )
        }
        tops = result
    }

    enum TopMetric: CaseIterable, Hashable {
        case cpu, memory, diskWrite, wakeups, gpu, energy, network

        func value(for process: ProcessSnapshot) -> Double? {
            switch self {
            case .cpu: return process.cpuPercent.value
            case .memory: return process.memoryFootprint.value.map { Double($0) }
            case .diskWrite: return process.diskWriteRate.value
            case .wakeups: return process.idleWakeupsPerSecond.value
            case .gpu: return process.gpuPercent.value
            case .energy: return process.energy.value?.score
            case .network:
                guard let inRate = process.networkInRate.value,
                      let outRate = process.networkOutRate.value else { return nil }
                return inRate + outRate
            }
        }
    }

    /// The unattributable baseline the energy model subtracts before apportioning watts.
    private(set) var energyIdleFloorWatts: Double?
    /// Whether the nettop child is running.
    private(set) var networkMonitoringActive = false

    /// Per-process network needs a helper subprocess, so the user opts in.
    func setNetworkMonitoring(_ enabled: Bool) {
        Task { [weak self] in
            guard let self else { return }
            await self.sampler.setNetworkMonitoring(
                enabled: enabled, interval: max(1, self.preferences.values.rates.processes)
            )
            let active = await self.sampler.networkMonitoringActive
            self.networkMonitoringActive = active
        }
    }

    var topProcessSummary: String? {
        guard let top = topProcesses(by: .cpu, limit: 1).first,
              let cpu = top.cpuPercent.value else { return nil }
        return "\(top.name) \(Format.percent(cpu))"
    }

    // MARK: - Process actions

    /// Re-reads the process immediately before acting, so a confirmation the user spent
    /// several seconds reading cannot be applied to a recycled pid (section 68).
    func send(_ signal: ProcessSignal, to process: ProcessSnapshot) -> TerminationOutcome {
        control.send(signal, to: process.identity)
    }

    func revalidate(_ process: ProcessSnapshot) -> ProcessRevalidation {
        control.revalidate(process.identity)
    }

    func assessment(for process: ProcessSnapshot) -> SafetyAssessment {
        safetyAssessmentCache.assessment(
            for: process,
            classifier: classifier,
            isSelf: control.isSelf(process.identity)
        )
    }

    func explanation(for process: ProcessSnapshot) -> ProcessExplanation {
        explanations.explanation(for: process)
    }
}
