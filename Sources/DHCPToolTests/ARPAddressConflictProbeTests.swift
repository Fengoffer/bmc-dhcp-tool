import DHCPServerCore
import DHCPToolShared
import Foundation

let arpAddressConflictProbeTests: [TestCase] = [
    TestCase(name: "ARPAddressConflictProbeTests.commandReadsMoreThanOnePipeBuffer") {
        let source = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let body = Data(repeating: 65, count: 512 * 1024)
        try body.write(to: source, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: source) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/cat")
        process.arguments = [source.path]
        let result = try await ARPAddressConflictProbe.runNeighborCommand(process)
        try expectEqual(result.status, 0)
        try expect(result.output == body, "The command's output must be drained before it exits")
    },
    TestCase(name: "ARPAddressConflictProbeTests.failedLaunchDoesNotWaitForExit") {
        let process = Process()
        process.executableURL = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        do {
            _ = try await ARPAddressConflictProbe.runNeighborCommand(process)
            throw TestFailure.failed("A missing executable should throw")
        } catch is CocoaError {
            try expect(!process.isRunning, "A failed launch must leave no command running")
        }
    },
    TestCase(name: "ARPAddressConflictProbeTests.cancelledLookupStopsItsChildProcess") {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["3"]
        let task = Task { try await ARPAddressConflictProbe.runNeighborCommand(process) }
        defer { task.cancel() }
        for _ in 0..<200 where !process.isRunning { try await Task.sleep(nanoseconds: 5_000_000) }
        try expect(process.isRunning, "The local command did not start")
        task.cancel()
        do {
            _ = try await task.value
            throw TestFailure.failed("The cancelled command returned normally")
        } catch is CancellationError {}
        try expect(!process.isRunning && process.terminationReason == .uncaughtSignal,
                   "The command outlived its lookup")
    },
    TestCase(name: "ARPAddressConflictProbeTests.commandOutputAndExitCodeSurviveNormalCompletion") {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/echo")
        process.arguments = ["sample"]
        let result = try await ARPAddressConflictProbe.runNeighborCommand(process)
        try expectEqual(result.status, 0)
        try expectEqual(String(decoding: result.output, as: UTF8.self), "sample\n")
    },
    TestCase(name: "ARPAddressConflictProbeTests.neverDeletesPermanentMappings") {
        let recorder = ARPTriggerRecorder()
        let probe = ARPAddressConflictProbe(
            neighborTableReader: { _ in "? (192.168.8.50) at 3c:ec:ef:12:34:56 on en5 ifscope permanent [ethernet]" },
            probeTrigger: { recorder.record(address: $0, interfaceId: $1) }, sleeper: { _ in },
            neighborEntryRemover: { recorder.record(address: $0, interfaceId: $1) }
        )
        let result = try await probe.status(of: IPv4Address("192.168.8.50"), on: "en5", clientMAC: "3c:ec:ef:12:34:56")
        try expectEqual(result, .occupied)
        try expectEqual(recorder.count, 0)
    },
    TestCase(name: "ARPAddressConflictProbeTests.requiresFreshMatchingMACForReconnect") {
        let old = "? (192.168.8.50) at 3c:ec:ef:2:3:4 on en5 ifscope [ethernet]"
        for (fresh, expected) in [(old, DHCPAddressStatus.respondingClient), ("", .available),
                                  (old.replacingOccurrences(of: ":4 on", with: ":5 on"), .occupied)] {
            let snapshots = ARPSnapshotSequence([old, fresh])
            let recorder = ARPTriggerRecorder()
            let probe = ARPAddressConflictProbe(
                attempts: 1, neighborTableReader: { _ in snapshots.next() },
                probeTrigger: { _, _ in }, sleeper: { _ in },
                neighborEntryRemover: { recorder.record(address: $0, interfaceId: $1) }
            )
            let result = try await probe.status(of: IPv4Address("192.168.8.50"), on: "en5", clientMAC: "3C:EC:EF:02:03:04")
            try expectEqual(result, expected)
            try expectEqual(recorder.count, 1)
            try expectEqual(recorder.lastInterfaceId, "en5")
        }
    },
    TestCase(name: "ARPAddressConflictProbeTests.failedEvictionDoesNotProveAClientIsPresent") {
        let trigger = ARPTriggerRecorder()
        let probe = ARPAddressConflictProbe(
            attempts: 2,
            settleDelayNanoseconds: 0,
            neighborTableReader: { _ in
                "? (192.168.8.50) at 3c:ec:ef:12:34:56 on en5 ifscope [ethernet]"
            },
            probeTrigger: { address, interfaceId in
                trigger.record(address: address, interfaceId: interfaceId)
            },
            sleeper: { _ in },
            neighborEntryRemover: { address, interface in
                throw DHCPAddressConflictProbeError.neighborEntryRemovalFailed(address.description, interface, 1)
            }
        )

        let status = try await probe.status(
            of: try IPv4Address("192.168.8.50"),
            on: "en5", clientMAC: "3C:EC:EF:12:34:56"
        )

        try expectEqual(status, .cachedClient)
        let other = try await probe.status(
            of: try IPv4Address("192.168.8.50"), on: "en5", clientMAC: "3C:EC:EF:12:34:57"
        )
        try expectEqual(other, .unverifiedNeighbor)
        try expectEqual(trigger.count, 0)
    },
    TestCase(name: "ARPAddressConflictProbeTests.triggersBoundProbeAndDetectsNewNeighbor") {
        let snapshots = ARPSnapshotSequence([
            "? (192.168.8.50) at (incomplete) on en5 ifscope [ethernet]",
            "? (192.168.8.50) at 3c:ec:ef:12:34:56 on en5 ifscope [ethernet]"
        ])
        let trigger = ARPTriggerRecorder()
        let probe = ARPAddressConflictProbe(
            attempts: 2,
            settleDelayNanoseconds: 0,
            neighborTableReader: { _ in snapshots.next() },
            probeTrigger: { address, interfaceId in
                trigger.record(address: address, interfaceId: interfaceId)
            },
            sleeper: { _ in }, neighborEntryRemover: { _, _ in }
        )
        let address = try IPv4Address("192.168.8.50")

        let inUse = try await probe.isAddressInUse(address, on: "en5")

        try expect(inUse, "The ARP entry created by the active probe must be detected")
        try expectEqual(trigger.count, 1)
        try expectEqual(trigger.lastAddress, address)
        try expectEqual(trigger.lastInterfaceId, "en5")
    },
    TestCase(name: "ARPAddressConflictProbeTests.rejectsIncompleteAndOtherInterfaceEntries") {
        let output = """
        ? (192.168.8.50) at (incomplete) on en5 ifscope [ethernet]
        ? (192.168.8.50) at 3c:ec:ef:12:34:56 on en0 ifscope [ethernet]
        """
        let probe = ARPAddressConflictProbe(
            attempts: 1,
            settleDelayNanoseconds: 0,
            neighborTableReader: { _ in output },
            probeTrigger: { _, _ in },
            sleeper: { _ in }, neighborEntryRemover: { _, _ in }
        )

        let inUse = try await probe.isAddressInUse(
            try IPv4Address("192.168.8.50"),
            on: "en5"
        )

        try expect(!inUse, "Stale/incomplete or wrong-interface ARP entries must not block allocation")
    },
    TestCase(name: "ARPAddressConflictProbeTests.emptyInterfaceFailsInsteadOfReportingFree") {
        let probe = ARPAddressConflictProbe(
            attempts: 1,
            settleDelayNanoseconds: 0,
            neighborTableReader: { _ in "" },
            probeTrigger: { _, _ in },
            sleeper: { _ in }, neighborEntryRemover: { _, _ in }
        )
        var didThrow = false

        do {
            _ = try await probe.isAddressInUse(
                try IPv4Address("192.168.8.50"),
                on: ""
            )
        } catch {
            didThrow = true
        }

        try expect(didThrow, "An unresolved interface must be an indeterminate probe, not a free address")
    }
]

final class ARPSnapshotSequence: @unchecked Sendable {
    private let lock = NSLock()
    private let values: [String]
    private var index = 0

    init(_ values: [String]) {
        self.values = values
    }

    func next() -> String {
        lock.lock()
        defer { lock.unlock() }
        guard !values.isEmpty else { return "" }
        let value = values[min(index, values.count - 1)]
        index += 1
        return value
    }
}

private final class ARPTriggerRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var calls: [(IPv4Address, String)] = []

    func record(address: IPv4Address, interfaceId: String) {
        lock.lock()
        calls.append((address, interfaceId))
        lock.unlock()
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return calls.count
    }

    var lastAddress: IPv4Address? {
        lock.lock()
        defer { lock.unlock() }
        return calls.last?.0
    }

    var lastInterfaceId: String? {
        lock.lock()
        defer { lock.unlock() }
        return calls.last?.1
    }
}
