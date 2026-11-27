import Foundation

/// Reuses a process safety verdict for the lifetime of its observation identity.
///
/// Classification is derived from immutable identity metadata, so repeating it every time a
/// live CPU value changes only adds work to the process table. A PID reuse has a new start
/// time and therefore a different key, so it can never inherit an older process's verdict.
public struct SafetyAssessmentCache {
    private var values: [ProcessIdentity: SafetyAssessment] = [:]

    public init() {}

    public mutating func assessment(
        for process: ProcessSnapshot,
        classifier: SafetyClassifier,
        isSelf: Bool = false
    ) -> SafetyAssessment {
        if let cached = values[process.identity] { return cached }
        let assessment = classifier.assess(process, isSelf: isSelf)
        values[process.identity] = assessment
        return assessment
    }

    /// Processes no longer observed cannot be reached from the UI, so discard their cache
    /// entries instead of retaining one verdict for every process ever launched.
    public mutating func retainOnly(_ identities: Set<ProcessIdentity>) {
        values = values.filter { identities.contains($0.key) }
    }

    public var count: Int { values.count }
}
