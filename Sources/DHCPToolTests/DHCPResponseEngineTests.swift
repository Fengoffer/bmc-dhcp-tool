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

        let result = engine.handle(discover)

        try expectEqual(result.messageType, .offer)
        try expectEqual(result.lease?.assignedAddress.description, "192.168.8.50")
        try expectEqual(result.response?.response.yourIPAddress.description, "192.168.8.50")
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

        let result = engine.handle(discover)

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
        let clientMac: [UInt8] = [0x3c, 0xec, 0xef, 0x12, 0x34, 0x56]
        let discover = DHCPPacket(
            op: 1,
            transactionId: 0x01020303,
            clientHardwareAddress: clientMac,
            yourIPAddress: IPv4Address(rawValue: 0),
            serverIPAddress: IPv4Address(rawValue: 0),
            options: [DHCPOptionCode.messageType.rawValue: [DHCPMessageType.discover.rawValue]]
        )
        _ = engine.handle(discover)
        let request = DHCPPacket(
            op: 1,
            transactionId: 0x01020304,
            clientHardwareAddress: clientMac,
            yourIPAddress: IPv4Address(rawValue: 0),
            serverIPAddress: IPv4Address(rawValue: 0),
            options: [
                DHCPOptionCode.messageType.rawValue: [DHCPMessageType.request.rawValue],
                DHCPOptionCode.requestedIPAddress.rawValue: [192, 168, 8, 50],
                DHCPOptionCode.serverIdentifier.rawValue: [192, 168, 8, 1]
            ]
        )

        let result = engine.handle(request)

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

        let result = engine.handle(request)

        try expectEqual(result.messageType, .nak)
        try expectEqual(result.response?.response.yourIPAddress.description, "0.0.0.0")
    },
    TestCase(name: "DHCPResponseEngineTests.releaseFreesAddressForReuse") {
        let config = DHCPConfig(
            interfaceId: "en5",
            serverAddress: try IPv4Address("192.168.8.1"),
            subnetMask: try IPv4Address("255.255.255.0"),
            poolStart: try IPv4Address("192.168.8.50"),
            poolEnd: try IPv4Address("192.168.8.50")
        )
        var engine = DHCPResponseEngine(config: config, allocator: LeaseAllocator(config: config))
        func packet(type: DHCPMessageType, mac: [UInt8]) -> DHCPPacket {
            DHCPPacket(
                op: 1,
                transactionId: 0x01020304,
                clientHardwareAddress: mac,
                yourIPAddress: IPv4Address(rawValue: 0),
                serverIPAddress: IPv4Address(rawValue: 0),
                options: [DHCPOptionCode.messageType.rawValue: [type.rawValue]]
            )
        }

        // First client takes the only address.
        let first = engine.handle(packet(type: .discover, mac: [0xAA, 0, 0, 0, 0, 0x01]))
        try expectEqual(first.lease?.assignedAddress.description, "192.168.8.50")

        // Second client cannot get an address (pool full) -> ignored for DISCOVER.
        let blocked = engine.handle(packet(type: .discover, mac: [0xAA, 0, 0, 0, 0, 0x02]))
        try expect(blocked.response == nil, "Pool-exhausted DISCOVER must not produce an offer")

        // First client releases; address returns to the pool.
        let released = engine.handle(packet(type: .release, mac: [0xAA, 0, 0, 0, 0, 0x01]))
        try expectEqual(released.lease?.assignedAddress.description, "192.168.8.50")

        // Second client can now obtain the freed address.
        let reused = engine.handle(packet(type: .discover, mac: [0xAA, 0, 0, 0, 0, 0x02]))
        try expectEqual(reused.lease?.assignedAddress.description, "192.168.8.50")
    },
    TestCase(name: "DHCPResponseEngineTests.poolExhaustionOnRequestProducesNak") {
        let config = DHCPConfig(
            interfaceId: "en5",
            serverAddress: try IPv4Address("192.168.8.1"),
            subnetMask: try IPv4Address("255.255.255.0"),
            poolStart: try IPv4Address("192.168.8.50"),
            poolEnd: try IPv4Address("192.168.8.50")
        )
        var engine = DHCPResponseEngine(config: config, allocator: LeaseAllocator(config: config))
        func request(mac: [UInt8]) -> DHCPPacket {
            DHCPPacket(
                op: 1,
                transactionId: 0x01020304,
                clientHardwareAddress: mac,
                yourIPAddress: IPv4Address(rawValue: 0),
                serverIPAddress: IPv4Address(rawValue: 0),
                options: [
                    DHCPOptionCode.messageType.rawValue: [DHCPMessageType.request.rawValue],
                    DHCPOptionCode.requestedIPAddress.rawValue: [192, 168, 8, 50],
                    DHCPOptionCode.serverIdentifier.rawValue: [192, 168, 8, 1]
                ]
            )
        }

        _ = engine.handle(request(mac: [0xBB, 0, 0, 0, 0, 0x01]))
        let result = engine.handle(request(mac: [0xBB, 0, 0, 0, 0, 0x02]))

        try expectEqual(result.messageType, .nak)
    },
    TestCase(name: "DHCPResponseEngineTests.serverOriginAndInformPacketsAreIgnored") {
        let config = DHCPConfig(
            interfaceId: "en5",
            serverAddress: try IPv4Address("192.168.8.1"),
            subnetMask: try IPv4Address("255.255.255.0"),
            poolStart: try IPv4Address("192.168.8.50"),
            poolEnd: try IPv4Address("192.168.8.254")
        )
        var engine = DHCPResponseEngine(config: config, allocator: LeaseAllocator(config: config))
        for type in [DHCPMessageType.offer, .ack, .nak, .inform] {
            let packet = DHCPPacket(
                op: type == .inform ? 1 : 2,
                transactionId: 0x01020304,
                clientHardwareAddress: [0xCC, 0, 0, 0, 0, 0x01],
                yourIPAddress: IPv4Address(rawValue: 0),
                serverIPAddress: IPv4Address(rawValue: 0),
                options: [DHCPOptionCode.messageType.rawValue: [type.rawValue]]
            )
            let result = engine.handle(packet)
            try expect(result.response == nil, "\(type) must be ignored, not answered")
        }
    },
    TestCase(name: "DHCPResponseEngineTests.requestSelectingAnotherServerIsIgnored") {
        let config = DHCPConfig(
            interfaceId: "en5",
            serverAddress: try IPv4Address("192.168.8.1"),
            subnetMask: try IPv4Address("255.255.255.0"),
            poolStart: try IPv4Address("192.168.8.50"),
            poolEnd: try IPv4Address("192.168.8.60")
        )
        var engine = DHCPResponseEngine(config: config, allocator: LeaseAllocator(config: config))
        let request = DHCPPacket(
            op: 1,
            transactionId: 0x01020304,
            clientHardwareAddress: [0xAA, 0, 0, 0, 0, 0x01],
            yourIPAddress: IPv4Address(rawValue: 0),
            serverIPAddress: IPv4Address(rawValue: 0),
            options: [
                DHCPOptionCode.messageType.rawValue: [DHCPMessageType.request.rawValue],
                DHCPOptionCode.requestedIPAddress.rawValue: [192, 168, 8, 55],
                DHCPOptionCode.serverIdentifier.rawValue: [192, 168, 8, 2]
            ]
        )

        let result = engine.handle(request)

        try expect(result.response == nil, "A client selecting another DHCP server must be ignored")
        try expect(engine.leases.isEmpty, "Ignoring another server's selection must not reserve an address")
    },
    TestCase(name: "DHCPResponseEngineTests.requestedAddressIsAllocatedExactly") {
        let config = DHCPConfig(
            interfaceId: "en5",
            serverAddress: try IPv4Address("192.168.8.1"),
            subnetMask: try IPv4Address("255.255.255.0"),
            poolStart: try IPv4Address("192.168.8.50"),
            poolEnd: try IPv4Address("192.168.8.60")
        )
        var engine = DHCPResponseEngine(config: config, allocator: LeaseAllocator(config: config))
        let request = DHCPPacket(
            op: 1,
            transactionId: 0x01020304,
            clientHardwareAddress: [0xAA, 0, 0, 0, 0, 0x02],
            yourIPAddress: IPv4Address(rawValue: 0),
            serverIPAddress: IPv4Address(rawValue: 0),
            options: [
                DHCPOptionCode.messageType.rawValue: [DHCPMessageType.request.rawValue],
                DHCPOptionCode.requestedIPAddress.rawValue: [192, 168, 8, 55],
                DHCPOptionCode.serverIdentifier.rawValue: [192, 168, 8, 1]
            ]
        )

        let result = engine.handle(request)

        try expectEqual(result.messageType, .ack)
        try expectEqual(result.lease?.assignedAddress.description, "192.168.8.55")
        try expectEqual(result.response?.response.yourIPAddress.description, "192.168.8.55")
    },
    TestCase(name: "DHCPResponseEngineTests.declineQuarantinesInsteadOfReleasingAddress") {
        let config = DHCPConfig(
            interfaceId: "en5",
            serverAddress: try IPv4Address("192.168.8.1"),
            subnetMask: try IPv4Address("255.255.255.0"),
            poolStart: try IPv4Address("192.168.8.50"),
            poolEnd: try IPv4Address("192.168.8.50")
        )
        var engine = DHCPResponseEngine(config: config, allocator: LeaseAllocator(config: config))
        func packet(type: DHCPMessageType, mac: [UInt8]) -> DHCPPacket {
            DHCPPacket(
                op: 1,
                transactionId: 0x01020304,
                clientHardwareAddress: mac,
                yourIPAddress: IPv4Address(rawValue: 0),
                serverIPAddress: IPv4Address(rawValue: 0),
                options: [DHCPOptionCode.messageType.rawValue: [type.rawValue]]
            )
        }

        _ = engine.handle(packet(type: .discover, mac: [0xAA, 0, 0, 0, 0, 0x01]))
        _ = engine.handle(packet(type: .decline, mac: [0xAA, 0, 0, 0, 0, 0x01]))
        let blocked = engine.handle(packet(type: .discover, mac: [0xAA, 0, 0, 0, 0, 0x02]))

        try expect(blocked.response == nil, "A declined address must not be offered to another client")
    },
    TestCase(name: "DHCPResponseEngineTests.requestWithoutRequestedOrClientAddressIsIgnored") {
        let config = DHCPConfig(
            interfaceId: "en5",
            serverAddress: try IPv4Address("192.168.8.1"),
            subnetMask: try IPv4Address("255.255.255.0"),
            poolStart: try IPv4Address("192.168.8.50"),
            poolEnd: try IPv4Address("192.168.8.60")
        )
        var engine = DHCPResponseEngine(config: config, allocator: LeaseAllocator(config: config))
        let malformedRequest = DHCPPacket(
            op: 1,
            transactionId: 0x01020304,
            clientHardwareAddress: [0xAA, 0, 0, 0, 0, 0x03],
            yourIPAddress: IPv4Address(rawValue: 0),
            serverIPAddress: IPv4Address(rawValue: 0),
            options: [DHCPOptionCode.messageType.rawValue: [DHCPMessageType.request.rawValue]]
        )

        let result = engine.handle(malformedRequest)

        try expect(result.response == nil, "A REQUEST with no state-defining address must not receive an arbitrary lease")
        try expect(engine.leases.isEmpty, "Malformed REQUEST must not reserve an address")
    },
    TestCase(name: "DHCPResponseEngineTests.declineSelectingAnotherServerIsIgnored") {
        let config = DHCPConfig(
            interfaceId: "en5",
            serverAddress: try IPv4Address("192.168.8.1"),
            subnetMask: try IPv4Address("255.255.255.0"),
            poolStart: try IPv4Address("192.168.8.50"),
            poolEnd: try IPv4Address("192.168.8.60")
        )
        let mac: [UInt8] = [0xAA, 0, 0, 0, 0, 0x04]
        var engine = DHCPResponseEngine(config: config, allocator: LeaseAllocator(config: config))
        let discover = DHCPPacket(
            op: 1,
            transactionId: 0x01020304,
            clientHardwareAddress: mac,
            yourIPAddress: IPv4Address(rawValue: 0),
            serverIPAddress: IPv4Address(rawValue: 0),
            options: [DHCPOptionCode.messageType.rawValue: [DHCPMessageType.discover.rawValue]]
        )
        _ = engine.handle(discover)
        let decline = DHCPPacket(
            op: 1,
            transactionId: 0x01020305,
            clientHardwareAddress: mac,
            yourIPAddress: IPv4Address(rawValue: 0),
            serverIPAddress: IPv4Address(rawValue: 0),
            options: [
                DHCPOptionCode.messageType.rawValue: [DHCPMessageType.decline.rawValue],
                DHCPOptionCode.requestedIPAddress.rawValue: [192, 168, 8, 50],
                DHCPOptionCode.serverIdentifier.rawValue: [192, 168, 8, 2]
            ]
        )

        let result = engine.handle(decline)

        try expect(result.lease == nil, "A DECLINE addressed to another server must be ignored")
        try expectEqual(engine.leases.count, 1)
    },
    TestCase(name: "DHCPResponseEngineTests.declineCannotQuarantineDifferentAddress") {
        let config = DHCPConfig(
            interfaceId: "en5",
            serverAddress: try IPv4Address("192.168.8.1"),
            subnetMask: try IPv4Address("255.255.255.0"),
            poolStart: try IPv4Address("192.168.8.50"),
            poolEnd: try IPv4Address("192.168.8.60")
        )
        let mac: [UInt8] = [0xAA, 0, 0, 0, 0, 0x05]
        var engine = DHCPResponseEngine(config: config, allocator: LeaseAllocator(config: config))
        let discover = DHCPPacket(
            op: 1,
            transactionId: 0x01020304,
            clientHardwareAddress: mac,
            yourIPAddress: IPv4Address(rawValue: 0),
            serverIPAddress: IPv4Address(rawValue: 0),
            options: [DHCPOptionCode.messageType.rawValue: [DHCPMessageType.discover.rawValue]]
        )
        _ = engine.handle(discover)
        let decline = DHCPPacket(
            op: 1,
            transactionId: 0x01020305,
            clientHardwareAddress: mac,
            yourIPAddress: IPv4Address(rawValue: 0),
            serverIPAddress: IPv4Address(rawValue: 0),
            options: [
                DHCPOptionCode.messageType.rawValue: [DHCPMessageType.decline.rawValue],
                DHCPOptionCode.requestedIPAddress.rawValue: [192, 168, 8, 51],
                DHCPOptionCode.serverIdentifier.rawValue: [192, 168, 8, 1]
            ]
        )

        let result = engine.handle(decline)

        try expect(result.lease == nil, "A client must not quarantine an address different from its offer")
        try expectEqual(engine.leases.first?.assignedAddress.description, "192.168.8.50")
    },
    TestCase(name: "DHCPResponseEngineTests.selectingRequestWithoutOption50IsIgnored") {
        let config = DHCPConfig(
            interfaceId: "en5",
            serverAddress: try IPv4Address("192.168.8.1"),
            subnetMask: try IPv4Address("255.255.255.0"),
            poolStart: try IPv4Address("192.168.8.50"),
            poolEnd: try IPv4Address("192.168.8.60")
        )
        var engine = DHCPResponseEngine(config: config, allocator: LeaseAllocator(config: config))
        let malformedSelectingRequest = DHCPPacket(
            op: 1,
            transactionId: 0x01020304,
            clientHardwareAddress: [0xAA, 0, 0, 0, 0, 0x06],
            clientIPAddress: try IPv4Address("192.168.8.50"),
            yourIPAddress: IPv4Address(rawValue: 0),
            serverIPAddress: IPv4Address(rawValue: 0),
            options: [
                DHCPOptionCode.messageType.rawValue: [DHCPMessageType.request.rawValue],
                DHCPOptionCode.serverIdentifier.rawValue: [192, 168, 8, 1]
            ]
        )

        let result = engine.handle(malformedSelectingRequest)

        try expect(result.response == nil, "SELECTING requires Option 50 and ciaddr=0")
        try expect(engine.leases.isEmpty, "Malformed SELECTING request must not reserve an address")
    },
    TestCase(name: "DHCPResponseEngineTests.releaseUsesClientIdentifierBeforeMac") {
        let config = DHCPConfig(
            interfaceId: "en5",
            serverAddress: try IPv4Address("192.168.8.1"),
            subnetMask: try IPv4Address("255.255.255.0"),
            poolStart: try IPv4Address("192.168.8.50"),
            poolEnd: try IPv4Address("192.168.8.50")
        )
        let clientIdentifier: [UInt8] = [1, 0xDE, 0xAD, 0xBE, 0xEF, 0, 1]
        var engine = DHCPResponseEngine(config: config, allocator: LeaseAllocator(config: config))
        let discover = DHCPPacket(
            op: 1,
            transactionId: 0x01020304,
            clientHardwareAddress: [0xAA, 0, 0, 0, 0, 1],
            yourIPAddress: IPv4Address(rawValue: 0),
            serverIPAddress: IPv4Address(rawValue: 0),
            options: [
                DHCPOptionCode.messageType.rawValue: [DHCPMessageType.discover.rawValue],
                DHCPOptionCode.clientIdentifier.rawValue: clientIdentifier
            ]
        )
        _ = engine.handle(discover)
        let release = DHCPPacket(
            op: 1,
            transactionId: 0x01020305,
            clientHardwareAddress: [0xAA, 0, 0, 0, 0, 99],
            yourIPAddress: IPv4Address(rawValue: 0),
            serverIPAddress: IPv4Address(rawValue: 0),
            options: [
                DHCPOptionCode.messageType.rawValue: [DHCPMessageType.release.rawValue],
                DHCPOptionCode.clientIdentifier.rawValue: clientIdentifier
            ]
        )

        let result = engine.handle(release)

        try expectEqual(result.lease?.assignedAddress.description, "192.168.8.50")
        try expect(engine.leases.isEmpty, "Release must find the lease by Option 61 even when chaddr changes")
    },
    TestCase(name: "DHCPResponseEngineTests.offerAckAndNakEchoClientIdentifier") {
        let config = DHCPConfig(
            interfaceId: "en5",
            serverAddress: try IPv4Address("192.168.8.1"),
            subnetMask: try IPv4Address("255.255.255.0"),
            poolStart: try IPv4Address("192.168.8.50"),
            poolEnd: try IPv4Address("192.168.8.60")
        )
        let clientIdentifier: [UInt8] = [1, 0xDE, 0xAD, 0xBE, 0xEF, 0, 2]

        func packet(type: DHCPMessageType, requestedAddress: [UInt8]? = nil) -> DHCPPacket {
            var options: [UInt8: [UInt8]] = [
                DHCPOptionCode.messageType.rawValue: [type.rawValue],
                DHCPOptionCode.clientIdentifier.rawValue: clientIdentifier
            ]
            if let requestedAddress {
                options[DHCPOptionCode.requestedIPAddress.rawValue] = requestedAddress
            }
            return DHCPPacket(
                op: 1,
                transactionId: 0x01020306,
                clientHardwareAddress: [0xAA, 0, 0, 0, 0, 2],
                yourIPAddress: IPv4Address(rawValue: 0),
                serverIPAddress: IPv4Address(rawValue: 0),
                options: options
            )
        }

        var offerEngine = DHCPResponseEngine(config: config, allocator: LeaseAllocator(config: config))
        let offer = offerEngine.handle(packet(type: .discover))
        var ackEngine = DHCPResponseEngine(config: config, allocator: LeaseAllocator(config: config))
        let ack = ackEngine.handle(packet(type: .request, requestedAddress: [192, 168, 8, 55]))
        var nakEngine = DHCPResponseEngine(config: config, allocator: LeaseAllocator(config: config))
        let nak = nakEngine.handle(packet(type: .request, requestedAddress: [192, 168, 8, 200]))

        for response in [offer.response, ack.response, nak.response] {
            try expectEqual(
                response?.response.options[DHCPOptionCode.clientIdentifier.rawValue],
                clientIdentifier,
                "RFC 6842 requires every DHCP reply to echo Option 61"
            )
        }
    }
]
