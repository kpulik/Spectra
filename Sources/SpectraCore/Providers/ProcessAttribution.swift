import Darwin
import Foundation
import IOKit

/// Per-process GPU usage from the accelerator's user clients.
///
/// Every process that talks to Metal owns an `IOAccelerator` user client in the
/// IORegistry, tagged with `IOUserClientCreator` ("pid 629, WindowServer") and carrying an
/// `AppUsage` array whose entries hold a cumulative `accumulatedGPUTime` in nanoseconds.
/// Differencing that counter gives real per-process GPU time.
///
/// API tier: **Tier 3**. IORegistry access is public, the property names are not
/// documented. Absent properties degrade to no data rather than a guess.
public final class GPUProcessCollector {
    private var previous: [pid_t: (gpuNanoseconds: UInt64, time: Date)] = [:]

    public init() {}

    public func reset() { previous.removeAll() }

    /// Returns GPU busy percentage per pid, expressed the same way as process CPU:
    /// GPU time consumed divided by wall-clock time elapsed.
    public func sample(at now: Date) -> [pid_t: Double] {
        var totals: [pid_t: UInt64] = [:]

        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(
            kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator
        ) == KERN_SUCCESS else { return [:] }
        defer { IOObjectRelease(iterator) }

        var service = IOIteratorNext(iterator)
        while service != 0 {
            defer {
                IOObjectRelease(service)
                service = IOIteratorNext(iterator)
            }
            var children: io_iterator_t = 0
            guard IORegistryEntryGetChildIterator(service, kIOServicePlane, &children) == KERN_SUCCESS
            else { continue }
            defer { IOObjectRelease(children) }

            var child = IOIteratorNext(children)
            while child != 0 {
                defer {
                    IOObjectRelease(child)
                    child = IOIteratorNext(children)
                }
                var unmanaged: Unmanaged<CFMutableDictionary>?
                guard IORegistryEntryCreateCFProperties(child, &unmanaged, kCFAllocatorDefault, 0)
                        == KERN_SUCCESS,
                      let properties = unmanaged?.takeRetainedValue() as? [String: Any],
                      let creator = properties["IOUserClientCreator"] as? String,
                      let pid = Self.parsePID(from: creator),
                      let usage = properties["AppUsage"] as? [[String: Any]]
                else { continue }

                // One client can own several command queues; they all bill to the process.
                for entry in usage {
                    guard let nanoseconds = (entry["accumulatedGPUTime"] as? NSNumber)?.uint64Value
                    else { continue }
                    totals[pid, default: 0] += nanoseconds
                }
            }
        }

        var result: [pid_t: Double] = [:]
        var next: [pid_t: (UInt64, Date)] = [:]
        for (pid, total) in totals {
            if let last = previous[pid] {
                let elapsed = now.timeIntervalSince(last.time)
                if elapsed > 0, elapsed <= RateTracker.maximumPlausibleInterval,
                   total >= last.gpuNanoseconds {
                    let percent = Double(total - last.gpuNanoseconds) / (elapsed * 1_000_000_000) * 100
                    // A process can exceed 100% only through parallel queues; clamp the
                    // obviously bogus rather than showing 4000%.
                    result[pid] = Swift.min(percent, 100 * 8)
                }
            }
            next[pid] = (total, now)
        }
        previous = next
        return result
    }

    /// `IOUserClientCreator` looks like "pid 629, WindowServer".
    static func parsePID(from creator: String) -> pid_t? {
        guard let range = creator.range(of: "pid ") else { return nil }
        let rest = creator[range.upperBound...]
        let digits = rest.prefix { $0.isNumber }
        return pid_t(digits)
    }
}

/// Per-process network throughput, sourced from `nettop`.
///
/// macOS exposes no supported public API for per-process network attribution: the
/// framework `nettop` itself uses is private. `nettop(1)` is a documented command-line tool
/// that reports cumulative per-process byte counters and, unlike `libproc`, answers for
/// root-owned processes without privileges.
///
/// API tier: **Tier 4**, justified because there is no lower-tier route to the metric at
/// all. Two consequences shaped the design:
///
/// - A single `nettop` invocation takes about five seconds to produce one sample, so
///   polling it per refresh is impossible. Instead one long-lived child streams samples and
///   this class keeps the latest totals.
/// - The child's stdout is drained continuously by a readability handler. Waiting on the
///   process while its pipe fills would deadlock once the 64 KB buffer is full.
///
/// Off by default: spawning a subprocess is a side effect a monitor should not take
/// without being asked.
public final class NetworkProcessCollector {
    private var process: Process?
    private var pipe: Pipe?
    private var partialLine = ""

    private let lock = NSLock()
    private var totals: [pid_t: (inBytes: UInt64, outBytes: UInt64)] = [:]
    private var previous: [pid_t: (inBytes: UInt64, outBytes: UInt64, time: Date)] = [:]
    private var currentRates: [pid_t: (inRate: Double, outRate: Double)] = [:]
    /// Diagnostic counter: rows successfully parsed since start.
    private var parsedRows = 0

    public private(set) var isRunning = false
    public private(set) var failureReason: String?

    public init() {}

    deinit { stopChild() }

