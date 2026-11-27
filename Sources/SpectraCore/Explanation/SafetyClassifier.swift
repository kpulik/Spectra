import Darwin
import Foundation

public enum SafetyLevel: Int, Sendable, Equatable, Comparable, CaseIterable {
    case safeToClose = 0
    case usuallySafe = 1
    case useCaution = 2
    case systemProcess = 3
    case criticalSystemProcess = 4
    /// Not "probably fine" — genuinely undetermined. Rendered as such.
    case unknown = 5

    public static func < (lhs: SafetyLevel, rhs: SafetyLevel) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    public var displayName: String {
        switch self {
        case .safeToClose: "Safe to close"
        case .usuallySafe: "Usually safe"
        case .useCaution: "Use caution"
        case .systemProcess: "System process"
        case .criticalSystemProcess: "Critical system process"
        case .unknown: "Safety assessment unavailable"
        }
    }

    public var requiresStrongConfirmation: Bool {
        self == .systemProcess || self == .criticalSystemProcess || self == .unknown
    }
}

public enum ExplanationConfidence: Int, Sendable, Equatable, CaseIterable {
    case known, likely, unknown

    public var displayName: String {
        switch self {
        case .known: "Known"
        case .likely: "Likely"
        case .unknown: "Unknown"
        }
    }
}

/// The evidence behind a classification, so the UI can show its reasoning rather than
/// asking the user to trust a coloured badge.
public struct SafetyAssessment: Sendable, Equatable {
    public let level: SafetyLevel
    public let confidence: ExplanationConfidence
    public let reasons: [String]
    /// What the user should expect if they go ahead.
    public let consequence: String
    /// Whether launchd is likely to restart it.
    public let restartsAutomatically: Bool

    public init(
        level: SafetyLevel, confidence: ExplanationConfidence, reasons: [String],
        consequence: String, restartsAutomatically: Bool
    ) {
        self.level = level
        self.confidence = confidence
        self.reasons = reasons
        self.consequence = consequence
        self.restartsAutomatically = restartsAutomatically
    }
}

/// Classifies how dangerous it is to terminate a process.
///
/// AGENTS.md section 19 forbids classifying on process name alone, because a name is the
/// one attribute anything can claim: a binary in `~/Downloads` called `WindowServer` must
/// not inherit the real one's status. Every rule here is anchored on the executable path,
/// uid, pid, or bundle identifier, and the name is only ever used to *raise* suspicion,
/// never to grant trust on its own.
public struct SafetyClassifier: Sendable {

    /// Processes whose loss breaks the login session or the machine. Matched by name
    /// **and** an Apple-owned system path.
    private static let criticalNames: Set<String> = [
        "launchd", "kernel_task", "WindowServer", "loginwindow", "logind",
        "opendirectoryd", "securityd", "configd", "powerd", "amfid", "syspolicyd",
        "coreaudiod", "hidd", "diskarbitrationd", "notifyd", "distnoted", "cfprefsd",
        "UserEventAgent", "launchservicesd", "runningboardd", "watchdogd",
    ]

    /// Path prefixes that only the OS installer and system updates can write to.
    private static let systemPathPrefixes = [
        "/System/", "/usr/libexec/", "/usr/sbin/", "/usr/bin/", "/sbin/", "/bin/",
    ]

    private static let userApplicationPrefixes = [
        "/Applications/", "/Users/", "/opt/homebrew/", "/usr/local/",
    ]

    public init() {}

