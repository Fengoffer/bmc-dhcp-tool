import Foundation
import DHCPServerCore
import DHCPToolShared

let leaseAllocatorTests: [TestCase] = [
    TestCase(name: "LeaseAllocatorTests.optionalIdentifierRequiresOneUnambiguousBinding") {
        let config = DHCPConfig(interfaceId: "en5", serverAddress: try IPv4Address("192.168.8.1"),
                                subnetMask: try IPv4Address("255.255.255.0"), poolStart: try IPv4Address("192.168.8.50"),
                                poolEnd: try IPv4Address("192.168.8.59"))
        var allocator = LeaseAllocator(config: config)
        let mac = "AA:BB:CC:00:00:01"
        let first = try allocator.lease(for: mac, state: .offered, clientIdentifier: "01:00:01")
        let ack = try allocator.lease(for: mac, requestedAddress: first.assignedAddress, state: .acknowledged)
        try expectEqual(ack.clientIdentifier, first.clientIdentifier)
        try expectEqual(allocator.release(macAddress: mac, clientIdentifier: "01:00:02"), nil)
        try expectEqual(allocator.decline(macAddress: mac, address: ack.assignedAddress), nil)
        try expectEqual(allocator.leases, [ack])
        let second = try allocator.lease(for: mac, state: .acknowledged, clientIdentifier: "01:00:02")
        try expectEqual(allocator.activeLease(for: mac), nil)
        try expectThrows(LeaseAllocatorError.requestedAddressUnavailable) {
            _ = try allocator.lease(for: mac, requestedAddress: first.assignedAddress, state: .acknowledged)
        }
        try expectEqual(allocator.leases, [ack, second])
    },
    TestCase(name: "LeaseAllocatorTests.expiredClientCannotQuarantineTheNextOwnersAddress") {
        let config = DHCPConfig(interfaceId: "en5", serverAddress: try IPv4Address("192.168.8.1"),
                                subnetMask: try IPv4Address("255.255.255.0"), poolStart: try IPv4Address("192.168.8.50"),
                                poolEnd: try IPv4Address("192.168.8.51"), leaseDurationSeconds: 300)
        let clock = MutableClock(Date(timeIntervalSince1970: 100))
        var allocator = LeaseAllocator(config: config, now: { clock.now })
        let a = try allocator.lease(for: "3C:EC:EF:12:34:01", state: .acknowledged)
        clock.now = a.expiresAt
        let b = try allocator.lease(for: "3C:EC:EF:12:34:02", state: .acknowledged)
        try expectEqual(b.assignedAddress, a.assignedAddress)
        try expectEqual(allocator.decline(macAddress: a.clientMacAddress, address: a.assignedAddress), nil)
        try expectEqual(allocator.leases, [b])
        try expectEqual(allocator.quarantine(address: b.assignedAddress), b)
    },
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
    TestCase(name: "LeaseAllocatorTests.seedsUnexpiredLeaseForStableBinding") {
        let config = DHCPConfig(
            interfaceId: "en5",
            serverAddress: try IPv4Address("192.168.8.1"),
            subnetMask: try IPv4Address("255.255.255.0"),
            poolStart: try IPv4Address("192.168.8.50"),
            poolEnd: try IPv4Address("192.168.8.60")
        )
        let clock = MutableClock(Date(timeIntervalSince1970: 100))
        let retained = DHCPLease(
            clientMacAddress: "aa:bb:cc:00:00:01",
            assignedAddress: try IPv4Address("192.168.8.55"),
            assignedAt: Date(timeIntervalSince1970: 50),
            expiresAt: Date(timeIntervalSince1970: 900),
            state: .acknowledged
        )
        var allocator = LeaseAllocator(config: config, retainedLeases: [retained], now: { clock.now })

        let refreshed = try allocator.lease(for: "AA:BB:CC:00:00:01", state: .acknowledged)
        let next = try allocator.lease(for: "AA:BB:CC:00:00:02", state: .acknowledged)

        try expectEqual(refreshed.assignedAddress.description, "192.168.8.55")
        try expectEqual(next.assignedAddress.description, "192.168.8.50")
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
    },
    TestCase(name: "LeaseAllocatorTests.reclaimsExpiredLeaseWhenPoolIsFull") {
        let config = DHCPConfig(
            interfaceId: "en5",
            serverAddress: try IPv4Address("192.168.8.1"),
            subnetMask: try IPv4Address("255.255.255.0"),
            poolStart: try IPv4Address("192.168.8.50"),
            poolEnd: try IPv4Address("192.168.8.50"),
            leaseDurationSeconds: 60
        )
        let clock = MutableClock(Date(timeIntervalSince1970: 100))
        var allocator = LeaseAllocator(config: config, now: { clock.now })

        let first = try allocator.lease(for: "AA:BB:CC:00:00:01", state: .acknowledged)
        try expectEqual(first.assignedAddress.description, "192.168.8.50")

        // Move past the lease expiry; the single address should be reclaimable.
        clock.now = Date(timeIntervalSince1970: 100 + 61)
        let second = try allocator.lease(for: "AA:BB:CC:00:00:02", state: .acknowledged)
        try expectEqual(second.assignedAddress.description, "192.168.8.50")
    },
    TestCase(name: "LeaseAllocatorTests.skipsServerAddressInsidePool") {
        let config = DHCPConfig(
            interfaceId: "en5",
            serverAddress: try IPv4Address("192.168.8.50"),
            subnetMask: try IPv4Address("255.255.255.0"),
            poolStart: try IPv4Address("192.168.8.50"),
            poolEnd: try IPv4Address("192.168.8.52")
        )
        var allocator = LeaseAllocator(config: config, now: { Date(timeIntervalSince1970: 100) })

        let first = try allocator.lease(for: "AA:BB:CC:00:00:01", state: .acknowledged)
        // 192.168.8.50 is the server address and must be skipped.
        try expectEqual(first.assignedAddress.description, "192.168.8.51")
    },
    TestCase(name: "LeaseAllocatorTests.releaseReturnsAddressToPool") {
        let config = DHCPConfig(
            interfaceId: "en5",
            serverAddress: try IPv4Address("192.168.8.1"),
            subnetMask: try IPv4Address("255.255.255.0"),
            poolStart: try IPv4Address("192.168.8.50"),
            poolEnd: try IPv4Address("192.168.8.50")
        )
        var allocator = LeaseAllocator(config: config, now: { Date(timeIntervalSince1970: 100) })

        _ = try allocator.lease(for: "AA:BB:CC:00:00:01", state: .acknowledged)
        let released = allocator.release(macAddress: "aa:bb:cc:00:00:01")
        try expectEqual(released?.assignedAddress.description, "192.168.8.50")

        let reused = try allocator.lease(for: "AA:BB:CC:00:00:02", state: .acknowledged)
        try expectEqual(reused.assignedAddress.description, "192.168.8.50")
    },
    TestCase(name: "LeaseAllocatorTests.offerUsesShortReservationInsteadOfFullLease") {
        let config = DHCPConfig(
            interfaceId: "en5",
            serverAddress: try IPv4Address("192.168.8.1"),
            subnetMask: try IPv4Address("255.255.255.0"),
            poolStart: try IPv4Address("192.168.8.50"),
            poolEnd: try IPv4Address("192.168.8.51"),
            leaseDurationSeconds: 3_600
        )
        var allocator = LeaseAllocator(
            config: config,
            offerHoldDurationSeconds: 12,
            now: { Date(timeIntervalSince1970: 100) }
        )

        let offer = try allocator.lease(for: "AA:BB:CC:00:00:01", state: .offered)

        try expectEqual(offer.expiresAt, Date(timeIntervalSince1970: 112))
    },
    TestCase(name: "LeaseAllocatorTests.declineKeepsAddressOutOfPool") {
        let config = DHCPConfig(
            interfaceId: "en5",
            serverAddress: try IPv4Address("192.168.8.1"),
            subnetMask: try IPv4Address("255.255.255.0"),
            poolStart: try IPv4Address("192.168.8.50"),
            poolEnd: try IPv4Address("192.168.8.50")
        )
        var allocator = LeaseAllocator(config: config, now: { Date(timeIntervalSince1970: 100) })
        _ = try allocator.lease(for: "AA:BB:CC:00:00:01", state: .offered)

        let declined = allocator.decline(macAddress: "AA:BB:CC:00:00:01")

        try expectEqual(declined?.assignedAddress.description, "192.168.8.50")
        try expectThrows(LeaseAllocatorError.addressPoolExhausted) {
            _ = try allocator.lease(for: "AA:BB:CC:00:00:02", state: .offered)
        }
    },
    TestCase(name: "LeaseAllocatorTests.declinedAddressReturnsAfterQuarantineExpires") {
        let config = DHCPConfig(
            interfaceId: "en5",
            serverAddress: try IPv4Address("192.168.8.1"),
            subnetMask: try IPv4Address("255.255.255.0"),
            poolStart: try IPv4Address("192.168.8.50"),
            poolEnd: try IPv4Address("192.168.8.50")
        )
        let clock = MutableClock(Date(timeIntervalSince1970: 100))
        var allocator = LeaseAllocator(
            config: config,
            declineQuarantineDurationSeconds: 30,
            now: { clock.now }
        )
        _ = try allocator.lease(for: "AA:BB:CC:00:00:01", state: .offered)
        _ = allocator.decline(macAddress: "AA:BB:CC:00:00:01")

        clock.now = Date(timeIntervalSince1970: 131)
        let reused = try allocator.lease(for: "AA:BB:CC:00:00:02", state: .offered)

        try expectEqual(reused.assignedAddress.description, "192.168.8.50")
    },
    TestCase(name: "LeaseAllocatorTests.discoverDoesNotShortenExistingAcknowledgedLease") {
        let config = DHCPConfig(
            interfaceId: "en5",
            serverAddress: try IPv4Address("192.168.8.1"),
            subnetMask: try IPv4Address("255.255.255.0"),
            poolStart: try IPv4Address("192.168.8.50"),
            poolEnd: try IPv4Address("192.168.8.60"),
            leaseDurationSeconds: 3_600
        )
        let clock = MutableClock(Date(timeIntervalSince1970: 100))
        var allocator = LeaseAllocator(config: config, now: { clock.now })
        let active = try allocator.lease(for: "AA:BB:CC:00:00:01", state: .acknowledged)
        clock.now = Date(timeIntervalSince1970: 110)

        let offer = try allocator.lease(for: "AA:BB:CC:00:00:01", state: .offered)

        try expectEqual(offer.state, .offered)
        try expectEqual(offer.assignedAddress, active.assignedAddress)
        try expectEqual(allocator.leases.first?.state, .acknowledged)
        try expectEqual(allocator.leases.first?.expiresAt, active.expiresAt)
    },
    TestCase(name: "LeaseAllocatorTests.reusesLeaseByClientIdentifierWhenMacChanges") {
        let config = DHCPConfig(
            interfaceId: "en5",
            serverAddress: try IPv4Address("192.168.8.1"),
            subnetMask: try IPv4Address("255.255.255.0"),
            poolStart: try IPv4Address("192.168.8.50"),
            poolEnd: try IPv4Address("192.168.8.52")
        )
        var allocator = LeaseAllocator(config: config, now: { Date(timeIntervalSince1970: 100) })
        let clientIdentifier = "01:DE:AD:BE:EF:00:01"

        let first = try allocator.lease(
            for: "AA:BB:CC:00:00:01",
            state: .offered,
            clientIdentifier: clientIdentifier
        )
        let second = try allocator.lease(
            for: "AA:BB:CC:00:00:99",
            state: .acknowledged,
            clientIdentifier: clientIdentifier
        )

        try expectEqual(second.assignedAddress, first.assignedAddress)
        try expectEqual(second.clientMacAddress, "AA:BB:CC:00:00:99")
        try expectEqual(allocator.leases.count, 1)
    },
    TestCase(name: "LeaseAllocatorTests.keepsDifferentClientIdentifiersSeparateOnSameMac") {
        let config = DHCPConfig(
            interfaceId: "en5",
            serverAddress: try IPv4Address("192.168.8.1"),
            subnetMask: try IPv4Address("255.255.255.0"),
            poolStart: try IPv4Address("192.168.8.50"),
            poolEnd: try IPv4Address("192.168.8.52")
        )
        var allocator = LeaseAllocator(config: config, now: { Date(timeIntervalSince1970: 100) })

        let first = try allocator.lease(
            for: "AA:BB:CC:00:00:01",
            state: .acknowledged,
            clientIdentifier: "01:00:00:00:00:00:01"
        )
        let second = try allocator.lease(
            for: "AA:BB:CC:00:00:01",
            state: .acknowledged,
            clientIdentifier: "01:00:00:00:00:00:02"
        )

        try expectEqual(first.assignedAddress.description, "192.168.8.50")
        try expectEqual(second.assignedAddress.description, "192.168.8.51")
        try expectEqual(allocator.leases.count, 2)
    },
    TestCase(name: "LeaseAllocatorTests.migratesLegacyMacLeaseToClientIdentifier") {
        let config = DHCPConfig(
            interfaceId: "en5",
            serverAddress: try IPv4Address("192.168.8.1"),
            subnetMask: try IPv4Address("255.255.255.0"),
            poolStart: try IPv4Address("192.168.8.50"),
            poolEnd: try IPv4Address("192.168.8.60")
        )
        let retained = DHCPLease(
            clientMacAddress: "AA:BB:CC:00:00:01",
            assignedAddress: try IPv4Address("192.168.8.55"),
            assignedAt: Date(timeIntervalSince1970: 50),
            expiresAt: Date(timeIntervalSince1970: 900),
            state: .acknowledged
        )
        var allocator = LeaseAllocator(
            config: config,
            retainedLeases: [retained],
            now: { Date(timeIntervalSince1970: 100) }
        )

        let refreshed = try allocator.lease(
            for: "AA:BB:CC:00:00:01",
            state: .acknowledged,
            clientIdentifier: "01:AA:BB:CC:00:00:01"
        )

        try expectEqual(refreshed.assignedAddress.description, "192.168.8.55")
        try expectEqual(allocator.leases.count, 1)
        try expectEqual(allocator.leases.first?.clientIdentifier, "01:AA:BB:CC:00:00:01")
    },
    TestCase(name: "LeaseAllocatorTests.releasesByClientIdentifierWhenMacChanges") {
        let config = DHCPConfig(
            interfaceId: "en5",
            serverAddress: try IPv4Address("192.168.8.1"),
            subnetMask: try IPv4Address("255.255.255.0"),
            poolStart: try IPv4Address("192.168.8.50"),
            poolEnd: try IPv4Address("192.168.8.50")
        )
        var allocator = LeaseAllocator(config: config, now: { Date(timeIntervalSince1970: 100) })
        let clientIdentifier = "01:DE:AD:BE:EF:00:01"
        _ = try allocator.lease(
            for: "AA:BB:CC:00:00:01",
            state: .acknowledged,
            clientIdentifier: clientIdentifier
        )

        let released = allocator.release(
            macAddress: "AA:BB:CC:00:00:99",
            clientIdentifier: clientIdentifier
        )
        let reused = try allocator.lease(for: "AA:BB:CC:00:00:02", state: .acknowledged)

        try expectEqual(released?.assignedAddress.description, "192.168.8.50")
        try expectEqual(reused.assignedAddress.description, "192.168.8.50")
    }
]

/// A trivially mutable, thread-safe clock so tests can advance "now" while
/// satisfying the allocator's `@Sendable` closure requirement.
private final class MutableClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Date

    init(_ value: Date) {
        self.value = value
    }

    var now: Date {
        get { lock.lock(); defer { lock.unlock() }; return value }
        set { lock.lock(); value = newValue; lock.unlock() }
    }
}
