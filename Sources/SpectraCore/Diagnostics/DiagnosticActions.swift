import Darwin
import Foundation

/// A system diagnostic Spectra can run on the user's behalf (AGENTS.md section 54).
public enum DiagnosticAction: String, Sendable, CaseIterable, Identifiable {
    case sampleProcess, spindump, systemDiagnostics

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .sampleProcess: "Sample Process"
        case .spindump: "Spindump"
        case .systemDiagnostics: "System Diagnostics"
        }
    }

    /// Exactly what will happen, shown before anything runs. Section 54 forbids running
    /// expensive diagnostics silently.
    public var explanation: String {
        switch self {
        case .sampleProcess:
            """
            Watches one process for a few seconds and records what its threads are doing, \
            then writes a report. This is the standard way to find where a program is \
            spending its time when it is busy or unresponsive.

            It does not interrupt the process and is safe to run at any time.
            """
        case .spindump:
            """
            Records what every process on the system is doing, which is how unresponsive \
            applications are usually diagnosed.

            This inspects other users' processes, so macOS requires administrator rights. \
            Spectra does not ask for your password: run the command it gives you in \
            Terminal instead.
            """
        case .systemDiagnostics:
            """
            Collects a full system diagnostic archive: logs, process state and \
            configuration. It takes several minutes, produces a large file, and the result \
            may contain personal information, so read it before sending it anywhere.

            Spectra will not run this for you. Use the command shown, which is the same one \
            Apple documents.
            """
        }
    }

    /// Whether Spectra will run it directly, or only hand over the command.
    public var isRunnable: Bool { self == .sampleProcess }

    public var requiresProcess: Bool { self == .sampleProcess }
}

public struct DiagnosticResult: Sendable {
    public let action: DiagnosticAction
    public let succeeded: Bool
    public let output: String
    public let savedTo: URL?

    public init(action: DiagnosticAction, succeeded: Bool, output: String, savedTo: URL?) {
        self.action = action
        self.succeeded = succeeded
        self.output = output
        self.savedTo = savedTo
    }
}

/// Runs the diagnostics Spectra is willing to run itself.
///
/// The line drawn here is deliberate. `sample` inspects a single process the user picked,
/// finishes in seconds, and needs no privileges, so Spectra runs it. `spindump` and
/// `sysdiagnose` need administrator rights and produce large archives that can contain
/// personal data; rather than prompt for a password or shell out with elevated privileges,
/// Spectra hands over the exact command to run. A monitoring tool asking for admin rights
/// to run a system-wide dump is precisely the pattern users should be suspicious of.
public struct DiagnosticRunner: Sendable {

    public init() {}

    /// The command a user should run themselves for the actions Spectra will not run.
    public func command(for action: DiagnosticAction, pid: pid_t?) -> String? {
        switch action {
        case .sampleProcess:
            return pid.map { "sample \($0) 5 -file ~/Desktop/sample-\($0).txt" }
        case .spindump:
            return pid.map { "sudo spindump \($0) 5 -file ~/Desktop/spindump-\($0).txt" }
                ?? "sudo spindump 5 -file ~/Desktop/spindump.txt"
        case .systemDiagnostics:
            return "sudo sysdiagnose"
        }
    }

    /// Samples one process. Blocking; call it off the main thread.
    ///
    /// - Parameter duration: seconds to watch. Kept short because the caller is waiting.
    public func sampleProcess(pid: pid_t, duration: Int = 3) -> DiagnosticResult {
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/sample") else {
            return DiagnosticResult(
                action: .sampleProcess, succeeded: false,
                output: "The sample tool is not present on this Mac.", savedTo: nil
            )
        }

        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("spectra-sample-\(pid)-\(Int(Date().timeIntervalSince1970)).txt")

        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/sample")
        task.arguments = [String(pid), String(duration), "-file", destination.path]
        let output = Pipe()
        task.standardOutput = output
        task.standardError = output

        do {
            try task.run()
        } catch {
            return DiagnosticResult(
                action: .sampleProcess, succeeded: false,
                output: error.localizedDescription, savedTo: nil
            )
        }

        // Drain before waiting: waiting first deadlocks the child once the pipe fills.
        let data = output.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()
        let console = String(decoding: data, as: UTF8.self)

        guard task.terminationStatus == 0,
              let report = try? String(contentsOf: destination, encoding: .utf8)
        else {
            return DiagnosticResult(
                action: .sampleProcess, succeeded: false,
                output: console.isEmpty
                    ? "sample exited with status \(task.terminationStatus). This usually means the process is owned by another user."
                    : console,
                savedTo: nil
            )
        }
        return DiagnosticResult(
            action: .sampleProcess, succeeded: true, output: report, savedTo: destination
        )
    }
}