    public func start(interval: TimeInterval = 2) {
        guard process == nil else { return }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/nettop")
        task.arguments = [
            "-P",                          // per-process totals, not per-connection
            "-x",                          // plain output, no human formatting
            "-J", "bytes_in,bytes_out",    // only the columns we use
            // -L (logging) rather than -l (display). They differ in a way that matters:
            // -l reports bytes transferred *within each interval*, which is 0 for almost
            // every process, while -L reports *cumulative* counters, which is what the
            // delta arithmetic here expects. 0 means stream indefinitely.
            "-L", "0",
            "-s", String(Int(max(1, interval))),
        ]
        let output = Pipe()
        task.standardOutput = output
        // stderr goes nowhere rather than into an undrained pipe that could block the child.
        task.standardError = FileHandle.nullDevice

        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else { return }
            self?.consume(String(decoding: data, as: UTF8.self))
        }

        do {
            try task.run()
            process = task
            pipe = output
            isRunning = true
            failureReason = nil
        } catch {
            failureReason = error.localizedDescription
            isRunning = false
        }
    }

    public func stop() {
        stopChild()
        lock.lock()
        totals.removeAll()
        previous.removeAll()
        lock.unlock()
    }

    private func stopChild() {
        pipe?.fileHandleForReading.readabilityHandler = nil
        if let process, process.isRunning { process.terminate() }
        process = nil
        pipe = nil
        isRunning = false
    }

    public func reset() {
        lock.lock()
        previous.removeAll()
        currentRates.removeAll()
        lock.unlock()
    }

    private func consume(_ chunk: String) {
        partialLine += chunk
        var lines = partialLine.components(separatedBy: "\n")
        partialLine = lines.popLast() ?? ""

        var parsed: [pid_t: (UInt64, UInt64)] = [:]
        for line in lines {
            guard let row = Self.parse(line: line) else { continue }
            // nettop repeats a process per row set; last value for a pid wins.
            parsed[row.pid] = (row.inBytes, row.outBytes)
        }
        guard !parsed.isEmpty else { return }
        let now = Date()

        // Rates are derived from nettop's own consecutive samples, per pid, rather than
        // between Spectra's sampling calls. nettop streams in 4 KB pipe blocks, so one of
        // its samples spans several reads here and batch boundaries are meaningless.
        // Keying on the pid also means a rate appears as soon as that process has been
        // seen twice, instead of waiting for two of our refresh cycles.
        lock.lock()
        for (pid, value) in parsed {
            totals[pid] = value
            parsedRows += 1
            guard let prior = previous[pid] else {
                previous[pid] = (value.0, value.1, now)
                continue
            }
            let elapsed = now.timeIntervalSince(prior.time)
            guard elapsed > 0.4, elapsed <= RateTracker.maximumPlausibleInterval,
                  value.0 >= prior.inBytes, value.1 >= prior.outBytes
            else { continue }
            currentRates[pid] = (
                Double(value.0 - prior.inBytes) / elapsed,
                Double(value.1 - prior.outBytes) / elapsed
            )
            previous[pid] = (value.0, value.1, now)
        }
        lock.unlock()
    }

    /// Rows parsed so far, for diagnostics when no data appears.
    public var parsedRowCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return parsedRows
    }

    /// Parses both the comma-delimited logging format and the column-padded stream format.
    /// Rows look like `apsd.600,1012219,3355951,` or `18:40:48 apsd.600  1012219  3355951`.
    static func parse(line: String) -> (pid: pid_t, inBytes: UInt64, outBytes: UInt64)? {
        let normalised = line.replacingOccurrences(of: ",", with: " ")
        let tokens = normalised.split(separator: " ").map(String.init)
        guard tokens.count >= 3 else { return nil }

        // The process token is "name.pid"; names themselves may contain dots.
        //
        // The stream format leads each row with a timestamp like "18:40:48.854797", whose
        // trailing digits also sit after a dot. Matching that instead of the process name
        // silently attributed every row to a fabricated pid, so timestamps are excluded
        // explicitly and the name part must contain at least one non-digit.
        guard let index = tokens.firstIndex(where: { token in
            guard !token.contains(":") else { return false }
            guard let lastDot = token.lastIndex(of: ".") else { return false }
            let name = token[token.startIndex..<lastDot]
            let suffix = token[token.index(after: lastDot)...]
            return !suffix.isEmpty && suffix.allSatisfy(\.isNumber)
                && !name.isEmpty && name.contains(where: { !$0.isNumber })
        }) else { return nil }

        let token = tokens[index]
        guard let lastDot = token.lastIndex(of: "."),
              let pid = pid_t(token[token.index(after: lastDot)...])
        else { return nil }

        let numbers = tokens[(index + 1)...].compactMap { UInt64($0) }
        guard numbers.count >= 2 else { return nil }
        return (pid, numbers[0], numbers[1])
    }

    /// Latest bytes-per-second per pid, computed as nettop samples arrive.
    public func rates(at now: Date) -> [pid_t: (inRate: Double, outRate: Double)] {
        lock.lock()
        defer { lock.unlock() }
        return currentRates
    }

    /// Cumulative totals per pid, for the process detail panel.
    public func cumulative() -> [pid_t: (inBytes: UInt64, outBytes: UInt64)] {
        lock.lock()
        defer { lock.unlock() }
        return totals
    }
}
