import Darwin
import XCTest
@testable import SpectraCore

final class ProcessTreeTests: XCTestCase {

    private func process(
        _ pid: pid_t, parent: pid_t, cpu: Double? = 1, memory: UInt64? = 100
    ) -> ProcessSnapshot {
        makeProcess(
            pid: pid, name: "p\(pid)", parentPID: parent,
            cpuPercent: cpu.map { .available($0) } ?? .unavailable(.permissionDenied),
            memoryFootprint: memory.map { .available($0) } ?? .unavailable(.permissionDenied)
        )
    }

    func testBuildsParentChildHierarchy() {
        let roots = ProcessTree.build(from: [
            process(1, parent: 1),
            process(10, parent: 1),
            process(11, parent: 10),
            process(12, parent: 10),
        ])
        XCTAssertEqual(roots.count, 1)
        XCTAssertEqual(roots[0].process.pid, 1)
        XCTAssertEqual(roots[0].children.count, 1)
        XCTAssertEqual(roots[0].children[0].process.pid, 10)
        XCTAssertEqual(roots[0].children[0].children.map(\.process.pid), [11, 12])
    }

    func testDepthIsRecorded() {
        let roots = ProcessTree.build(from: [
            process(1, parent: 1), process(10, parent: 1), process(11, parent: 10),
        ])
        XCTAssertEqual(roots[0].depth, 0)
        XCTAssertEqual(roots[0].children[0].depth, 1)
        XCTAssertEqual(roots[0].children[0].children[0].depth, 2)
    }

    func testProcessWithMissingParentBecomesARootRatherThanDisappearing() {
        // The process table changes while it is being read, so a child can outlive the
        // parent's row. Dropping it would silently hide running processes.
        let roots = ProcessTree.build(from: [process(500, parent: 499)])
        XCTAssertEqual(roots.count, 1)
        XCTAssertEqual(roots[0].process.pid, 500)
    }

    func testSelfParentingProcessIsARoot() {
        // launchd reports itself as its own parent.
        let roots = ProcessTree.build(from: [process(1, parent: 1)])
        XCTAssertEqual(roots.count, 1)
        XCTAssertTrue(roots[0].children.isEmpty)
    }

    func testParentCycleTerminatesAndKeepsEveryProcessVisible() {
        // A cycle must not hang the build, duplicate nodes, or make processes vanish:
        // members of a cycle are unreachable from any real root.
        let roots = ProcessTree.build(from: [
            process(10, parent: 11),
            process(11, parent: 10),
        ])
        XCTAssertFalse(roots.isEmpty, "a parent cycle produced an empty forest")

        var seen: [pid_t] = []
        func walk(_ node: ProcessNode) {
            seen.append(node.process.pid)
            node.children.forEach(walk)
        }
        roots.forEach(walk)
        XCTAssertEqual(Set(seen), [10, 11], "cycle members disappeared from the tree")
        XCTAssertEqual(seen.count, 2, "cycle members were emitted more than once")
    }

    func testEveryProcessAppearsExactlyOnce() {
        let input = (1...20).map { pid in
            process(pid_t(pid), parent: pid == 1 ? 1 : pid_t(pid / 2))
        }
        let roots = ProcessTree.build(from: input)
        var seen: [pid_t] = []
        func walk(_ node: ProcessNode) {
            seen.append(node.process.pid)
            node.children.forEach(walk)
        }
        roots.forEach(walk)
        XCTAssertEqual(Set(seen).count, seen.count, "a process appeared twice")
        XCTAssertEqual(Set(seen), Set(input.map(\.pid)))
    }

    func testSubtreeTotalsAggregateDescendants() {
        let roots = ProcessTree.build(from: [
            process(1, parent: 1, cpu: 1, memory: 100),
            process(10, parent: 1, cpu: 2, memory: 200),
            process(11, parent: 10, cpu: 3, memory: 300),
        ])
        XCTAssertEqual(roots[0].subtreeCPU, 6, accuracy: 0.0001)
        XCTAssertEqual(roots[0].subtreeMemory, 600)
        XCTAssertEqual(roots[0].descendantCount, 2)
    }

    func testRestrictedProcessesContributeNothingToSubtreeTotals() {
        // A subtree total is a lower bound, never an invented figure.
        let roots = ProcessTree.build(from: [
            process(1, parent: 1, cpu: 1, memory: 100),
            process(10, parent: 1, cpu: nil, memory: nil),
        ])
        XCTAssertEqual(roots[0].subtreeCPU, 1, accuracy: 0.0001)
        XCTAssertEqual(roots[0].subtreeMemory, 100)
    }

    func testFlattenHonoursExpansion() {
        let roots = ProcessTree.build(from: [
            process(1, parent: 1), process(10, parent: 1), process(11, parent: 10),
        ])
        let collapsed = ProcessTree.flatten(roots, expanded: [])
        XCTAssertEqual(collapsed.map(\.process.pid), [1])

        let all = ProcessTree.allIdentities(roots)
        let expanded = ProcessTree.flatten(roots, expanded: all)
        XCTAssertEqual(expanded.map(\.process.pid), [1, 10, 11])
    }

    func testEmptyInputProducesEmptyForest() {
        XCTAssertTrue(ProcessTree.build(from: []).isEmpty)
    }
}
