import Foundation

/// Content Caching statistics, matching the categories Activity Monitor's Cache tab shows
/// (AGENTS.md section 12).
public struct ContentCacheSample: Sendable, Equatable {
    public let isActivated: Bool
    public let isActive: Bool
    public let cacheUsed: UInt64
    public let cacheFree: UInt64
    /// 0 means unlimited.
    public let cacheLimit: UInt64
    public let bytesDropped: UInt64
    public let bytesImported: UInt64
    public let servedFromOrigin: UInt64
    public let servedFromParents: UInt64
    public let servedFromPeers: UInt64
    public let servedToChildren: UInt64
    public let servedToClients: UInt64
    public let servedToPeers: UInt64
    public let countingSince: String?

    public init(
        isActivated: Bool, isActive: Bool, cacheUsed: UInt64, cacheFree: UInt64,
        cacheLimit: UInt64, bytesDropped: UInt64, bytesImported: UInt64,
        servedFromOrigin: UInt64, servedFromParents: UInt64, servedFromPeers: UInt64,
        servedToChildren: UInt64, servedToClients: UInt64, servedToPeers: UInt64,
        countingSince: String?
    ) {
        self.isActivated = isActivated
        self.isActive = isActive
        self.cacheUsed = cacheUsed
        self.cacheFree = cacheFree
        self.cacheLimit = cacheLimit
        self.bytesDropped = bytesDropped
        self.bytesImported = bytesImported
        self.servedFromOrigin = servedFromOrigin
        self.servedFromParents = servedFromParents
        self.servedFromPeers = servedFromPeers
        self.servedToChildren = servedToChildren
        self.servedToClients = servedToClients
        self.servedToPeers = servedToPeers
        self.countingSince = countingSince
    }

    /// Everything handed to clients, children and peers.
    public var totalServed: UInt64 { servedToClients + servedToChildren + servedToPeers }
    /// Everything pulled in from upstream sources.
    public var totalStored: UInt64 { servedFromOrigin + servedFromParents + servedFromPeers }
}

/// Reads Content Caching statistics from `AssetCacheManagerUtil`.
///
/// API tier: **Tier 4**. There is no framework API for these counters; the supported
/// interface is this command-line tool, which supports `-j` for JSON output and runs
/// unprivileged. It is invoked only when the Cache view is on screen, never on a timer,
/// so nothing expensive runs in the background (AGENTS.md section 54).
public struct ContentCacheCollector: Sendable {
    private static let toolPath = "/usr/bin/AssetCacheManagerUtil"

    public init() {}

    public func sample() -> Availability<ContentCacheSample> {
        guard FileManager.default.isExecutableFile(atPath: Self.toolPath) else {
            return .unavailable(.notSupported("AssetCacheManagerUtil is not present"))
        }

        let task = Process()
        task.executableURL = URL(fileURLWithPath: Self.toolPath)
        task.arguments = ["status", "-j"]
        let output = Pipe()
        task.standardOutput = output
        task.standardError = FileHandle.nullDevice

        do {
            try task.run()
        } catch {
            return .unavailable(.collectionFailed(error.localizedDescription))
        }

        // Drain before waiting: waiting first deadlocks the child once the pipe buffer
        // fills, and this output can exceed it.
        let data = output.fileHandleForReading.readDataToEndOfFile()
        task.waitUntilExit()

        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let result = root["result"] as? [String: Any]
        else {
            return .unavailable(.collectionFailed("Could not parse AssetCacheManagerUtil output"))
        }

        func number(_ key: String) -> UInt64 {
            (result[key] as? NSNumber)?.uint64Value ?? 0
        }

        let activated = (result["Activated"] as? Bool) ?? false
        guard activated else {
            return .unavailable(.notEnabled("Content Caching is turned off for this Mac"))
        }

        return .available(
            ContentCacheSample(
                isActivated: activated,
                isActive: (result["Active"] as? Bool) ?? false,
                cacheUsed: number("CacheUsed"),
                cacheFree: number("CacheFree"),
                cacheLimit: number("CacheLimit"),
                bytesDropped: number("TotalBytesDropped"),
                bytesImported: number("TotalBytesImported"),
                servedFromOrigin: number("TotalBytesStoredFromOrigin"),
                servedFromParents: number("TotalBytesStoredFromParents"),
                servedFromPeers: number("TotalBytesStoredFromPeers"),
                servedToChildren: number("TotalBytesReturnedToChildren"),
                servedToClients: number("TotalBytesReturnedToClients"),
                servedToPeers: number("TotalBytesReturnedToPeers"),
                countingSince: result["TotalBytesAreSince"] as? String
            )
        )
    }
}
