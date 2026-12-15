import DHCPToolAppCore

let networkInterfaceProviderTests: [TestCase] = [
    TestCase(name: "NetworkInterfaceProviderTests.keepsConfiguredEthernetWithoutCarrier") {
        let adapter = InterfaceCandidate(id: "en6", displayName: "USB Ethernet", ipv4: "192.168.8.1",
                                         subnetMask: "255.255.255.0", type: .ethernet, isActive: false)
        let result = try NetworkInterfaceProvider.filterCandidates([adapter])
        try expectEqual(result.first?.id, "en6@192.168.8.1")
    },
    TestCase(name: "NetworkInterfaceProviderTests.keepsActiveNonWifiIPv4Interfaces") {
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
    TestCase(name: "NetworkInterfaceProviderTests.includesUSBAdapterWhenSystemClassifiesItAsOther") {
        let candidates = [
            InterfaceCandidate(id: "en7", displayName: "AX88179A", ipv4: "10.10.10.100", subnetMask: "255.255.255.0", type: .other, isActive: true)
        ]

        let result = try NetworkInterfaceProvider.filterCandidates(candidates)

        try expectEqual(result.map(\.id), ["en7@10.10.10.100"])
        try expectEqual(result.first?.systemInterfaceId, "en7")
        try expectEqual(result.first?.isWired, true)
    },
    TestCase(name: "NetworkInterfaceProviderTests.includesPresentUSBAdapterWithoutIPv4UsingDefaultDHCPAddress") {
        let candidates = [
            InterfaceCandidate(id: "en7", displayName: "AX88179A", ipv4: nil, subnetMask: nil, type: .other, isActive: true)
        ]

        let result = try NetworkInterfaceProvider.filterCandidates(candidates)

        try expectEqual(result.map(\.id), ["en7@10.10.10.100"])
        try expectEqual(result.first?.systemInterfaceId, "en7")
        try expectEqual(result.first?.displayName, "AX88179A")
        try expectEqual(result.first?.ipv4Address.description, "10.10.10.100")
        try expectEqual(result.first?.subnetMask.description, "255.255.255.0")
        try expectEqual(result.first?.gatewayAddress, nil)
        try expectEqual(result.first?.dnsServers, [])
        try expectEqual(result.first?.isWired, true)
        try expectEqual(result.first?.isActive, true)
    },
    TestCase(name: "NetworkInterfaceProviderTests.doesNotSynthesizeDefaultAddressForHiddenEthernetAdapters") {
        let candidates = [
            InterfaceCandidate(
                id: "en3",
                displayName: "Ethernet Adapter (en3)",
                ipv4: nil,
                subnetMask: nil,
                type: .ethernet,
                isActive: true,
                isHiddenConfiguration: true
            )
        ]

        let result = try NetworkInterfaceProvider.filterCandidates(candidates)

        try expectEqual(result, [])
    },
    TestCase(name: "NetworkInterfaceProviderTests.doesNotSynthesizeDefaultAddressForLocalizedThunderboltAdapters") {
        let candidates = [
            InterfaceCandidate(id: "en1", displayName: "雷雳1", ipv4: nil, subnetMask: nil, type: .ethernet, isActive: true),
            InterfaceCandidate(id: "en2", displayName: "Thunderbolt 3", ipv4: nil, subnetMask: nil, type: .ethernet, isActive: true)
        ]

        let result = try NetworkInterfaceProvider.filterCandidates(candidates)

        try expectEqual(result, [])
    },
    TestCase(name: "NetworkInterfaceProviderTests.ignoresNonIPv4DNSWithoutDroppingInterface") {
        let candidates = [
            InterfaceCandidate(
                id: "en7",
                displayName: "AX88179A",
                ipv4: "10.10.10.100",
                subnetMask: "255.255.255.0",
                dnsServers: ["fe80::1%en0", "192.168.1.1", "fe80::1"],
                type: .ethernet,
                isActive: true
            )
        ]

        let result = try NetworkInterfaceProvider.filterCandidates(candidates)

        try expectEqual(result.map(\.id), ["en7@10.10.10.100"])
        try expectEqual(result.first?.dnsServers.map(\.description), ["192.168.1.1"])
    },
    TestCase(name: "NetworkInterfaceProviderTests.leavesDNSBlankWhenInterfaceDoesNotReportDNS") {
        let candidates = [
            InterfaceCandidate(
                id: "en7",
                displayName: "AX88179A",
                ipv4: "10.10.10.100",
                subnetMask: "255.255.255.0",
                dnsServers: [],
                type: .other,
                isActive: true
            )
        ]

        let result = try NetworkInterfaceProvider.filterCandidates(candidates)

        try expectEqual(result.map(\.id), ["en7@10.10.10.100"])
        try expectEqual(result.first?.dnsServers.map(\.description), [])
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
