import Foundation
import DHCPServerCore
import DHCPToolShared

let leaseAllocatorTests: [TestCase] = [
    TestCase(name: "LeaseAllocatorTests.assignsSequentialAddresses") {
        let config = DHCPConfig(
            interfaceId: "en5",
            serverAddress: try IPv4Address("192.168.8.1"),
            subnetMask: try IPv4Address("255.255.255.0"),
            poolStart: try IPv4Address("192.168.8.50"),
            poolEnd: try IPv4Address("192.168.8.52")
        )
        var allocator = LeaseAllocator(config: config, now: { Date(timeIntervalSince1970: 100) })

        let first = try allocator.lease(for: "AA:BB:CC:00:00:01", state: .acknowledged)
        let second = try allocator.lease(for: "AA:BB:CC:00:00:02", state: .acknowledged)

        try expectEqual(first.assignedAddress.description, "192.168.8.50")
        try expectEqual(second.assignedAddress.description, "192.168.8.51")
        try expectEqual(first.expiresAt, Date(timeIntervalSince1970: 3700))
    },
    TestCase(name: "LeaseAllocatorTests.reusesExistingLeaseForSameMac") {
        let config = DHCPConfig(
            interfaceId: "en5",
            serverAddress: try IPv4Address("192.168.8.1"),
            subnetMask: try IPv4Address("255.255.255.0"),
            poolStart: try IPv4Address("192.168.8.50"),
            poolEnd: try IPv4Address("192.168.8.52")
        )
        var allocator = LeaseAllocator(config: config, now: { Date(timeIntervalSince1970: 100) })

        let first = try allocator.lease(for: "AA:BB:CC:00:00:01", state: .offered)
        let second = try allocator.lease(for: "aa:bb:cc:00:00:01", state: .acknowledged)

        try expectEqual(first.assignedAddress, second.assignedAddress)
        try expectEqual(second.state, .acknowledged)
        try expectEqual(second.clientMacAddress, "AA:BB:CC:00:00:01")
    },
    TestCase(name: "LeaseAllocatorTests.throwsWhenPoolIsExhausted") {
        let config = DHCPConfig(
            interfaceId: "en5",
            serverAddress: try IPv4Address("192.168.8.1"),
            subnetMask: try IPv4Address("255.255.255.0"),
            poolStart: try IPv4Address("192.168.8.50"),
            poolEnd: try IPv4Address("192.168.8.50")
        )
        var allocator = LeaseAllocator(config: config)

        _ = try allocator.lease(for: "AA:BB:CC:00:00:01", state: .acknowledged)

        try expectThrows(LeaseAllocatorError.addressPoolExhausted) {
            _ = try allocator.lease(for: "AA:BB:CC:00:00:02", state: .acknowledged)
        }
    }
]

