import Foundation
import DHCPToolAppCore
import DHCPToolShared

let helperEventHandlingTests: [TestCase] = [
    TestCase(name: "HelperEventHandlingTests.legacyEventsRequireCurrentConnectionAndRunningStatus") {
        let first = UUID(), second = UUID()
        let receiver = HelperEventReceiver()
        var delivered: [HelperEvent] = []
        let running = try XPCPayloadCodec.encode(HelperEvent.statusChanged(.running))
        let clear = try XPCPayloadCodec.encode(HelperEvent.leasesClearedOnDisconnect)
        receiver.bind(first) { delivered.append($0) }
        receiver.receive(clear, from: first)
        receiver.receive(running, from: first)
        receiver.receive(clear, from: first)
        try expectEqual(delivered, [.statusChanged(.running), .leasesClearedOnDisconnect])
        delivered.removeAll()
        receiver.bind(second) { delivered.append($0) }
        receiver.receive(running, from: first)
        receiver.receive(clear, from: first)
        receiver.receive(clear, from: second)
        receiver.receive(running)
        receiver.receive(clear)
        try expectEqual(delivered, [])
        let packet = try XPCPayloadCodec.encode(HelperServiceEvent(requestID: second, event: .logEvent("ready")))
        receiver.receive(packet, from: first)
        receiver.receive(packet, from: second)
        receiver.receive(running, from: second)
        receiver.receive(clear, from: second)
        try expectEqual(delivered, [.logEvent("ready")])
    },
    TestCase(name: "HelperEventHandlingTests.encodedEventsRespectStartIdentityAndMACAckAcrossRestarts") {
        let oldID = UUID()
        let newID = UUID()
        let lease = DHCPLease(clientMacAddress: "3C:EC:EF:12:34:56", assignedAddress: try IPv4Address("192.168.8.50"),
                              assignedAt: Date(timeIntervalSince1970: 100), expiresAt: Date(timeIntervalSince1970: 400),
                              state: .acknowledged, clientIdentifier: "01:3C:EC:EF:12:34:56", acknowledgedByMAC: true)
        let config = DHCPConfig(interfaceId: "en5", serverAddress: try IPv4Address("192.168.8.1"),
                                subnetMask: try IPv4Address("255.255.255.0"), poolStart: lease.assignedAddress,
                                poolEnd: try IPv4Address("192.168.8.59"))
        let request = HelperStartRequest(config: config, retainedLeases: [lease], requestID: newID)
        let encoded = try XPCPayloadCodec.encode(request)
        try expectEqual(try XPCPayloadCodec.decode(HelperStartRequest.self, from: encoded), request)
        guard var legacy = try JSONSerialization.jsonObject(with: encoded) as? [String: Any],
              var prior = (legacy["retainedLeases"] as? [[String: Any]])?.first else {
            throw TestFailure.failed("Missing encoded lease")
        }
        legacy["supportsScopedEvents"] = nil
        prior["acknowledgedByMAC"] = nil
        legacy["retainedLeases"] = [prior]
        let decoded = try XPCPayloadCodec.decode(HelperStartRequest.self, from: JSONSerialization.data(withJSONObject: legacy))
        try expectEqual(decoded.supportsScopedEvents, nil)
        try expectEqual(decoded.retainedLeases.first?.acknowledgedByMAC, nil)
        let receiver = HelperEventReceiver()
        var delivered = [HelperEvent]()
        receiver.bind(newID) { delivered.append($0) }
        for event in [HelperEvent.leaseAssigned(lease), .leaseReleased(lease), .leasesClearedOnDisconnect, .statusChanged(.error("old"))] {
            receiver.receive(try XPCPayloadCodec.encode(HelperServiceEvent(requestID: oldID, event: event)))
        }
        receiver.receive(try XPCPayloadCodec.encode(HelperServiceEvent(requestID: newID, event: .leaseAssigned(lease))))
        receiver.receive(try XPCPayloadCodec.encode(HelperEvent.logEvent("legacy")))
        try expectEqual(delivered, [.leaseAssigned(lease), .logEvent("legacy")])
    },
    TestCase(name: "HelperEventHandlingTests.leaseEventAddsLeaseToViewModel") {
        let viewModel = await MainActor.run {
            AppViewModel(
                interfaceProvider: EmptyInterfaceProvider(),
                helperClient: LocalDevelopmentHelperClient()
            )
        }
        let lease = DHCPLease(
            clientMacAddress: "3C:EC:EF:12:34:56",
            assignedAddress: try IPv4Address("192.168.8.50"),
            assignedAt: Date(),
            expiresAt: Date().addingTimeInterval(3600),
            state: .acknowledged
        )

        await MainActor.run {
            viewModel.handle(event: .leaseAssigned(lease))
        }

        try await MainActor.run {
            try expectEqual(viewModel.leases, [lease])
        }
    },
    TestCase(name: "HelperEventHandlingTests.releaseEventRemovesActiveLease") {
        let viewModel = await MainActor.run {
            AppViewModel(
                interfaceProvider: EmptyInterfaceProvider(),
                helperClient: LocalDevelopmentHelperClient()
            )
        }
        let lease = DHCPLease(
            clientMacAddress: "3C:EC:EF:12:34:56",
            assignedAddress: try IPv4Address("192.168.8.50"),
            assignedAt: Date(),
            expiresAt: Date().addingTimeInterval(3600),
            state: .acknowledged
        )

        await MainActor.run {
            viewModel.handle(event: .leaseAssigned(lease))
            viewModel.handle(event: .leaseReleased(lease))
        }

        try await MainActor.run {
            try expectEqual(viewModel.leases, [])
            try expect(
                viewModel.logs.contains { $0.contains("已从活动租约中移除") },
                "Release events should explain that the lease is no longer retained"
            )
        }
    }
]

private struct EmptyInterfaceProvider: NetworkInterfaceProviding {
    func wiredIPv4Interfaces() throws -> [NetworkInterface] {
        []
    }
}
