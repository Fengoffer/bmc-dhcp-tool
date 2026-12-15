import BMCDiscoveryCore
import DHCPToolAppCore
import DHCPToolShared
import Foundation

let poolConflictCheckerTests: [TestCase] = [
    TestCase(name: "PoolConflictCheckerTests.returnsResponsivePoolAddresses") {
        let responsiveAddress = try IPv4Address("10.10.10.102")
        let runner = ActiveIPProbeRunner(
            ports: [80],
            maxConcurrentTargets: 4,
            connector: { address, port in
                ActiveProbeResponse(address: address, port: port, isOpen: address == responsiveAddress)
            }
        )
        let checker = ActivePoolConflictChecker(runner: runner)
        let config = DHCPConfig(
            interfaceId: "en5",
            serverAddress: try IPv4Address("10.10.10.100"),
            subnetMask: try IPv4Address("255.255.255.0"),
            poolStart: try IPv4Address("10.10.10.101"),
            poolEnd: try IPv4Address("10.10.10.103")
        )

        let conflicts = try await checker.usedAddresses(in: config)

        try expectEqual(conflicts.map(\.description), ["10.10.10.102"])
    },
    TestCase(name: "PoolConflictCheckerTests.includesInterfaceScopedARPRespondersWithoutOpenServices") {
        let runner = ActiveIPProbeRunner(
            ports: [80, 443],
            maxConcurrentTargets: 4,
            connector: { address, port in
                ActiveProbeResponse.closed(address: address, port: port)
            }
        )
        let interfaceRecorder = ARPSnapshotInterfaceRecorder()
        let checker = ActivePoolConflictChecker(
            runner: runner,
            arpSnapshot: { interfaceId in
                interfaceRecorder.record(interfaceId)
                return [
                    DiscoveryResult(
                        ipAddress: try! IPv4Address("10.10.10.102"),
                        macAddress: "3C:EC:EF:12:34:56",
                        source: .passiveARP,
                        confidence: .high,
                        lastSeenAt: Date(),
                        notes: "ARP"
                    ),
                    DiscoveryResult(
                        ipAddress: try! IPv4Address("10.10.10.200"),
                        macAddress: "3C:EC:EF:12:34:57",
                        source: .passiveARP,
                        confidence: .high,
                        lastSeenAt: Date(),
                        notes: "ARP outside pool"
                    )
                ]
            }
        )
        let config = DHCPConfig(
            interfaceId: "en5",
            serverAddress: try IPv4Address("10.10.10.100"),
            subnetMask: try IPv4Address("255.255.255.0"),
            poolStart: try IPv4Address("10.10.10.101"),
            poolEnd: try IPv4Address("10.10.10.103")
        )

        let conflicts = try await checker.usedAddresses(in: config)

        try expectEqual(interfaceRecorder.value, "en5")
        try expectEqual(conflicts.map(\.description), ["10.10.10.102"])
    },
    TestCase(name: "PoolConflictCheckerTests.missingBoundInterfaceFailsPreflight") {
        let runner = ActiveIPProbeRunner(
            ports: [80],
            maxConcurrentTargets: 1,
            boundInterfaceName: "missing-en99",
            interfaceResolver: { _ in nil }
        )
        let checker = ActivePoolConflictChecker(runner: runner)
        let config = DHCPConfig(
            interfaceId: "missing-en99",
            serverAddress: try IPv4Address("10.10.10.100"),
            subnetMask: try IPv4Address("255.255.255.0"),
            poolStart: try IPv4Address("10.10.10.101"),
            poolEnd: try IPv4Address("10.10.10.101")
        )
        var didThrow = false

        do {
            _ = try await checker.usedAddresses(in: config)
        } catch {
            didThrow = true
        }

        try expect(didThrow, "Preflight must fail when probes cannot bind to the selected interface")
    },
    TestCase(name: "PoolConflictCheckerTests.usesARPFallbackWhenNetworkPathOmitsUSBInterface") {
        let runner = ActiveIPProbeRunner(
            ports: [80],
            maxConcurrentTargets: 1,
            boundInterfaceName: "en7",
            interfaceResolver: { _ in nil }
        )
        let expectedConflict = try IPv4Address("10.10.10.102")
        let fallbackCalls = ARPFallbackCallRecorder()
        let checker = ActivePoolConflictChecker(
            runner: runner,
            arpFallbackScanner: { config, targets, maxConcurrentTargets in
                fallbackCalls.record(config.interfaceId, targets.count, maxConcurrentTargets)
                return [expectedConflict]
            }
        )
        let config = DHCPConfig(
            interfaceId: "en7",
            serverAddress: try IPv4Address("10.10.10.100"),
            subnetMask: try IPv4Address("255.255.255.0"),
            poolStart: try IPv4Address("10.10.10.101"),
            poolEnd: try IPv4Address("10.10.10.103")
        )

        let conflicts = try await checker.usedAddresses(in: config)

        try expectEqual(conflicts, [expectedConflict])
        try expectEqual(fallbackCalls.value?.interfaceId, "en7")
        try expectEqual(fallbackCalls.value?.targetCount, 3)
        try expectEqual(fallbackCalls.value?.maxConcurrentTargets, 64)
    }
]

private final class ARPSnapshotInterfaceRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var interfaceId: String?

    func record(_ value: String) {
        lock.lock()
        interfaceId = value
        lock.unlock()
    }

    var value: String? {
        lock.lock()
        defer { lock.unlock() }
        return interfaceId
    }
}

private final class ARPFallbackCallRecorder: @unchecked Sendable {
    struct Value {
        let interfaceId: String
        let targetCount: Int
        let maxConcurrentTargets: Int
    }

    private let lock = NSLock()
    private var recordedValue: Value?

    func record(_ interfaceId: String, _ targetCount: Int, _ maxConcurrentTargets: Int) {
        lock.lock()
        recordedValue = Value(
            interfaceId: interfaceId,
            targetCount: targetCount,
            maxConcurrentTargets: maxConcurrentTargets
        )
        lock.unlock()
    }

    var value: Value? {
        lock.lock()
        defer { lock.unlock() }
        return recordedValue
    }
}
