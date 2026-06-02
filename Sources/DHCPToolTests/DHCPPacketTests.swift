import DHCPServerCore
import DHCPToolShared

let dhcpPacketTests: [TestCase] = [
    TestCase(name: "DHCPPacketTests.encodesOfferWithoutGatewayOrDNSOptions") {
        let packet = DHCPPacket.reply(
            transactionId: 0x01020304,
            clientHardwareAddress: [0x3c, 0xec, 0xef, 0x12, 0x34, 0x56],
            yourIPAddress: try IPv4Address("192.168.8.50"),
            serverIPAddress: try IPv4Address("192.168.8.1"),
            subnetMask: try IPv4Address("255.255.255.0"),
            leaseSeconds: 3600,
            messageType: .offer
        )

        let bytes = packet.encode()
        let optionCodes = dhcpOptionCodes(in: bytes)

        try expectEqual(bytes[0], 2)
        try expect(optionCodes.contains(DHCPOptionCode.messageType.rawValue), "Missing message type option")
        try expect(optionCodes.contains(DHCPOptionCode.subnetMask.rawValue), "Missing subnet mask option")
        try expect(!optionCodes.contains(DHCPOptionCode.router.rawValue), "Router option must not be present")
        try expect(!optionCodes.contains(DHCPOptionCode.domainNameServer.rawValue), "DNS option must not be present")
    },
    TestCase(name: "DHCPPacketTests.encodesGatewayAndDNSWhenConfigured") {
        let packet = DHCPPacket.reply(
            transactionId: 0x01020304,
            clientHardwareAddress: [0x3c, 0xec, 0xef, 0x12, 0x34, 0x56],
            yourIPAddress: try IPv4Address("192.168.8.50"),
            serverIPAddress: try IPv4Address("192.168.8.1"),
            subnetMask: try IPv4Address("255.255.255.0"),
            leaseSeconds: 3600,
            messageType: .offer,
            router: try IPv4Address("192.168.8.1"),
            dnsServers: [try IPv4Address("192.168.8.1"), try IPv4Address("8.8.8.8")]
        )

        let bytes = packet.encode()
        let options = dhcpOptions(in: bytes)

        try expectEqual(options[DHCPOptionCode.router.rawValue], [192, 168, 8, 1])
        try expectEqual(options[DHCPOptionCode.domainNameServer.rawValue], [192, 168, 8, 1, 8, 8, 8, 8])
    },
    TestCase(name: "DHCPPacketTests.parsesDiscoverMessageTypeAndClientMac") {
        var bytes = [UInt8](repeating: 0, count: 240)
        bytes[0] = 1
        bytes[1] = 1
        bytes[2] = 6
        bytes[4] = 0x01
        bytes[5] = 0x02
        bytes[6] = 0x03
        bytes[7] = 0x04
        bytes[28] = 0x3c
        bytes[29] = 0xec
        bytes[30] = 0xef
        bytes[31] = 0x12
        bytes[32] = 0x34
        bytes[33] = 0x56
        bytes[236] = 99
        bytes[237] = 130
        bytes[238] = 83
        bytes[239] = 99
        bytes.append(contentsOf: [53, 1, 1, 255])

        let packet = try DHCPPacket.decode(bytes)

        try expectEqual(packet.transactionId, 0x01020304)
        try expectEqual(packet.clientMacAddress, "3C:EC:EF:12:34:56")
        try expectEqual(packet.messageType, .discover)
    },
    TestCase(name: "DHCPPacketTests.parsesRequestedIPAddress") {
        var bytes = [UInt8](repeating: 0, count: 240)
        bytes[0] = 1
        bytes[1] = 1
        bytes[2] = 6
        bytes[236] = 99
        bytes[237] = 130
        bytes[238] = 83
        bytes[239] = 99
        bytes.append(contentsOf: [
            DHCPOptionCode.messageType.rawValue, 1, DHCPMessageType.request.rawValue,
            DHCPOptionCode.requestedIPAddress.rawValue, 4, 10, 10, 10, 20,
            DHCPOptionCode.end.rawValue
        ])

        let packet = try DHCPPacket.decode(bytes)

        try expectEqual(packet.requestedIPAddress?.description, "10.10.10.20")
    },
    TestCase(name: "DHCPPacketTests.parsesClientIdentityOptions") {
        var bytes = [UInt8](repeating: 0, count: 240)
        bytes[0] = 1
        bytes[1] = 1
        bytes[2] = 6
        bytes[236] = 99
        bytes[237] = 130
        bytes[238] = 83
        bytes[239] = 99
        bytes.append(contentsOf: [
            DHCPOptionCode.messageType.rawValue, 1, DHCPMessageType.discover.rawValue,
            DHCPOptionCode.hostName.rawValue, 8
        ])
        bytes.append(contentsOf: Array("iDRAC-01".utf8))
        bytes.append(contentsOf: [
            DHCPOptionCode.vendorClassIdentifier.rawValue, 10
        ])
        bytes.append(contentsOf: Array("Dell iDRAC".utf8))
        bytes.append(contentsOf: [
            DHCPOptionCode.clientIdentifier.rawValue, 7, 1, 0xD0, 0x43, 0x1E, 0x12, 0x34, 0x56,
            DHCPOptionCode.end.rawValue
        ])

        let packet = try DHCPPacket.decode(bytes)

        try expectEqual(packet.hostName, "iDRAC-01")
        try expectEqual(packet.vendorClassIdentifier, "Dell iDRAC")
        try expectEqual(packet.clientIdentifier, "01:D0:43:1E:12:34:56")
    }
]

private func dhcpOptionCodes(in bytes: [UInt8]) -> [UInt8] {
    Array(dhcpOptions(in: bytes).keys)
}

private func dhcpOptions(in bytes: [UInt8]) -> [UInt8: [UInt8]] {
    var options: [UInt8: [UInt8]] = [:]
    var codes: [UInt8] = []
    var index = 240
    while index < bytes.count {
        let code = bytes[index]
        index += 1
        if code == DHCPOptionCode.end.rawValue { break }
        if code == 0 { continue }
        guard index < bytes.count else { break }
        let length = Int(bytes[index])
        index += 1
        guard index + length <= bytes.count else { break }
        options[code] = Array(bytes[index..<(index + length)])
        index += length
        codes.append(code)
    }
    return options
}