    public func assess(_ process: ProcessSnapshot, isSelf: Bool = false) -> SafetyAssessment {
        var reasons: [String] = []
        let path = process.executablePath
        let name = process.shortName
        let inSystemPath = path.map { p in
            Self.systemPathPrefixes.contains { p.hasPrefix($0) }
        } ?? false
        let inUserPath = path.map { p in
            Self.userApplicationPrefixes.contains { p.hasPrefix($0) }
        } ?? false
        let appleBundle = process.bundleIdentifier?.hasPrefix("com.apple.") ?? false

        if isSelf {
            return SafetyAssessment(
                level: .useCaution,
                confidence: .known,
                reasons: ["This is Spectra itself."],
                consequence: "Quitting stops the monitoring you are looking at right now.",
                restartsAutomatically: false
            )
        }

        // The kernel and pid 1 are unconditional: nothing else can occupy those pids.
        if process.pid == 0 {
            return SafetyAssessment(
                level: .criticalSystemProcess, confidence: .known,
                reasons: ["This is the kernel itself (pid 0)."],
                consequence: "The kernel cannot be terminated. macOS would stop functioning.",
                restartsAutomatically: false
            )
        }
        if process.pid == 1 {
            return SafetyAssessment(
                level: .criticalSystemProcess, confidence: .known,
                reasons: ["This is launchd (pid 1), the parent of every other process."],
                consequence: "Terminating launchd panics the system and forces a restart.",
                restartsAutomatically: false
            )
        }

        // Critical by name only when the binary genuinely lives in a system location.
        if Self.criticalNames.contains(name) {
            if inSystemPath || path == nil {
                reasons.append("Runs from a protected system location.")
                reasons.append("Provides core macOS functionality that other processes depend on.")
                return SafetyAssessment(
                    level: .criticalSystemProcess, confidence: .known,
                    reasons: reasons,
                    consequence: "Core system services may stop working, and you may need to log out or restart.",
                    restartsAutomatically: true
                )
            } else {
                // Same name, wrong place: that is a reason for more suspicion, not less.
                reasons.append(
                    "Uses the name of a macOS system process but does not run from a system location."
                )
                reasons.append("Executable path: \(path ?? "unknown").")
                return SafetyAssessment(
                    level: .unknown, confidence: .unknown, reasons: reasons,
                    consequence: "Spectra could not confirm what this process is. Investigate before quitting it.",
                    restartsAutomatically: false
                )
            }
        }

        if inSystemPath || (appleBundle && process.isRoot) {
            reasons.append(
                inSystemPath
                    ? "Runs from a protected system location (\(path ?? ""))."
                    : "Signed with an Apple bundle identifier and running as root."
            )
            if process.isRoot { reasons.append("Runs as root.") }
            return SafetyAssessment(
                level: .systemProcess, confidence: .likely, reasons: reasons,
                consequence: "The service may restart automatically, or a macOS feature may stop working until you log out and back in.",
                restartsAutomatically: true
            )
        }

        if process.isApplication, !process.isRoot, inUserPath {
            reasons.append("Appears to be a user application.")
            if let bundle = process.bundleIdentifier { reasons.append("Bundle identifier: \(bundle).") }
            return SafetyAssessment(
                level: .safeToClose, confidence: .likely, reasons: reasons,
                consequence: "The application closes. Unsaved work may be lost.",
                restartsAutomatically: false
            )
        }

        // Helper processes belonging to an application bundle (renderers, XPC services).
        if let path, path.contains(".app/Contents/"), !process.isRoot {
            reasons.append("Helper process belonging to an application bundle.")
            return SafetyAssessment(
                level: .usuallySafe, confidence: .likely, reasons: reasons,
                consequence: "The owning application usually recovers or restarts the helper. Work in that part of the app may be lost.",
                restartsAutomatically: true
            )
        }

        if process.isRoot {
            reasons.append("Runs as root but is not in a recognised Apple system location.")
            if let path { reasons.append("Executable path: \(path).") }
            return SafetyAssessment(
                level: .useCaution, confidence: .unknown, reasons: reasons,
                consequence: "This may be third-party software installed system-wide. Quitting it could interrupt whatever it manages.",
                restartsAutomatically: false
            )
        }

        if !process.isRoot, process.uid == getuid() {
            reasons.append("Runs under your user account.")
            if let path { reasons.append("Executable path: \(path).") }
            return SafetyAssessment(
                level: .usuallySafe, confidence: .likely, reasons: reasons,
                consequence: "The process stops. Anything it was doing for you stops with it.",
                restartsAutomatically: false
            )
        }

        // Deliberate dead end: an unrecognised process gets "unknown", never a
        // reassuring default (section 19).
        return SafetyAssessment(
            level: .unknown, confidence: .unknown,
            reasons: reasons.isEmpty ? ["Spectra could not determine what this process does."] : reasons,
            consequence: "Spectra cannot predict what happens if you quit this process.",
            restartsAutomatically: false
        )
    }
}
