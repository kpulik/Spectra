import Darwin
import Foundation

/// Unix signals Spectra can send, with plain-language framing (AGENTS.md section 22).
public enum ProcessSignal: Int32, Sendable, CaseIterable, Identifiable {
    case terminate = 15   // SIGTERM
    case kill = 9         // SIGKILL
    case interrupt = 2    // SIGINT
    case hangup = 1       // SIGHUP
    case stop = 17        // SIGSTOP
    case cont = 19        // SIGCONT

    public var id: Int32 { rawValue }

    public var name: String {
        switch self {
        case .terminate: "SIGTERM"
        case .kill: "SIGKILL"
        case .interrupt: "SIGINT"
        case .hangup: "SIGHUP"
        case .stop: "SIGSTOP"
        case .cont: "SIGCONT"
        }
    }

    public var technicalDescription: String {
        switch self {
        case .terminate: "Requests that the process terminate. Can be caught and handled."
        case .kill: "Terminates the process immediately. Cannot be caught, blocked, or ignored."
        case .interrupt: "Interrupt from keyboard, equivalent to Control-C."
        case .hangup: "Terminal hangup. Many daemons reload their configuration instead of exiting."
        case .stop: "Suspends execution. Cannot be caught or ignored."
        case .cont: "Resumes a process that was previously suspended."
        }
    }

    public var plainDescription: String {
        switch self {
        case .terminate: "Ask the process to shut itself down cleanly."
        case .kill: "Stop the process instantly, with no chance to save anything."
        case .interrupt: "Interrupt the process, the same as pressing Control-C in a terminal."
        case .hangup: "Tell the process its terminal went away. Background services often reload settings."
        case .stop: "Freeze the process. It stays in memory but stops running until resumed."
        case .cont: "Resume a process that was frozen."
        }
    }

    /// Signals that lose unsaved work or leave the system in an odd state need stronger
    /// confirmation than a polite request to quit.
    public var isDangerous: Bool {
        switch self {
        case .terminate, .cont, .interrupt: false
        case .kill, .stop, .hangup: true
        }
    }

    /// Only SIGTERM and SIGKILL are offered outside Expert Mode (section 75).
    public var isBasic: Bool { self == .terminate || self == .kill }
}

/// Result of re-reading a process immediately before acting on it.
public enum ProcessRevalidation: Sendable, Equatable {
    /// Same pid, same start time: the row still points at the process the user selected.
    case unchanged
    /// The pid exists but belongs to a different process now (PID reuse).
    case identityChanged(newName: String)
    /// The process exited.
    case gone
}

public enum TerminationOutcome: Sendable, Equatable {
    case succeeded
    case refusedSelf
    case refusedIdentityChanged(newName: String)
    case refusedProcessGone
    case permissionDenied
    case failed(String)

    public var didTerminate: Bool { self == .succeeded }
}

/// Termination with mandatory identity revalidation.
///
/// AGENTS.md section 68 makes this flow non-negotiable, and the reason is concrete: a
/// process table refreshed on a timer can be seconds stale, PIDs get recycled quickly on a
/// busy machine, and a confirmation dialog adds however long the user takes to read it.
/// Without a check between "user clicked Quit" and `kill(2)`, Spectra could send SIGKILL to
/// whatever unrelated program inherited that pid. Every entry point here re-reads the
/// kernel and compares the full identity (pid **and** start time) before signalling.
public struct ProcessControl: Sendable {

    public init() {}

    /// Re-reads the process table for this pid and checks it is still the same process.
    public func revalidate(_ identity: ProcessIdentity) -> ProcessRevalidation {
        guard let proc = KernProc.one(pid: identity.pid) else { return .gone }
        let current = KernProc.identity(of: proc)
        guard current == identity else {
            return .identityChanged(newName: KernProc.command(of: proc))
        }
        return .unchanged
    }

    /// Sends `signal` only if the process is still the one identified by `identity`.
    ///
    /// - Important: Callers must pass the identity captured when the user made the
    ///   decision, not a freshly re-read one, or the check is meaningless.
    @discardableResult
    public func send(_ signal: ProcessSignal, to identity: ProcessIdentity) -> TerminationOutcome {
        // Keep the self-process boundary in the authoritative sink. UI checks alone are
        // insufficient because callers can disable confirmation or use another action path.
        guard identity.pid != getpid() else { return .refusedSelf }

        switch revalidate(identity) {
        case .gone:
            return .refusedProcessGone
        case .identityChanged(let newName):
            return .refusedIdentityChanged(newName: newName)
        case .unchanged:
            break
        }

        // Never signal the whole process group or pid <= 0: kill(0, ...) hits every
        // process in our group and kill(-1, ...) hits everything we own.
        guard identity.pid > 0 else {
            return .failed("Refusing to signal pid \(identity.pid)")
        }

        if kill(identity.pid, signal.rawValue) == 0 { return .succeeded }

        switch errno {
        case EPERM: return .permissionDenied
        case ESRCH: return .refusedProcessGone
        default: return .failed(String(cString: strerror(errno)))
        }
    }

    /// Confirms the process actually went away. `kill` returning 0 only means the signal
    /// was delivered; a process can ignore SIGTERM entirely.
    public func hasExited(_ identity: ProcessIdentity) -> Bool {
        revalidate(identity) != .unchanged
    }

    /// True when the identity refers to this very process, so the UI can refuse to let
    /// Spectra kill itself by accident (section 69).
    public func isSelf(_ identity: ProcessIdentity) -> Bool {
        identity.pid == getpid()
    }
}
