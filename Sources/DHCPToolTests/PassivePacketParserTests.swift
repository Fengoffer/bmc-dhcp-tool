import BMCDiscoveryCore
import DHCPToolShared

let passivePacketParserTests: [TestCase] = [
    TestCase(name: "PassivePacketParserTests.parsesArpAndIpLines") {
        let parser = PassivePacketParser()

        let arp = parser.parse(
            line: "16:41:01.123456 ARP, Request who-has 192.168.1.1 tell 192.168.1.20, length 46",
            interfaceId: "en5"
        )
        let ip = parser.parse(
            line: "16:41:02.123456 IP 10.10.10.50.623 > 10.10.10.100.50000: UDP, length 20",
            interfaceId: "en5"
        )

        try expectEqual(arp?.ipAddress.description, "192.168.1.20")
        try expectEqual(arp?.source, .passiveARP)
        try expectEqual(ip?.ipAddress.description, "10.10.10.50")
        try expectEqual(ip?.source, .passiveTraffic)
        try expectEqual(ip?.confidence, .medium)
        try expectEqual(ip?.serviceHint, nil)
    },
    TestCase(name: "PassivePacketParserTests.ignoresLocalAndBroadcastSources") {
        let parser = PassivePacketParser()

        let local = parser.parse(
            line: "16:41:02.123456 IP 10.10.10.100.50000 > 10.10.10.50.623: UDP, length 20",
            interfaceId: "en5",
            localAddress: try IPv4Address("10.10.10.100")
        )

        try expectEqual(local, nil)
    },
    TestCase(name: "PassivePacketParserTests.parsesArpReplyWithMacAddress") {
        let parser = PassivePacketParser()

        let reply = parser.parse(
            line: "16:41:03.123456 ARP, Reply 192.168.1.20 is-at 3c:ec:ef:12:34:56, length 28",
            interfaceId: "en5"
        )

        try expectEqual(reply?.ipAddress.description, "192.168.1.20")
        try expectEqual(reply?.macAddress, "3C:EC:EF:12:34:56")
        try expectEqual(reply?.source, .passiveARP)
    },
    TestCase(name: "PassivePacketWatcherTests.usesFocusedCaptureFilterWithEthernetHeaders") {
        let arguments = PassivePacketWatcher.captureArguments(interfaceId: "en5")

        try expect(arguments.contains("-e"), "Capture must include Ethernet headers so ARP MAC addresses are available")
        try expectEqual(arguments.last, "arp or udp port 623 or tcp port 80 or tcp port 443")
    },
    TestCase(name: "PassivePacketParserTests.parsesUdp623WithEthernetHeader") {
        let parser = PassivePacketParser()

        let result = parser.parse(
            line: "16:41:04.123456 3c:ec:ef:12:34:56 > aa:bb:cc:dd:ee:ff, ethertype IPv4 (0x0800), length 62: 10.10.10.50.623 > 10.10.10.100.50000: UDP, length 20",
            interfaceId: "en5",
            localAddress: try IPv4Address("10.10.10.100")
        )

        try expectEqual(result?.ipAddress.description, "10.10.10.50")
        try expectEqual(result?.source, .passiveTraffic)
        try expectEqual(result?.confidence, .medium)
        try expectEqual(result?.serviceHint, nil)
    }
]
