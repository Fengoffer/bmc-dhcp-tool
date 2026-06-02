import DHCPToolAppCore

let networkInterfaceProviderTests: [TestCase] = [
    TestCase(name: "NetworkInterfaceProviderTests.keepsOnlyActiveWiredIPv4Interfaces") {
        let candidates = [
            InterfaceCandidate(id: "en0", displayName: "Wi-Fi", ipv4: "192.168.1.10", subnetMask: "255.255.255.0", gateway: "192.168.1.1", dnsServers: ["192.168.1.1"], type: .wifi, isActive: true),
            InterfaceCandidate(id: "en5", displayName: "USB 10/100/1000 LAN", ipv4: "192.168.8.1", subnetMask: "255.255.255.0", gateway: "192.168.8.1", dnsServers: ["192.168.8.1", "8.8.8.8"], type: .ethernet, isActive: true),
            InterfaceCandidate(id: "en6", displayName: "Disconnected LAN", ipv4: nil, subnetMask: nil, type: .ethernet, isActive: false)
        ]

        let result = try NetworkInterfaceProvider.filterCandidates(candidates)

        try expectEqual(result.map(\.id), ["en5@192.168.8.1"])
        try expectEqual(result.map(\.systemInterfaceId), ["en5"])
        try expectEqual(result.first?.displayName, "USB 10/100/1000 LAN")
        try expectEqual(result.first?.gatewayAddress?.description, "192.168.8.1")
        try expectEqual(result.first?.dnsServers.map(\.description), ["192.168.8.1", "8.8.8.8"])
    },
    TestCase(name: "NetworkInterfaceProviderTests.createsDistinctSelectionsForMultipleIPv4AddressesOnOneInterface") {
        let candidates = [
            InterfaceCandidate(id: "en5", displayName: "USB 10/100/1000 LAN", ipv4: "10.10.10.100", subnetMask: "255.255.255.0", gateway: "10.10.10.1", dnsServers: ["10.10.10.1"], type: .ethernet, isActive: true),
            InterfaceCandidate(id: "en5", displayName: "USB 10/100/1000 LAN", ipv4: "192.168.8.1", subnetMask: "255.255.255.0", gateway: "192.168.8.1", dnsServers: ["192.168.8.1"], type: .ethernet, isActive: true)
        ]

        let result = try NetworkInterfaceProvider.filterCandidates(candidates)

        try expectEqual(result.map(\.id), ["en5@10.10.10.100", "en5@192.168.8.1"])
        try expectEqual(result.map(\.systemInterfaceId), ["en5", "en5"])
        try expectEqual(result.map(\.ipv4Address.description), ["10.10.10.100", "192.168.8.1"])
    }
]
