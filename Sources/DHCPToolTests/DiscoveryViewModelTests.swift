import BMCDiscoveryCore
import DHCPToolAppCore
import DHCPToolShared
import Foundation

let discoveryViewModelTests: [TestCase] = [
    TestCase(name: "DiscoveryViewModelTests.scanPublishesResults") {
        let interface = NetworkInterface(
            id: "en7",
            displayName: "USB LAN",
            ipv4Address: try IPv4Address("10.10.10.100"),
            subnetMask: try IPv4Address("255.255.255.0"),
            isWired: true,
            isActive: true
        )
        let result = DiscoveryResult(
            ipAddress: try IPv4Address("192.168.1.100"),
            macAddress: nil,
            source: .tcpPort(443),
            confidence: .medium,
            lastSeenAt: Date(timeIntervalSince1970: 100),
            notes: "HTTPS 响应"
        )
        let viewModel = await MainActor.run {
            DiscoveryViewModel(
                interfaceProvider: StubDiscoveryInterfaceProvider(interfaces: [interface]),
                scan: { _, _, progress, _ in
                    progress("192.168.1.0/24")
                    return [result]
                },
                aliasPlanner: { _ in [] }
            )
        }

        try await viewModel.refreshInterfaces()
        await viewModel.startDiscovery()

        try await MainActor.run {
            try expectEqual(viewModel.results.count, 1)
            try expectEqual(viewModel.results[0].ipAddress.description, "192.168.1.100")
            try expectEqual(viewModel.status, .completed)
        }
    },
    TestCase(name: "DiscoveryViewModelTests.appliesAndRemovesTemporaryAliasesAroundScan") {
        let interface = try makeDiscoveryInterface()
        let recorder = DiscoveryEventRecorder()
        let alias = DiscoveryInterfaceAlias(
            address: try IPv4Address("192.168.1.1"),
            subnetMask: try IPv4Address("255.255.255.0")
        )
        let viewModel = await MainActor.run {
            DiscoveryViewModel(
                interfaceProvider: StubDiscoveryInterfaceProvider(interfaces: [interface]),
                scan: { targets, _, _, _ in
                    let containsAlias = targets.contains { $0.address == alias.address }
                    await recorder.append("scanContainsAlias:\(containsAlias)")
                    return []
                },
                aliasPlanner: { _ in [alias] },
                applyAliases: { aliases, interfaceId in
                    await recorder.append("apply:\(interfaceId):\(aliases[0].address.description)")
                    return aliases
                },
                removeAliases: { aliases, interfaceId in
                    await recorder.append("remove:\(interfaceId):\(aliases[0].address.description)")
                }
            )
        }

        try await viewModel.refreshInterfaces()
        await viewModel.startDiscovery()

        let events = await recorder.snapshot()
        try expectEqual(events, [
            "apply:en7:192.168.1.1",
            "scanContainsAlias:false",
            "remove:en7:192.168.1.1"
        ])
    },
    TestCase(name: "DiscoveryViewModelTests.partialAliasApplyExcludesAndCleansUpOnlyAppliedAliases") {
        let interface = try makeDiscoveryInterface()
        let recorder = DiscoveryEventRecorder()
        let occupiedAlias = DiscoveryInterfaceAlias(
            address: try IPv4Address("192.168.1.254"),
            subnetMask: try IPv4Address("255.255.255.0")
        )
        let appliedAlias = DiscoveryInterfaceAlias(
            address: try IPv4Address("10.10.10.254"),
            subnetMask: try IPv4Address("255.255.255.0")
        )
        let viewModel = await MainActor.run {
            DiscoveryViewModel(
                interfaceProvider: StubDiscoveryInterfaceProvider(interfaces: [interface]),
                scan: { targets, _, _, _ in
                    let containsOccupied = targets.contains { $0.address == occupiedAlias.address }
                    let containsApplied = targets.contains { $0.address == appliedAlias.address }
                    await recorder.append("scan:occupied=\(containsOccupied):applied=\(containsApplied)")
                    return []
                },
                passivePacketStream: { _, _ in AsyncStream { $0.finish() } },
                aliasPlanner: { _ in [occupiedAlias, appliedAlias] },
                applyAliases: { aliases, interfaceId in
                    await recorder.append(
                        "apply:\(interfaceId):\(aliases.map(\.address.description).joined(separator: ","))"
                    )
                    return [appliedAlias]
                },
                removeAliases: { aliases, interfaceId in
                    await recorder.append(
                        "remove:\(interfaceId):\(aliases.map(\.address.description).joined(separator: ","))"
                    )
                }
            )
        }

        try await viewModel.refreshInterfaces()
        await viewModel.startDiscovery()

        try await expectEqual(recorder.snapshot(), [
            "apply:en7:192.168.1.254,10.10.10.254",
            "scan:occupied=true:applied=false",
            "remove:en7:10.10.10.254"
        ])
    },
    TestCase(name: "DiscoveryViewModelTests.continuesScanningWhenAliasApplyFails") {
        let interface = try makeDiscoveryInterface()
        let recorder = DiscoveryEventRecorder()
        let alias = DiscoveryInterfaceAlias(
            address: try IPv4Address("192.168.1.1"),
            subnetMask: try IPv4Address("255.255.255.0")
        )
        let viewModel = await MainActor.run {
            DiscoveryViewModel(
                interfaceProvider: StubDiscoveryInterfaceProvider(interfaces: [interface]),
                scan: { targets, _, _, _ in
                    let containsAlias = targets.contains { $0.address == alias.address }
                    await recorder.append("scanContainsAlias:\(containsAlias)")
                    return []
                },
                aliasPlanner: { _ in [alias] },
                applyAliases: { _, _ in
                    await recorder.append("apply")
                    throw DiscoveryViewModelTestError.aliasDenied
                },
                removeAliases: { _, _ in
                    await recorder.append("remove")
                }
            )
        }

        try await viewModel.refreshInterfaces()
        await viewModel.startDiscovery()

        let events = await recorder.snapshot()
        try expectEqual(events, ["apply", "scanContainsAlias:true"])
        try await MainActor.run {
            try expectEqual(viewModel.status, .completed)
            try expect(viewModel.message?.contains("sudo") == true, "Expected sudo guidance when alias setup fails")
        }
    },
    TestCase(name: "DiscoveryViewModelTests.refreshReplacesStaleSelectionWhenCableChanges") {
        let original = NetworkInterface(
            id: "en5@192.168.8.1",
            systemInterfaceId: "en5",
            displayName: "Old USB LAN",
            ipv4Address: try IPv4Address("192.168.8.1"),
            subnetMask: try IPv4Address("255.255.255.0"),
            isWired: true,
            isActive: true
        )
        let replacement = NetworkInterface(
            id: "en7@10.10.10.100",
            systemInterfaceId: "en7",
            displayName: "AX88179A",
            ipv4Address: try IPv4Address("10.10.10.100"),
            subnetMask: try IPv4Address("255.255.255.0"),
            isWired: true,
            isActive: true
        )
        let provider = MutableDiscoveryInterfaceProvider(interfaces: [original])
        let viewModel = await MainActor.run {
            DiscoveryViewModel(interfaceProvider: provider)
        }

        try await viewModel.refreshInterfaces()
        await MainActor.run {
            provider.interfaces = [replacement]
        }
        try await viewModel.refreshInterfaces()

        try await MainActor.run {
            try expectEqual(viewModel.selectedInterface?.id, "en7@10.10.10.100")
            try expectEqual(viewModel.selectedInterface?.systemInterfaceId, "en7")
        }
    },
    TestCase(name: "DiscoveryViewModelTests.stopDiscoveryRemovesTemporaryAliases") {
        let interface = try makeDiscoveryInterface()
        let recorder = DiscoveryEventRecorder()
        let alias = DiscoveryInterfaceAlias(
            address: try IPv4Address("192.168.1.1"),
            subnetMask: try IPv4Address("255.255.255.0")
        )
        let viewModel = await MainActor.run {
            DiscoveryViewModel(
                interfaceProvider: StubDiscoveryInterfaceProvider(interfaces: [interface]),
                scan: { _, _, _, _ in
                    await recorder.append("scan")
                    while !Task.isCancelled {
                        try? await Task.sleep(nanoseconds: 10_000_000)
                    }
                    return []
                },
                aliasPlanner: { _ in [alias] },
                applyAliases: { aliases, interfaceId in
                    await recorder.append("apply:\(interfaceId):\(aliases[0].address.description)")
                    return aliases
                },
                removeAliases: { aliases, interfaceId in
                    await recorder.append("remove:\(interfaceId):\(aliases[0].address.description)")
                }
            )
        }

        try await viewModel.refreshInterfaces()
        let discoveryTask = Task {
            await viewModel.startDiscovery()
        }
        await recorder.waitFor("scan")
        await viewModel.stopDiscovery()
        await recorder.waitFor("remove:en7:192.168.1.1")
        await discoveryTask.value

        let events = await recorder.snapshot()
        try expectEqual(events.filter { $0 == "remove:en7:192.168.1.1" }.count, 1)
        try await MainActor.run {
            try expectEqual(viewModel.status, .stopped)
        }
    },
    TestCase(name: "DiscoveryViewModelTests.restartWaitsForInFlightAliasSetupToCleanUp") {
        let interface = try makeDiscoveryInterface()
        let recorder = DiscoveryEventRecorder()
        let firstApplyGate = DiscoveryScanGate()
        let applyCounter = DiscoveryCallCounter()
        let alias = DiscoveryInterfaceAlias(
            address: try IPv4Address("192.168.1.254"),
            subnetMask: try IPv4Address("255.255.255.0")
        )
        let viewModel = await MainActor.run {
            DiscoveryViewModel(
                interfaceProvider: StubDiscoveryInterfaceProvider(interfaces: [interface]),
                scan: { _, _, _, _ in [] },
                passivePacketStream: { _, _ in AsyncStream { $0.finish() } },
                aliasPlanner: { _ in [alias] },
                applyAliases: { aliases, _ in
                    let call = await applyCounter.next()
                    await recorder.append("apply-start-\(call)")
                    if call == 1 {
                        await firstApplyGate.wait()
                    }
                    await recorder.append("apply-end-\(call)")
                    return aliases
                },
                removeAliases: { _, _ in
                    await recorder.append("remove")
                }
            )
        }

        try await viewModel.refreshInterfaces()
        let firstRun = Task { await viewModel.startDiscovery() }
        await recorder.waitFor("apply-start-1")
        let secondRun = Task { await viewModel.startDiscovery() }
        try await Task.sleep(nanoseconds: 50_000_000)
        await firstApplyGate.release()
        await firstRun.value
        await secondRun.value

        let events = await recorder.snapshot()
        guard let firstApplyEnd = events.firstIndex(of: "apply-end-1"),
              let secondApplyStart = events.firstIndex(of: "apply-start-2") else {
            throw TestFailure.failed("Both discovery runs should attempt alias setup: \(events)")
        }
        try expect(
            firstApplyEnd < secondApplyStart,
            "A replacement scan must not apply aliases until the cancelled scan has finished setup and cleanup: \(events)"
        )
    },
    TestCase(name: "DiscoveryViewModelTests.onlyNewestRestartContinuesAfterQuiescing") {
        let interface = try makeDiscoveryInterface()
        let recorder = DiscoveryEventRecorder()
        let firstApplyGate = DiscoveryScanGate()
        let applyCounter = DiscoveryCallCounter()
        let alias = DiscoveryInterfaceAlias(
            address: try IPv4Address("192.168.1.253"),
            subnetMask: try IPv4Address("255.255.255.0")
        )
        let viewModel = await MainActor.run {
            DiscoveryViewModel(
                interfaceProvider: StubDiscoveryInterfaceProvider(interfaces: [interface]),
                scan: { _, _, _, _ in [] },
                passivePacketStream: { _, _ in AsyncStream { $0.finish() } },
                aliasPlanner: { _ in [alias] },
                applyAliases: { aliases, _ in
                    let call = await applyCounter.next()
                    await recorder.append("apply-start-\(call)")
                    if call == 1 {
                        await firstApplyGate.wait()
                    }
                    await recorder.append("apply-end-\(call)")
                    return aliases
                },
                removeAliases: { _, _ in
                    await recorder.append("remove")
                }
            )
        }

        try await viewModel.refreshInterfaces()
        let firstRun = Task { await viewModel.startDiscovery() }
        await recorder.waitFor("apply-start-1")
        let supersededRestart = Task { await viewModel.startDiscovery() }
        let newestRestart = Task { await viewModel.startDiscovery() }
        try await Task.sleep(nanoseconds: 50_000_000)
        await firstApplyGate.release()
        await firstRun.value
        await supersededRestart.value
        await newestRestart.value

        let events = await recorder.snapshot()
        guard let firstApplyEnd = events.firstIndex(of: "apply-end-1"),
              let newestApplyStart = events.firstIndex(of: "apply-start-2") else {
            throw TestFailure.failed("The original and newest runs should both reach alias setup: \(events)")
        }
        try expect(
            firstApplyEnd < newestApplyStart,
            "Even the newest restart must wait for the original alias setup to quiesce: \(events)"
        )
        try expect(
            !events.contains("apply-start-3"),
            "A restart superseded while awaiting cleanup must not launch another alias-owning scan: \(events)"
        )
    },
    TestCase(name: "DiscoveryViewModelTests.restartAfterStopWaitsForInFlightAliasSetup") {
        let interface = try makeDiscoveryInterface()
        let recorder = DiscoveryEventRecorder()
        let firstApplyGate = DiscoveryScanGate()
        let applyCounter = DiscoveryCallCounter()
        let alias = DiscoveryInterfaceAlias(
            address: try IPv4Address("192.168.1.252"),
            subnetMask: try IPv4Address("255.255.255.0")
        )
        let viewModel = await MainActor.run {
            DiscoveryViewModel(
                interfaceProvider: StubDiscoveryInterfaceProvider(interfaces: [interface]),
                scan: { _, _, _, _ in [] },
                passivePacketStream: { _, _ in AsyncStream { $0.finish() } },
                aliasPlanner: { _ in [alias] },
                applyAliases: { aliases, _ in
                    let call = await applyCounter.next()
                    await recorder.append("apply-start-\(call)")
                    if call == 1 {
                        await firstApplyGate.wait()
                    }
                    await recorder.append("apply-end-\(call)")
                    return aliases
                },
                removeAliases: { _, _ in
                    await recorder.append("remove")
                }
            )
        }

        try await viewModel.refreshInterfaces()
        let firstRun = Task { await viewModel.startDiscovery() }
        await recorder.waitFor("apply-start-1")
        await viewModel.stopDiscovery()
        let restartedRun = Task { await viewModel.startDiscovery() }
        try await Task.sleep(nanoseconds: 50_000_000)
        await firstApplyGate.release()
        await firstRun.value
        await restartedRun.value

        let events = await recorder.snapshot()
        guard let firstApplyEnd = events.firstIndex(of: "apply-end-1"),
              let restartedApplyStart = events.firstIndex(of: "apply-start-2") else {
            throw TestFailure.failed("Both runs should reach alias setup: \(events)")
        }
        try expect(
            firstApplyEnd < restartedApplyStart,
            "Restarting after Stop must wait for the cancelled alias setup to quiesce: \(events)"
        )
    },
    TestCase(name: "DiscoveryViewModelTests.passiveModePublishesArpResultsWithoutAliases") {
        let interface = try makeDiscoveryInterface()
        let recorder = DiscoveryEventRecorder()
        let result = DiscoveryResult(
            ipAddress: try IPv4Address("192.168.1.20"),
            macAddress: "3C:EC:EF:12:34:56",
            source: .passiveARP,
            confidence: .high,
            lastSeenAt: Date(timeIntervalSince1970: 100),
            notes: "ARP 缓存：en7"
        )
        let viewModel = await MainActor.run {
            DiscoveryViewModel(
                interfaceProvider: StubDiscoveryInterfaceProvider(interfaces: [interface]),
                passiveSnapshot: { interfaceId in
                    await recorder.append("passive:\(interfaceId)")
                    return [result]
                },
                aliasPlanner: { _ in
                    [DiscoveryInterfaceAlias(
                        address: try! IPv4Address("192.168.1.1"),
                        subnetMask: try! IPv4Address("255.255.255.0")
                    )]
                },
                applyAliases: { _, _ in
                    await recorder.append("apply")
                    return []
                },
                removeAliases: { _, _ in
                    await recorder.append("remove")
                }
            )
        }

        try await viewModel.refreshInterfaces()
        await MainActor.run {
            viewModel.discoveryMode = .passive
        }
        let discoveryTask = Task {
            await viewModel.startDiscovery()
        }
        await recorder.waitFor("passive:en7")
        try await waitForDiscoveryResultCount(1, in: viewModel)
        await viewModel.stopDiscovery()
        await discoveryTask.value

        let events = await recorder.snapshot()
        try expect(events.contains("apply") == false, "Passive mode should not apply temporary aliases")
        try await MainActor.run {
            try expectEqual(viewModel.results.count, 1)
            try expectEqual(viewModel.results[0].ipAddress.description, "192.168.1.20")
            try expectEqual(viewModel.progressText, "已停止")
        }
    },
    TestCase(name: "DiscoveryViewModelTests.passiveModePublishesPacketStreamResults") {
        let interface = try makeDiscoveryInterface()
        let recorder = DiscoveryEventRecorder()
        let packetResult = DiscoveryResult(
            ipAddress: try IPv4Address("10.10.10.50"),
            macAddress: nil,
            source: .passiveTraffic,
            confidence: .medium,
            lastSeenAt: Date(timeIntervalSince1970: 100),
            notes: "底层监听 IPv4：en7"
        )
        let viewModel = await MainActor.run {
            DiscoveryViewModel(
                interfaceProvider: StubDiscoveryInterfaceProvider(interfaces: [interface]),
                passiveSnapshot: { _ in [] },
                passivePacketStream: { interfaceId, _ in
                    AsyncStream { continuation in
                        Task {
                            await recorder.append("packet:\(interfaceId)")
                            continuation.yield(packetResult)
                        }
                    }
                },
                aliasPlanner: { _ in [] }
            )
        }

        try await viewModel.refreshInterfaces()
        await MainActor.run {
            viewModel.discoveryMode = .passive
        }
        let discoveryTask = Task {
            await viewModel.startDiscovery()
        }
        await recorder.waitFor("packet:en7")
        try await waitForDiscoveryResultCount(1, in: viewModel)
        await viewModel.stopDiscovery()
        await discoveryTask.value

        try await MainActor.run {
            try expectEqual(viewModel.results[0].ipAddress.description, "10.10.10.50")
            try expectEqual(viewModel.results[0].source, .passiveTraffic)
        }
    },
    TestCase(name: "DiscoveryViewModelTests.activeModePublishesCandidatesBeforeScanCompletes") {
        let interface = try makeDiscoveryInterface()
        let recorder = DiscoveryEventRecorder()
        let gate = DiscoveryScanGate()
        let candidate = DiscoveryResult(
            ipAddress: try IPv4Address("192.168.1.20"),
            macAddress: nil,
            source: .tcpPort(443),
            confidence: .medium,
            lastSeenAt: Date(timeIntervalSince1970: 100),
            notes: "HTTPS 响应"
        )
        let viewModel = await MainActor.run {
            DiscoveryViewModel(
                interfaceProvider: StubDiscoveryInterfaceProvider(interfaces: [interface]),
                scan: { _, _, _, publish in
                    publish(candidate)
                    await recorder.append("candidate-published")
                    await gate.wait()
                    return [candidate]
                },
                aliasPlanner: { _ in [] }
            )
        }

        try await viewModel.refreshInterfaces()
        let discoveryTask = Task {
            await viewModel.startDiscovery()
        }
        await recorder.waitFor("candidate-published")
        try await waitForDiscoveryResultCount(1, in: viewModel)

        try await MainActor.run {
            try expect(viewModel.status != .completed, "Candidate should be visible before the scan finishes")
        }
        await gate.release()
        await discoveryTask.value
    },
    TestCase(name: "DiscoveryViewModelTests.activeModePublishesArpEvidenceWhileScanning") {
        let interface = try makeDiscoveryInterface()
        let recorder = DiscoveryEventRecorder()
        let gate = DiscoveryScanGate()
        let arpCandidate = DiscoveryResult(
            ipAddress: try IPv4Address("192.168.1.30"),
            macAddress: "3C:EC:EF:12:34:56",
            source: .passiveARP,
            confidence: .high,
            lastSeenAt: Date(timeIntervalSince1970: 100),
            notes: "ARP Reply"
        )
        let viewModel = await MainActor.run {
            DiscoveryViewModel(
                interfaceProvider: StubDiscoveryInterfaceProvider(interfaces: [interface]),
                scan: { _, _, _, _ in
                    await recorder.append("scan-started")
                    await gate.wait()
                    return []
                },
                passivePacketStream: { _, _ in
                    AsyncStream { continuation in
                        continuation.yield(arpCandidate)
                    }
                },
                aliasPlanner: { _ in [] }
            )
        }

        try await viewModel.refreshInterfaces()
        let discoveryTask = Task {
            await viewModel.startDiscovery()
        }
        await recorder.waitFor("scan-started")
        try await waitForDiscoveryResultCount(1, in: viewModel)

        try await MainActor.run {
            try expectEqual(viewModel.results[0].macAddress, "3C:EC:EF:12:34:56")
            try expectEqual(viewModel.results[0].source, .passiveARP)
            try expect(viewModel.status != .completed, "ARP evidence should appear while active probing is still running")
        }
        await gate.release()
        await discoveryTask.value
    },
    TestCase(name: "DiscoveryViewModelTests.activeScanPrioritizesSelectedInterfaceSubnet") {
        let interface = try makeDiscoveryInterface()
        let recorder = DiscoveryEventRecorder()
        let viewModel = await MainActor.run {
            DiscoveryViewModel(
                interfaceProvider: StubDiscoveryInterfaceProvider(interfaces: [interface]),
                scan: { targets, _, _, _ in
                    await recorder.append("first:\(targets.first?.address.description ?? "none")")
                    return []
                },
                passivePacketStream: { _, _ in AsyncStream { $0.finish() } },
                aliasPlanner: { _ in [] }
            )
        }

        try await viewModel.refreshInterfaces()
        await viewModel.startDiscovery()

        let events = await recorder.snapshot()
        try expect(events.contains("first:10.10.10.1"), "The selected 10.10.10.0/24 network must be scanned first")
    }
]

