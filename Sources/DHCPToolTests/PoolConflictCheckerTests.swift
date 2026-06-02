import BMCDiscoveryCore
import DHCPToolAppCore
import DHCPToolShared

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

        let conflicts = await checker.usedAddresses(in: config)

        try expectEqual(conflicts.map(\.description), ["10.10.10.102"])
    }
]
