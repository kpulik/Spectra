import Darwin
import Foundation

/// Process table filters, mirroring Activity Monitor's view menu (AGENTS.md section 13).
public enum ProcessFilter: String, Sendable, CaseIterable, Identifiable {
    case all, allHierarchically, mine, system, otherUsers, active, applications, restricted

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .all: "All Processes"
        case .allHierarchically: "All Processes, Hierarchically"
        case .mine: "My Processes"
        case .system: "System Processes"
        case .otherUsers: "Other User Processes"
        case .active: "Active Processes"
        case .applications: "Applications"
        case .restricted: "Restricted Processes"
        }
    }

    public var isHierarchical: Bool { self == .allHierarchically }

    public func matches(_ process: ProcessSnapshot, currentUID: uid_t) -> Bool {
        switch self {
        case .all, .allHierarchically: true
        case .mine: process.uid == currentUID
        case .system: process.isRoot
        case .otherUsers: process.uid != currentUID && !process.isRoot
        case .active: (process.cpuPercent.value ?? 0) > 0.1 || process.state == .running
        case .applications: process.isApplication
        case .restricted: process.isRestricted
        }
    }
}

/// Free-text and command-style process search (AGENTS.md section 15).
///
/// Plain words match across every identifying field, so typing `chrome` finds the browser
/// and all of its helpers. Comparisons such as `cpu > 50` or `memory > 1GB` filter
/// numerically, and comma-separated terms are combined with AND.
///
/// A comparison against a metric the kernel refused for that process never matches: a
/// restricted process has no CPU value, and treating that as 0 would silently hide it from
/// `cpu > 50` while implying it was measured.
public struct ProcessQuery: Sendable {
    public let terms: [Term]

    public enum Term: Sendable {
        case text(String)
        case comparison(Field, Comparator, Value)
    }

    public enum Field: String, Sendable, CaseIterable {
        case cpu, memory, threads, pid, user, state, wakeups
    }

    public enum Comparator: String, Sendable {
        case greaterThan = ">"
        case lessThan = "<"
        case equal = "="
    }

    public enum Value: Sendable {
        case number(Double)
        case text(String)
    }

    public var isEmpty: Bool { terms.isEmpty }

    public init(_ raw: String) {
        var parsed: [Term] = []
        for chunk in raw.split(separator: ",") {
            let trimmed = chunk.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            if let comparison = Self.parseComparison(trimmed) {
                parsed.append(comparison)
            } else {
                parsed.append(.text(trimmed.lowercased()))
            }
        }
        terms = parsed
    }

    private static func parseComparison(_ input: String) -> Term? {
        for comparator in [Comparator.greaterThan, .lessThan, .equal] {
            guard let range = input.range(of: comparator.rawValue) else { continue }
            let lhs = input[input.startIndex..<range.lowerBound]
                .trimmingCharacters(in: .whitespaces).lowercased()
            let rhs = input[range.upperBound...].trimmingCharacters(in: .whitespaces)
            guard let field = Field(rawValue: lhs), !rhs.isEmpty else { continue }

            switch field {
            case .user, .state:
                return .comparison(field, comparator, .text(rhs.lowercased()))
            case .memory:
                guard let bytes = parseBytes(rhs) else { return nil }
                return .comparison(field, comparator, .number(bytes))
            case .cpu, .threads, .pid, .wakeups:
                guard let number = Double(rhs.replacingOccurrences(of: "%", with: "")) else {
                    return nil
                }
                return .comparison(field, comparator, .number(number))
            }
        }
        return nil
    }

    /// Accepts `1GB`, `512 MB`, `1.5GiB`, or a bare byte count.
    static func parseBytes(_ input: String) -> Double? {
        let normalised = input.lowercased().replacingOccurrences(of: " ", with: "")
        let suffixes: [(String, Double)] = [
            ("gib", 1_073_741_824), ("mib", 1_048_576), ("kib", 1024),
            ("gb", 1_000_000_000), ("mb", 1_000_000), ("kb", 1000),
            ("g", 1_000_000_000), ("m", 1_000_000), ("k", 1000), ("b", 1),
        ]
        for (suffix, multiplier) in suffixes where normalised.hasSuffix(suffix) {
            let number = normalised.dropLast(suffix.count)
            guard let value = Double(number) else { return nil }
            return value * multiplier
        }
        return Double(normalised)
    }

    public func matches(_ process: ProcessSnapshot) -> Bool {
        terms.allSatisfy { term in
            switch term {
            case .text(let needle): Self.matchesText(process, needle)
            case .comparison(let field, let comparator, let value):
                Self.matchesComparison(process, field, comparator, value)
            }
        }
    }

    private static func matchesText(_ process: ProcessSnapshot, _ needle: String) -> Bool {
        let haystacks = [
            process.name.lowercased(),
            process.shortName.lowercased(),
            String(process.pid),
            process.userName?.lowercased() ?? "",
            process.bundleIdentifier?.lowercased() ?? "",
            process.executablePath?.lowercased() ?? "",
            process.applicationName?.lowercased() ?? "",
        ]
        return haystacks.contains { $0.contains(needle) }
    }

    private static func matchesComparison(
        _ process: ProcessSnapshot, _ field: Field, _ comparator: Comparator, _ value: Value
    ) -> Bool {
        switch (field, value) {
        case (.user, .text(let text)):
            return compareText(process.userName?.lowercased() ?? "", comparator, text)
        case (.state, .text(let text)):
            return compareText(process.state.rawValue.lowercased(), comparator, text)
        default:
            break
        }

        guard case .number(let threshold) = value else { return false }
        // A metric the kernel refused is not zero, so it cannot satisfy any comparison.
        let actual: Double?
        switch field {
        case .cpu: actual = process.cpuPercent.value
        case .memory: actual = process.memoryFootprint.value.map { Double($0) }
        case .threads: actual = process.threadCount.value.map { Double($0) }
        case .pid: actual = Double(process.pid)
        case .wakeups: actual = process.idleWakeupsPerSecond.value
        case .user, .state: actual = nil
        }
        guard let actual else { return false }

        switch comparator {
        case .greaterThan: return actual > threshold
        case .lessThan: return actual < threshold
        case .equal: return abs(actual - threshold) < 0.0001
        }
    }

    private static func compareText(_ actual: String, _ comparator: Comparator, _ expected: String) -> Bool {
        switch comparator {
        case .equal: actual == expected
        case .greaterThan, .lessThan: actual.contains(expected)
        }
    }
}
