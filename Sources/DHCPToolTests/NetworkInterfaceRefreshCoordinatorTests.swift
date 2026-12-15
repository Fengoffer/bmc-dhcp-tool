import DHCPToolAppCore

let networkInterfaceRefreshCoordinatorTests: [TestCase] = [
    TestCase(name: "NetworkInterfaceRefreshCoordinatorTests.coalescesNetworkChangesAndRefreshesBothViewModels") {
        let recorder = RefreshRecorder()
        let coordinator = await MainActor.run {
            NetworkInterfaceRefreshCoordinator(debounceNanoseconds: 20_000_000) {
                await recorder.append("dhcp")
            } refreshDiscovery: {
                await recorder.append("discovery")
            }
        }

        await MainActor.run {
            coordinator.requestRefresh()
            coordinator.requestRefresh()
        }

        try await recorder.waitForCount(2)
        let events = await recorder.snapshot()
        try expectEqual(events, ["dhcp", "discovery"])
    }
]

private actor RefreshRecorder {
    private var events: [String] = []

    func append(_ event: String) {
        events.append(event)
    }

    func snapshot() -> [String] {
        events
    }

    func waitForCount(_ count: Int) async throws {
        for _ in 0..<50 {
            if events.count >= count {
                return
            }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        throw TestFailure.failed("Expected \(count) refresh events, got \(events.count)")
    }
}
