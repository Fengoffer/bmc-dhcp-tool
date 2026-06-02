import DHCPServerCore
import DHCPToolShared

let dhcpServiceRunnerTests: [TestCase] = [
    TestCase(name: "DHCPServiceRunnerTests.runnerEmitsLeaseAndLogForDiscoverPacket") {
        let config = DHCPConfig(
            interfaceId: "en5",
            serverAddress: try IPv4Address("192.168.8.1"),
            subnetMask: try IPv4Address("255.255.255.0"),
            poolStart: try IPv4Address("192.168.8.50"),
            poolEnd: try IPv4Address("192.168.8.254")
        )
        let discover = DHCPPacket(
            op: 1,
            transactionId: 0x01020304,
            clientHardwareAddress: [0x3c, 0xec, 0xef, 0x12, 0x34, 0x56],
            yourIPAddress: IPv4Address(rawValue: 0),
            serverIPAddress: IPv4Address(rawValue: 0),
            options: [DHCPOptionCode.messageType.rawValue: [DHCPMessageType.discover.rawValue]]
        ).encode()
        let transport = FakeDHCPTransport(inboundPackets: [discover])
        let runner = DHCPServiceRunner(config: config, transport: transport)

        var events: [HelperEvent] = []
        await runner.start { event in
            events.append(event)
        }
        await runner.stop()

        try expect(events.contains(.statusChanged(.running)), "Runner did not emit running status")
        try expect(events.contains(.logEvent("收到 Discover：3C:EC:EF:12:34:56")), "Runner did not emit Discover log")
        try expect(events.contains(.logEvent("已发送 Offer：3C:EC:EF:12:34:56 -> 192.168.8.50")), "Runner did not emit Offer log")
        try expectEqual(transport.sentPackets.count, 1)
    },
    TestCase(name: "DHCPServiceRunnerTests.runnerEmitsAckAndNakLogs") {
        let config = DHCPConfig(
            interfaceId: "en5",
            serverAddress: try IPv4Address("192.168.8.1"),
            subnetMask: try IPv4Address("255.255.255.0"),
            poolStart: try IPv4Address("192.168.8.50"),
            poolEnd: try IPv4Address("192.168.8.60")
        )
        let request = DHCPPacket(
            op: 1,
            transactionId: 0x01020305,
            clientHardwareAddress: [0x3c, 0xec, 0xef, 0x12, 0x34, 0x57],
            yourIPAddress: IPv4Address(rawValue: 0),
            serverIPAddress: IPv4Address(rawValue: 0),
            options: [
                DHCPOptionCode.messageType.rawValue: [DHCPMessageType.request.rawValue],
                DHCPOptionCode.requestedIPAddress.rawValue: [192, 168, 8, 50]
            ]
        ).encode()
        let staleRequest = DHCPPacket(
            op: 1,
            transactionId: 0x01020306,
            clientHardwareAddress: [0x3c, 0xec, 0xef, 0x12, 0x34, 0x58],
            yourIPAddress: IPv4Address(rawValue: 0),
            serverIPAddress: IPv4Address(rawValue: 0),
            options: [
                DHCPOptionCode.messageType.rawValue: [DHCPMessageType.request.rawValue],
                DHCPOptionCode.requestedIPAddress.rawValue: [192, 168, 8, 200]
            ]
        ).encode()
        let transport = FakeDHCPTransport(inboundPackets: [request, staleRequest])
        let runner = DHCPServiceRunner(config: config, transport: transport)

        var events: [HelperEvent] = []
        await runner.start { event in
            events.append(event)
        }
        await runner.stop()

        try expect(events.contains(.logEvent("已发送 ACK：3C:EC:EF:12:34:57 -> 192.168.8.50")), "Runner did not emit ACK log")
        try expect(events.contains(.logEvent("已发送 NAK：3C:EC:EF:12:34:58，请求地址 192.168.8.200 不在地址池内")), "Runner did not emit NAK log")
        try expectEqual(transport.sentPackets.count, 2)
    }
]

private final class FakeDHCPTransport: DHCPTransport {
    var inboundPackets: [[UInt8]]
    var sentPackets: [[UInt8]] = []

    init(inboundPackets: [[UInt8]]) {
        self.inboundPackets = inboundPackets
    }

    func open(interfaceId: String) throws {}

    func receive() async throws -> [UInt8]? {
        inboundPackets.isEmpty ? nil : inboundPackets.removeFirst()
    }

    func send(_ packet: [UInt8]) throws {
        sentPackets.append(packet)
    }

    func close() {}
}
