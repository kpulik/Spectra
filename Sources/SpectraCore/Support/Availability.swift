import Foundation

/// A metric that macOS may or may not be able to supply.
///
/// The product rule (AGENTS.md section 67) is that an unavailable metric must never be
/// rendered as `0`. Wrapping the value forces every call site to decide what to show
/// when the data genuinely is not there, and to say *why*.
/// Why a metric is missing.
///
/// Declared outside `Availability` on purpose: a type nested in a generic is itself
/// parameterised, which would make `Availability<A>.Reason` and `Availability<B>.Reason`
/// different types and block generic transforms like `map`.
public enum MetricUnavailableReason: Sendable, Equatable, Hashable {
    /// A rate metric that needs two samples and only has one so far.
    case warmingUp
    /// The kernel refused the request for this process (typical for root-owned
    /// processes when Spectra runs unprivileged).
    case permissionDenied
    /// No supported public API exposes this on this machine.
    case notSupported(String)
    /// The API exists but this sample failed.
    case collectionFailed(String)
    /// A system feature that is switched off (for example Content Caching).
    case notEnabled(String)

    public var displayText: String {
        switch self {
        case .warmingUp: "Collecting first sample"
        case .permissionDenied: "Requires elevated privileges"
        case .notSupported(let why): why
        case .collectionFailed(let why): why
        case .notEnabled(let why): why
        }
    }

    /// Short form for dense contexts such as table cells.
    public var shortText: String {
        switch self {
        case .warmingUp: "—"
        case .permissionDenied: "Restricted"
        case .notSupported: "Unavailable"
        case .collectionFailed: "No data"
        case .notEnabled: "Off"
        }
    }
}

public enum Availability<Value: Sendable>: Sendable {
    case available(Value)
    case unavailable(MetricUnavailableReason)

    public typealias Reason = MetricUnavailableReason

    public var value: Value? {
        if case .available(let v) = self { return v }
        return nil
    }

    public var reason: Reason? {
        if case .unavailable(let r) = self { return r }
        return nil
    }

    public var isAvailable: Bool { value != nil }

    public func map<T: Sendable>(_ transform: (Value) -> T) -> Availability<T> {
        switch self {
        case .available(let v): Availability<T>.available(transform(v))
        case .unavailable(let r): Availability<T>.unavailable(r)
        }
    }
}

extension Availability: Equatable where Value: Equatable {}

public extension Availability where Value: BinaryFloatingPoint {
    /// Only for aggregation maths that must skip missing values; never for display.
    var valueOrZero: Value { value ?? 0 }
}
