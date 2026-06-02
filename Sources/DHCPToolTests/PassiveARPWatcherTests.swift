import BMCDiscoveryCore

let passiveARPWatcherTests: [TestCase] = [
    TestCase(name: "PassiveARPWatcherTests.parsesInterfaceScopedArpEntries") {
        let output = """
        ? (10.10.10.1) at aa:bb:cc:dd:ee:ff on en5 ifscope [ethernet]
        ? (192.168.1.20) at 3c:ec:ef:12:34:56 on en5 ifscope [ethernet]
        ? (192.168.1.21) at (incomplete) on en5 ifscope [ethernet]
        ? (192.168.1.22) at 00:11:22:33:44:55 on en0 ifscope [ethernet]
        """
        let watcher = PassiveARPWatcher(snapshotReader: { _ in output })

        let results = await watcher.snapshot(interfaceId: "en5")

        try expectEqual(results.map { $0.ipAddress.description }, ["10.10.10.1", "192.168.1.20"])
        try expectEqual(results.map(\.macAddress), ["AA:BB:CC:DD:EE:FF", "3C:EC:EF:12:34:56"])
        try expect(results.allSatisfy { $0.source == .passiveARP }, "Results should be tagged as passive ARP")
        try expect(results.allSatisfy { $0.confidence == .high }, "Passive ARP entries should be high confidence")
    },
    TestCase(name: "PassiveARPWatcherTests.ignoresMalformedArpLines") {
        let output = """
        invalid line
        ? (not-an-ip) at aa:bb:cc:dd:ee:ff on en5 ifscope [ethernet]
        ? (192.168.1.10) at bad-mac on en5 ifscope [ethernet]
        """
        let watcher = PassiveARPWatcher(snapshotReader: { _ in output })

        let results = await watcher.snapshot(interfaceId: "en5")

        try expectEqual(results.count, 0)
    }
]
