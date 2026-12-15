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
    },
    TestCase(name: "DiscoveryResultStoreTests.unionsMacAndServiceHintForSameIP") {
        var store = DiscoveryResultStore()
        // ARP carries a MAC but no serviceHint; TCP carries a serviceHint but no
        // MAC. After merging, the single record must retain both.
        let arp = DiscoveryResult(
            ipAddress: try IPv4Address("192.168.1.50"),
            macAddress: "11:22:33:44:55:66",
            source: .passiveARP,
            confidence: .high,
            lastSeenAt: Date(timeIntervalSince1970: 100),
            notes: "被动 ARP",
            serviceHint: nil
        )
        let tcp = DiscoveryResult(
            ipAddress: try IPv4Address("192.168.1.50"),
            macAddress: nil,
            source: .tcpPort(443),
            confidence: .high,
            lastSeenAt: Date(timeIntervalSince1970: 120),
            notes: "HTTPS 响应",
            serviceHint: "Dell iDRAC"
        )

        store.upsert(arp)
        store.upsert(tcp)

        try expectEqual(store.results.count, 1)
        try expectEqual(store.results[0].macAddress, "11:22:33:44:55:66")
        try expectEqual(store.results[0].serviceHint, "Dell iDRAC")
    },
    TestCase(name: "DiscoveryResultStoreTests.newMacAtSameIPStartsFreshIdentity") {
        var store = DiscoveryResultStore()
        let oldDevice = DiscoveryResult(
            ipAddress: try IPv4Address("192.168.1.50"),
            macAddress: "11:22:33:44:55:66",
            source: .passiveARP,
            confidence: .high,
            lastSeenAt: Date(timeIntervalSince1970: 100),
            notes: "Old BMC",
            serviceHint: "Dell iDRAC"
        )
        let replacement = DiscoveryResult(
            ipAddress: try IPv4Address("192.168.1.50"),
            macAddress: "AA:BB:CC:DD:EE:FF",
            source: .passiveARP,
            confidence: .high,
            lastSeenAt: Date(timeIntervalSince1970: 200),
            notes: "New ARP identity",
            serviceHint: nil
        )

        store.upsert(oldDevice)
        store.upsert(replacement)

        try expectEqual(store.results[0].macAddress, "AA:BB:CC:DD:EE:FF")
        try expectEqual(store.results[0].serviceHint, nil)
        try expectEqual(store.results[0].notes, "New ARP identity")
    }
]
