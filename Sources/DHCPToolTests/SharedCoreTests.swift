import DHCPToolShared

let sharedCoreTests: [TestCase] = [
    TestCase(name: "IPv4AddressTests.parsesAndFormatsDottedDecimal") {
        let address = try IPv4Address("192.168.8.50")
        try expectEqual(address.description, "192.168.8.50")
        try expectEqual(address.rawValue, 0xC0A80832)
    },
    TestCase(name: "IPv4AddressTests.rejectsInvalidDottedDecimal") {
        try expectThrows(IPv4AddressError.invalidFormat("192.168.8")) {
            _ = try IPv4Address("192.168.8")
        }
        try expectThrows(IPv4AddressError.invalidFormat("192.168.8.999")) {
            _ = try IPv4Address("192.168.8.999")
        }
        try expectThrows(IPv4AddressError.invalidFormat("192.168.8.a")) {
            _ = try IPv4Address("192.168.8.a")
        }
    },
    TestCase(name: "IPv4AddressTests.subnetHelpersForSlash24") {
        let ip = try IPv4Address("192.168.8.1")
        let mask = try IPv4Address("255.255.255.0")
        try expectEqual(ip.networkAddress(mask: mask).description, "192.168.8.0")
        try expectEqual(ip.broadcastAddress(mask: mask).description, "192.168.8.255")
        let insideSubnet = try IPv4Address("192.168.8.50").isInSameSubnet(as: ip, mask: mask)
        let outsideSubnet = try IPv4Address("192.168.9.50").isInSameSubnet(as: ip, mask: mask)
        try expect(insideSubnet, "Address should be in selected subnet")
        try expect(!outsideSubnet, "Address should be outside selected subnet")
    },
    TestCase(name: "PoolCalculatorTests.calculatesPoolFromStartIpToLastUsableAddress") {
        let interface = NetworkInterface(
            id: "en5",
            displayName: "USB 10/100/1000 LAN",
            ipv4Address: try IPv4Address("192.168.8.1"),
            subnetMask: try IPv4Address("255.255.255.0"),
            isWired: true,
            isActive: true
        )

        let pool = try PoolCalculator.calculate(
            interface: interface,
            poolStart: try IPv4Address("192.168.8.50")
        )

        try expectEqual(pool.poolStart.description, "192.168.8.50")
        try expectEqual(pool.poolEnd.description, "192.168.8.254")
    },
    TestCase(name: "PoolCalculatorTests.calculatesExplicitPoolRange") {
        let interface = NetworkInterface(
            id: "en5",
            displayName: "USB LAN",
            ipv4Address: try IPv4Address("10.10.10.1"),
            subnetMask: try IPv4Address("255.255.255.0"),
            isWired: true,
            isActive: true
        )

        let pool = try PoolCalculator.calculate(
            interface: interface,
            poolStart: try IPv4Address("10.10.10.10"),
            poolEnd: try IPv4Address("10.10.10.250")
        )

        try expectEqual(pool.poolStart.description, "10.10.10.10")
        try expectEqual(pool.poolEnd.description, "10.10.10.250")
    },
    TestCase(name: "PoolCalculatorTests.makeConfigUsesDefaultOneHourLease") {
        let interface = NetworkInterface(
            id: "en7@10.10.10.100",
            systemInterfaceId: "en7",
            displayName: "AX88179A",
            ipv4Address: try IPv4Address("10.10.10.100"),
            subnetMask: try IPv4Address("255.255.255.0"),
            isWired: true,
            isActive: true
        )

        let config = try PoolCalculator.makeConfig(
            interface: interface,
            poolStart: try IPv4Address("10.10.10.101"),
            poolEnd: try IPv4Address("10.10.10.150")
        )

        try expectEqual(config.leaseDurationSeconds, DHCPConfig(
            interfaceId: "en7",
            serverAddress: try IPv4Address("10.10.10.100"),
            subnetMask: try IPv4Address("255.255.255.0"),
            poolStart: try IPv4Address("10.10.10.101"),
            poolEnd: try IPv4Address("10.10.10.150")
        ).leaseDurationSeconds)
    },
    TestCase(name: "PoolCalculatorTests.allowsSystemIPv4InterfaceEvenWhenNotMarkedWired") {
        let interface = NetworkInterface(
            id: "en7",
            displayName: "AX88179A",
            ipv4Address: try IPv4Address("10.10.10.100"),
            subnetMask: try IPv4Address("255.255.255.0"),
            isWired: false,
            isActive: true
        )

        let pool = try PoolCalculator.calculate(
            interface: interface,
            poolStart: try IPv4Address("10.10.10.101"),
            poolEnd: try IPv4Address("10.10.10.120")
        )

        try expectEqual(pool.poolStart.description, "10.10.10.101")
        try expectEqual(pool.poolEnd.description, "10.10.10.120")
    },
    TestCase(name: "PoolCalculatorTests.rejectsEndIpBeforeStartIp") {
        let interface = NetworkInterface(
            id: "en5",
            displayName: "USB LAN",
            ipv4Address: try IPv4Address("10.10.10.1"),
            subnetMask: try IPv4Address("255.255.255.0"),
            isWired: true,
            isActive: true
        )

        try expectThrows(PoolValidationError.endAddressBeforeStartAddress) {
            _ = try PoolCalculator.calculate(
                interface: interface,
                poolStart: try IPv4Address("10.10.10.20"),
                poolEnd: try IPv4Address("10.10.10.10")
            )
        }
    },
    TestCase(name: "PoolCalculatorTests.rejectsStartIpOutsideSelectedSubnet") {
        let interface = NetworkInterface(
            id: "en5",
            displayName: "USB LAN",
            ipv4Address: try IPv4Address("192.168.8.1"),
            subnetMask: try IPv4Address("255.255.255.0"),
            isWired: true,
            isActive: true
        )

        try expectThrows(PoolValidationError.startAddressOutsideSubnet) {
            _ = try PoolCalculator.calculate(interface: interface, poolStart: try IPv4Address("192.168.9.50"))
        }
    },
    TestCase(name: "PoolCalculatorTests.rejectsNetworkBroadcastAndServerAddress") {
        let interface = NetworkInterface(
            id: "en5",
            displayName: "USB LAN",
            ipv4Address: try IPv4Address("192.168.8.1"),
            subnetMask: try IPv4Address("255.255.255.0"),
            isWired: true,
            isActive: true
        )

        try expectThrows(PoolValidationError.startAddressIsNetworkAddress) {
            _ = try PoolCalculator.calculate(interface: interface, poolStart: try IPv4Address("192.168.8.0"))
        }
        try expectThrows(PoolValidationError.startAddressIsBroadcastAddress) {
            _ = try PoolCalculator.calculate(interface: interface, poolStart: try IPv4Address("192.168.8.255"))
        }
        try expectThrows(PoolValidationError.startAddressIsServerAddress) {
            _ = try PoolCalculator.calculate(interface: interface, poolStart: try IPv4Address("192.168.8.1"))
        }
    },
    TestCase(name: "PoolCalculatorTests.rejectsServerAddressInsidePoolRange") {
        // Server is 192.168.8.10, sitting inside an explicit 192.168.8.2-50 pool.
        let interface = NetworkInterface(
            id: "en5",
            displayName: "USB LAN",
            ipv4Address: try IPv4Address("192.168.8.10"),
            subnetMask: try IPv4Address("255.255.255.0"),
            isWired: true,
            isActive: true
        )

        try expectThrows(PoolValidationError.serverAddressInsidePool) {
            _ = try PoolCalculator.calculate(
                interface: interface,
                poolStart: try IPv4Address("192.168.8.2"),
                poolEnd: try IPv4Address("192.168.8.50")
            )
        }
    }
]
