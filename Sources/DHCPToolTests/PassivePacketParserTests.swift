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
    },
    TestCase(name: "PassivePacketParserTests.ignoresLocalAndBroadcastSources") {
        let parser = PassivePacketParser()

        let local = parser.parse(
            line: "16:41:02.123456 IP 10.10.10.100.50000 > 10.10.10.50.623: UDP, length 20",
            interfaceId: "en5",
            localAddress: try IPv4Address("10.10.10.100")
        )

        try expectEqual(local, nil)
    }
]
