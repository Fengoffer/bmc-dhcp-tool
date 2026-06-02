import BMCDiscoveryCore
import DHCPToolShared
import Foundation

let discoveryResultStoreTests: [TestCase] = [
    TestCase(name: "DiscoveryResultStoreTests.mergesByIPAddressAndKeepsHighestConfidence") {
        var store = DiscoveryResultStore()
        let low = DiscoveryResult(
            ipAddress: try IPv4Address("192.168.1.100"),
            macAddress: nil,
            source: .tcpPort(80),
            confidence: .medium,
            lastSeenAt: Date(timeIntervalSince1970: 100),
            notes: "HTTP 响应"
        )
        let high = DiscoveryResult(
            ipAddress: try IPv4Address("192.168.1.100"),
            macAddress: "AA:BB:CC:DD:EE:FF",
            source: .passiveARP,
            confidence: .high,
            lastSeenAt: Date(timeIntervalSince1970: 120),
            notes: "被动 ARP"
        )

        store.upsert(low)
        store.upsert(high)

        try expectEqual(store.results.count, 1)
        try expectEqual(store.results[0].confidence, .high)
        try expectEqual(store.results[0].macAddress, "AA:BB:CC:DD:EE:FF")
    }
]
