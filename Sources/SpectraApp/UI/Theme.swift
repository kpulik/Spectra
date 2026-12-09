import SwiftUI
import SpectraCore

/// Visual language (AGENTS.md sections 62 to 64).
///
/// The brief is an Apple-quality system utility, not a gaming RGB monitor, so this is
/// deliberately a small set of tokens over native macOS materials rather than a bespoke
/// palette. Colour is reserved for severity: if everything is coloured, nothing reads as
/// urgent, and the interface should stay calm even when the machine is not.
enum Theme {
    /// Numbers use monospaced digits everywhere. Proportional digits make live values
    /// jitter horizontally on every sample, which reads as instability.
    static func metricFont(size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight).monospacedDigit()
    }

    static let displayValue = metricFont(size: 28, weight: .medium)
    static let cardValue = metricFont(size: 20, weight: .medium)
    static let tableValue = metricFont(size: 11)
    static let label = Font.system(size: 11, weight: .medium)
    static let caption = Font.system(size: 10)

    /// Severity 0 stays neutral on purpose; only real trouble earns colour.
    static func severityColor(_ severity: Int) -> Color {
        switch severity {
        case ..<1: .primary
        case 1: .orange
        case 2: .red
        default: .red
        }
    }

    static func pressureColor(_ level: MemoryPressureLevel) -> Color {
        severityColor(level.severity)
    }

    static func thermalColor(_ state: ThermalSample.State) -> Color {
        switch state {
        case .nominal: .primary
        case .fair: .primary
        case .serious: .orange
        case .critical: .red
        }
    }

    /// Load colour for a 0...1 utilisation fraction. Stays neutral until genuinely high.
    static func loadColor(_ fraction: Double) -> Color {
        switch fraction {
        case ..<0.75: .primary
        case ..<0.90: .orange
        default: .red
        }
    }

    static func safetyColor(_ level: SafetyLevel) -> Color {
        switch level {
        case .safeToClose, .usuallySafe: .green
        case .useCaution: .orange
        case .systemProcess: .orange
        case .criticalSystemProcess: .red
        case .unknown: .secondary
        }
    }

    static let graphLine = Color.accentColor
    static let graphSecondary = Color.orange
    static let gridLine = Color.secondary.opacity(0.12)
}

/// Renders a metric or, when macOS did not supply one, says why.
///
/// This is the single enforcement point for AGENTS.md section 67: an unavailable metric
/// must never be drawn as `0`. Views take an `Availability` and this decides what appears.
struct AvailabilityText<Value: Sendable>: View {
    let value: Availability<Value>
    let format: (Value) -> String
    var font: Font = Theme.tableValue
    var compact = false

    var body: some View {
        switch value {
        case .available(let v):
            Text(format(v))
                .font(font)
        case .unavailable(let reason):
            Text(compact ? reason.shortText : reason.displayText)
                .font(font)
                .foregroundStyle(.tertiary)
                .help(reason.displayText)
        }
    }
}

/// An information affordance for a non-obvious metric (section 44).
struct InfoTip: View {
    let title: String
    let message: String

    @State private var isPresented = false

    var body: some View {
        Button {
            isPresented.toggle()
        } label: {
            Image(systemName: "info.circle")
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("About \(title)")
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.headline)
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(14)
            .frame(width: 300)
        }
    }
}

/// Explanatory text for the metrics a normal user would not otherwise be able to
/// interpret. Wording is deliberately non-alarmist (section 40).
enum MetricHelp {
    static let memoryPressure = """
        Shows how much difficulty macOS is having satisfying memory requests.

        Normal: no meaningful memory stress.
        Elevated: macOS is compressing memory or using swap more heavily.
        Critical: memory is genuinely scarce and performance is likely affected.

        This is more useful than looking only at how much RAM is in use. A Mac can run \
        with almost all of its memory allocated and still be perfectly healthy.
        """

    static let memoryUsed = """
        App Memory plus Wired plus Compressed memory.

        macOS deliberately uses memory it would otherwise leave idle, so a high figure is \
        not a problem on its own. Memory Pressure is the number worth watching.
        """

    static let wired = """
        Memory that cannot be swapped out to disk, mostly used by the kernel and drivers.
        """

    static let compressed = """
        Memory macOS has compressed in place to avoid writing it to disk. Compressing is \
        far faster than swapping, and some compressed memory is entirely normal.
        """

    static let swap = """
        Disk space macOS uses when it runs out of physical memory. Steady swap activity \
        alongside high memory pressure is a sign the machine is short on RAM.
        """

    static let cpuLoad = """
        The share of total CPU capacity in use across all cores, split into work done for \
        applications (User) and work done by the kernel on their behalf (System).
        """

    static let loadAverage = """
        The average number of processes waiting to run, over the last 1, 5 and 15 minutes.

        It is a queue length, not a percentage: on a machine with many cores, a load \
        average below the core count generally means nothing is waiting.
        """

    static let processCPU = """
        CPU time used since the previous sample, divided by the time that elapsed.

        This is a share of a single core, matching Activity Monitor: a process using four \
        cores fully shows as 400%.
        """

    static let energyImpact = """
        Spectra's own score, not Apple's Energy Impact. Apple computes that number with an \
        unpublished formula and exposes no API for it.

        The score combines measured CPU time, GPU time, idle wakeups and disk throughput. \
        Idle wakeups matter because each one stops the processor settling into a low-power \
        state.

        Treat it as a ranking, not a measurement: it answers "what is costing the most \
        energy right now", and the absolute number has no unit.

        Where the system management controller reports total power draw, Spectra also \
        estimates each process's share of the watts drawn above the idle baseline. That \
        share is an apportionment of a real measurement, not a per-process power reading.
        """

    static let gpu = """
        GPU utilisation is read from the graphics driver's performance statistics. Apple \
        publishes no supported API for this, so it is best-effort and may be missing \
        entirely on some hardware.
        """

    static let thermal = """
        macOS's own assessment of thermal conditions. Under Serious or Critical the system \
        reduces performance to manage heat.
        """
}
