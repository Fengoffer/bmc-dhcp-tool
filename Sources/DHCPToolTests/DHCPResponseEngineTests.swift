import DHCPServerCore
import DHCPToolShared

let dhcpResponseEngineTests: [TestCase] = [
    TestCase(name: "DHCPResponseEngineTests.discoverProducesOffer") {
        let config = DHCPConfig(
            interfaceId: "en5",
            serverAddress: try IPv4Address("192.168.8.1"),
            subnetMask: try IPv4Address("255.255.255.0"),
            poolStart: try IPv4Address("192.168.8.50"),
            poolEnd: try IPv4Address("192.168.8.254")
        )
        var engine = DHCPResponseEngine(config: config, allocator: LeaseAllocator(config: config))
        let discover = DHCPPacket(
            op: 1,
            transactionId: 0x01020304,
            clientHardwareAddress: [0x3c, 0xec, 0xef, 0x12, 0x34, 0x56],
            yourIPAddress: IPv4Address(rawValue: 0),
            serverIPAddress: IPv4Address(rawValue: 0),
            options: [DHCPOptionCode.messageType.rawValue: [DHCPMessageType.discover.rawValue]]
        )

        let result = try engine.handle(discover)

        try expectEqual(result.messageType, .offer)
        try expectEqual(result.lease?.assignedAddress.description, "192.168.8.50")
        try expectEqual(result.response.yourIPAddress.description, "192.168.8.50")
    },
    TestCase(name: "DHCPResponseEngineTests.carriesClientIdentityIntoLease") {
        let config = DHCPConfig(
            interfaceId: "en5",
            serverAddress: try IPv4Address("192.168.8.1"),
            subnetMask: try IPv4Address("255.255.255.0"),
            poolStart: try IPv4Address("192.168.8.50"),
            poolEnd: try IPv4Address("192.168.8.254")
        )
        var engine = DHCPResponseEngine(config: config, allocator: LeaseAllocator(config: config))
        let discover = DHCPPacket(
            op: 1,
            transactionId: 0x01020304,
            clientHardwareAddress: [0xd0, 0x43, 0x1e, 0x12, 0x34, 0x56],
            yourIPAddress: IPv4Address(rawValue: 0),
            serverIPAddress: IPv4Address(rawValue: 0),
            options: [
                DHCPOptionCode.messageType.rawValue: [DHCPMessageType.discover.rawValue],
                DHCPOptionCode.hostName.rawValue: Array("idrac-node".utf8),
                DHCPOptionCode.vendorClassIdentifier.rawValue: Array("Dell iDRAC".utf8)
            ]
        )

        let result = try engine.handle(discover)

        try expectEqual(result.lease?.hostName, "idrac-node")
        try expectEqual(result.lease?.vendorClassIdentifier, "Dell iDRAC")
        try expectEqual(result.lease?.bmcHint, "Dell iDRAC")
    },
    TestCase(name: "DHCPResponseEngineTests.requestProducesAckForSameMac") {
        let config = DHCPConfig(
            interfaceId: "en5",
            serverAddress: try IPv4Address("192.168.8.1"),
            subnetMask: try IPv4Address("255.255.255.0"),
            poolStart: try IPv4Address("192.168.8.50"),
            poolEnd: try IPv4Address("192.168.8.254")
        )
        var engine = DHCPResponseEngine(config: config, allocator: LeaseAllocator(config: config))
        let request = DHCPPacket(
            op: 1,
            transactionId: 0x01020304,
            clientHardwareAddress: [0x3c, 0xec, 0xef, 0x12, 0x34, 0x56],
            yourIPAddress: IPv4Address(rawValue: 0),
            serverIPAddress: IPv4Address(rawValue: 0),
            options: [DHCPOptionCode.messageType.rawValue: [DHCPMessageType.request.rawValue]]
        )

        let result = try engine.handle(request)

        try expectEqual(result.messageType, .ack)
        try expectEqual(result.lease?.state, .acknowledged)
        try expectEqual(result.lease?.assignedAddress.description, "192.168.8.50")
    },
    TestCase(name: "DHCPResponseEngineTests.requestForAddressOutsidePoolProducesNak") {
        let config = DHCPConfig(
            interfaceId: "en5",
            serverAddress: try IPv4Address("10.10.10.1"),
            subnetMask: try IPv4Address("255.255.255.0"),
            poolStart: try IPv4Address("10.10.10.10"),
            poolEnd: try IPv4Address("10.10.10.250")
        )
        var engine = DHCPResponseEngine(config: config, allocator: LeaseAllocator(config: config))
        let request = DHCPPacket(
            op: 1,
            transactionId: 0x01020304,
            clientHardwareAddress: [0x3c, 0xec, 0xef, 0x12, 0x34, 0x56],
            yourIPAddress: IPv4Address(rawValue: 0),
            serverIPAddress: IPv4Address(rawValue: 0),
            options: [
                DHCPOptionCode.messageType.rawValue: [DHCPMessageType.request.rawValue],
                DHCPOptionCode.requestedIPAddress.rawValue: [192, 168, 1, 10]
            ]
        )

        let result = try engine.handle(request)

        try expectEqual(result.messageType, .nak)
        try expectEqual(result.response.yourIPAddress.description, "0.0.0.0")
    }
]