private struct StubDiscoveryInterfaceProvider: NetworkInterfaceProviding {
    let interfaces: [NetworkInterface]

    func wiredIPv4Interfaces() throws -> [NetworkInterface] {
        interfaces
    }
}

private final class MutableDiscoveryInterfaceProvider: NetworkInterfaceProviding, @unchecked Sendable {
    var interfaces: [NetworkInterface]

    init(interfaces: [NetworkInterface]) {
        self.interfaces = interfaces
    }

    func wiredIPv4Interfaces() throws -> [NetworkInterface] {
        interfaces
    }
}

private enum DiscoveryViewModelTestError: Error {
    case aliasDenied
}

private func makeDiscoveryInterface() throws -> NetworkInterface {
    NetworkInterface(
        id: "en7",
        displayName: "USB LAN",
        ipv4Address: try IPv4Address("10.10.10.100"),
        subnetMask: try IPv4Address("255.255.255.0"),
        isWired: true,
        isActive: true
    )
}

private func waitForDiscoveryResultCount(_ expectedCount: Int, in viewModel: DiscoveryViewModel) async throws {
    for _ in 0..<50 {
        let count = await MainActor.run {
            viewModel.results.count
        }
        if count == expectedCount {
            return
        }
        try await Task.sleep(nanoseconds: 10_000_000)
    }
    let count = await MainActor.run {
        viewModel.results.count
    }
    throw TestFailure.failed("Expected \(expectedCount) discovery results, got \(count)")
}

private actor DiscoveryEventRecorder {
    private var recordedEvents: [String] = []
    private var waiters: [(event: String, continuation: CheckedContinuation<Void, Never>)] = []

    func append(_ event: String) {
        recordedEvents.append(event)
        let matchingWaiters = waiters.filter { $0.event == event }
        waiters.removeAll { $0.event == event }
        for waiter in matchingWaiters {
            waiter.continuation.resume()
        }
    }

    func snapshot() -> [String] {
        recordedEvents
    }

    func waitFor(_ event: String) async {
        if recordedEvents.contains(event) {
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append((event: event, continuation: continuation))
        }
    }
}

private actor DiscoveryScanGate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var isReleased = false

    func wait() async {
        if isReleased { return }
        await withCheckedContinuation { continuation in
            self.continuation = continuation
        }
    }

    func release() {
        isReleased = true
        continuation?.resume()
        continuation = nil
    }
}

private actor DiscoveryCallCounter {
    private var value = 0

    func next() -> Int {
        value += 1
        return value
    }
}
