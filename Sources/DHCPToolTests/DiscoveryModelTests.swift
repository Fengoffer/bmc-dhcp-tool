import BMCDiscoveryCore
import DHCPToolShared
import Foundation

let discoveryModelTests: [TestCase] = [
    TestCase(name: "DiscoveryResultTests.highConfidenceBeatsMediumConfidence") {
        try expect(DiscoveryConfidence.high > DiscoveryConfidence.medium, "High confidence should sort above medium")
    },
    TestCase(name: "DiscoveryResultTests.resultUsesIPAddressAsIdentity") {
        let result = DiscoveryResult(
            ipAddress: try IPv4Address("192.168.1.100"),
            macAddress: "AA:BB:CC:DD:EE:FF",
            source: .tcpPort(443),
            confidence: .medium,
            lastSeenAt: Date(timeIntervalSince1970: 100),
            notes: "HTTPS 响应"
        )

        try expectEqual(result.id, "192.168.1.100")
        try expectEqual(result.source.displayName, "HTTPS 响应")
    }
]
