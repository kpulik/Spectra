import Darwin
import Foundation

/// A process and everything it spawned.
public struct ProcessNode: Identifiable, Sendable {
    public let process: ProcessSnapshot
    public let children: [ProcessNode]
    public let depth: Int

    public var id: ProcessIdentity { process.identity }

    public init(process: ProcessSnapshot, children: [ProcessNode], depth: Int) {
        self.process = process
        self.children = children
        self.depth = depth
    }

    /// CPU for this process plus every descendant. Restricted processes contribute
    /// nothing, so a subtree total is a lower bound, never an invention.
    public var subtreeCPU: Double {
        (process.cpuPercent.value ?? 0) + children.reduce(0) { $0 + $1.subtreeCPU }
    }

    public var subtreeMemory: UInt64 {
        (process.memoryFootprint.value ?? 0) + children.reduce(0) { $0 + $1.subtreeMemory }
    }

    public var descendantCount: Int {
        children.reduce(children.count) { $0 + $1.descendantCount }
    }
}

/// Builds the parent/child hierarchy (AGENTS.md section 16).
public enum ProcessTree {

    /// Assembles a forest from a flat process list.
    ///
    /// Robustness matters more than elegance here, because the input is a live process
    /// table that changed while it was being read:
    /// - a process whose parent is not in the list becomes a root rather than vanishing,
    /// - `launchd` (pid 1) is a root even though it reports itself as its own parent,
    /// - a parent cycle cannot hang the build, because each process is emitted at most once.
    public static func build(from processes: [ProcessSnapshot]) -> [ProcessNode] {
        var childrenByParent: [pid_t: [ProcessSnapshot]] = [:]
        var pids = Set<pid_t>()
        for process in processes {
            pids.insert(process.pid)
        }
        var roots: [ProcessSnapshot] = []
        for process in processes {
            // Self-parenting or a missing parent means this is a root of the visible forest.
            if process.parentPID == process.pid || !pids.contains(process.parentPID) {
                roots.append(process)
            } else {
                childrenByParent[process.parentPID, default: []].append(process)
            }
        }

        var visited = Set<ProcessIdentity>()

        func node(for process: ProcessSnapshot, depth: Int) -> ProcessNode {
            visited.insert(process.identity)
            // Children are skipped if already emitted elsewhere. Checking at the point of
            // descent, rather than on entry, is what keeps a cycle from re-emitting an
            // ancestor as a duplicate leaf; the depth cap is a backstop.
            let children = depth >= 64 ? [] : (childrenByParent[process.pid] ?? [])
                .sorted { $0.pid < $1.pid }
                .compactMap { child -> ProcessNode? in
                    guard !visited.contains(child.identity) else { return nil }
                    return node(for: child, depth: depth + 1)
                }
            return ProcessNode(process: process, children: children, depth: depth)
        }

        var forest = roots.sorted { $0.pid < $1.pid }.map { node(for: $0, depth: 0) }

        // A parent cycle leaves its members unreachable from any root, which would drop
        // them from the view entirely. Promote anything still unvisited to a root so every
        // process is displayed exactly once.
        for process in processes.sorted(by: { $0.pid < $1.pid })
        where !visited.contains(process.identity) {
            forest.append(node(for: process, depth: 0))
        }
        return forest
    }

    /// Flattens a forest depth-first, honouring which nodes are expanded.
    public static func flatten(
        _ nodes: [ProcessNode], expanded: Set<ProcessIdentity>
    ) -> [ProcessNode] {
        var result: [ProcessNode] = []
        func walk(_ node: ProcessNode) {
            result.append(node)
            guard expanded.contains(node.id) else { return }
            for child in node.children { walk(child) }
        }
        for node in nodes { walk(node) }
        return result
    }

    /// All identities in the forest, for expand-all.
    public static func allIdentities(_ nodes: [ProcessNode]) -> Set<ProcessIdentity> {
        var result = Set<ProcessIdentity>()
        func walk(_ node: ProcessNode) {
            result.insert(node.id)
            for child in node.children { walk(child) }
        }
        for node in nodes { walk(node) }
        return result
    }
}
