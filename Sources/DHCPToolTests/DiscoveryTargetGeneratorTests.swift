import BMCDiscoveryCore

let discoveryTargetGeneratorTests: [TestCase] = [
    TestCase(name: "DiscoveryTargetGeneratorTests.generatesCommonBMCSubnetsInOrder") {
        let targets = try DiscoveryTargetGenerator.commonBMCTargets(maxTargets: 4096)

        try expectEqual(targets.first?.address.description, "192.168.0.1")
        try expect(targets.contains { $0.address.description == "192.168.1.100" }, "Expected 192.168.1.100 in common targets")
        try expect(targets.contains { $0.address.description == "10.10.10.254" }, "Expected 10.10.10.254 in common targets")
        try expect(targets.count <= 4096, "Target count must stay under safety cap")
    },
    TestCase(name: "DiscoveryTargetGeneratorTests.rejectsTooSmallSafetyLimit") {
        try expectThrows(DiscoveryTargetError.tooManyTargets(limit: 10, actual: 2032)) {
            _ = try DiscoveryTargetGenerator.commonBMCTargets(maxTargets: 10)
        }
    }
]
