import BMCDiscoveryCore
import DHCPToolShared
import Foundation

let discoveryAliasManagerTests: [TestCase] = [
    TestCase(name: "DiscoveryAliasManagerTests.plansAliasPerCommonSubnet") {
        let targets = [
            DiscoveryTarget(address: try IPv4Address("192.168.1.100"), label: "192.168.1.0/24"),
            DiscoveryTarget(address: try IPv4Address("192.168.1.101"), label: "192.168.1.0/24"),
            DiscoveryTarget(address: try IPv4Address("10.10.10.5"), label: "10.10.10.0/24")
        ]

        let aliases = DiscoveryAliasManager.aliases(for: targets)

        try expectEqual(aliases.map(\.address.description), ["10.10.10.5", "192.168.1.101"])
        try expect(!aliases.contains { $0.address.description.hasSuffix(".1") }, "Temporary aliases must not default to the common BMC address .1")
    },
    TestCase(name: "DiscoveryAliasManagerTests.appliesAndRemovesAliasesWithIfconfig") {
        let recorder = CommandRecorder()
        let manager = DiscoveryAliasManager(
            occupancyProbe: { _, _ in false },
            commandRunner: { arguments in
                await recorder.append(arguments)
            }
        )
        let aliases = [
            DiscoveryInterfaceAlias(address: try IPv4Address("192.168.1.1"), subnetMask: try IPv4Address("255.255.255.0"))
        ]

        try await manager.apply(aliases: aliases, interfaceId: "en7")
        try await manager.remove(aliases: aliases, interfaceId: "en7")

        let commands = await recorder.commands()
        try expectEqual(commands, [
            ["en7", "alias", "192.168.1.1", "255.255.255.0"],
            ["en7", "-alias", "192.168.1.1"]
        ])
    },
    TestCase(name: "DiscoveryAliasManagerTests.partialApplyFailureRollsBackOnlySuccessfulAliasesInReverse") {
        let recorder = CommandRecorder()
        let manager = DiscoveryAliasManager(
            occupancyProbe: { _, _ in false },
            commandRunner: { arguments in
                await recorder.append(arguments)
                if arguments.contains("10.10.10.2"), arguments.contains("alias") {
                    throw DiscoveryAliasManagerTestError.commandFailed
                }
            }
        )
        let aliases = [
            DiscoveryInterfaceAlias(address: try IPv4Address("192.168.1.2"), subnetMask: try IPv4Address("255.255.255.0")),
            DiscoveryInterfaceAlias(address: try IPv4Address("10.10.10.2"), subnetMask: try IPv4Address("255.255.255.0"))
        ]

        var didThrow = false
        do {
            try await manager.apply(aliases: aliases, interfaceId: "en7")
        } catch {
            didThrow = true
        }

        try expect(didThrow, "The failed alias command must be surfaced")
        let commands = await recorder.commands()
        try expectEqual(commands, [
            ["en7", "alias", "192.168.1.2", "255.255.255.0"],
            ["en7", "alias", "10.10.10.2", "255.255.255.0"],
            ["en7", "-alias", "192.168.1.2"]
        ])
    },
    TestCase(name: "DiscoveryAliasManagerTests.skipsOccupiedAliasAndReturnsOnlyAppliedAlias") {
        let recorder = CommandRecorder()
        let occupiedAlias = DiscoveryInterfaceAlias(
            address: try IPv4Address("192.168.1.2"),
            subnetMask: try IPv4Address("255.255.255.0")
        )
        let availableAlias = DiscoveryInterfaceAlias(
            address: try IPv4Address("10.10.10.2"),
            subnetMask: try IPv4Address("255.255.255.0")
        )
        let manager = DiscoveryAliasManager(
            occupancyProbe: { address, _ in
                address == occupiedAlias.address
            },
            commandRunner: { arguments in
                await recorder.append(arguments)
            }
        )

        let applied = try await manager.apply(
            aliases: [occupiedAlias, availableAlias],
            interfaceId: "en7"
        )

        try expectEqual(applied, [availableAlias])
        try await expectEqual(recorder.commands(), [
            ["en7", "alias", "10.10.10.2", "255.255.255.0"]
        ])
    }
]

private enum DiscoveryAliasManagerTestError: Error {
    case commandFailed
}

private actor CommandRecorder {
    private var recordedCommands: [[String]] = []

    func append(_ arguments: [String]) {
        recordedCommands.append(arguments)
    }

    func commands() -> [[String]] {
        recordedCommands
    }
}
