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
                scan: { _, progress in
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
                scan: { _, _ in
                    await recorder.append("scan")
                    return []
                },
                aliasPlanner: { _ in [alias] },
                applyAliases: { aliases, interfaceId in
                    await recorder.append("apply:\(interfaceId):\(aliases[0].address.description)")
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
            "scan",
            "remove:en7:192.168.1.1"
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
                scan: { _, _ in
                    await recorder.append("scan")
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
        try expectEqual(events, ["apply", "scan"])
        try await MainActor.run {
            try expectEqual(viewModel.status, .completed)
            try expect(viewModel.message?.contains("sudo") == true, "Expected sudo guidance when alias setup fails")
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
                scan: { _, _ in
                    await recorder.append("scan")
                    while !Task.isCancelled {
                        try? await Task.sleep(nanoseconds: 10_000_000)
                    }
                    return []
                },
                aliasPlanner: { _ in [alias] },
                applyAliases: { aliases, interfaceId in
                    await recorder.append("apply:\(interfaceId):\(aliases[0].address.description)")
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
    }
]

private struct StubDiscoveryInterfaceProvider: NetworkInterfaceProviding {
    let interfaces: [NetworkInterface]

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
