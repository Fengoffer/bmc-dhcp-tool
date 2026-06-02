import BMCDiscoveryCore
import DHCPToolShared

let discoveryAliasManagerTests: [TestCase] = [
    TestCase(name: "DiscoveryAliasManagerTests.plansAliasPerCommonSubnet") {
        let targets = [
            DiscoveryTarget(address: try IPv4Address("192.168.1.100"), label: "192.168.1.0/24"),
            DiscoveryTarget(address: try IPv4Address("192.168.1.101"), label: "192.168.1.0/24"),
            DiscoveryTarget(address: try IPv4Address("10.10.10.5"), label: "10.10.10.0/24")
        ]

        let aliases = DiscoveryAliasManager.aliases(for: targets)

        try expectEqual(aliases.map(\.address.description), ["10.10.10.1", "192.168.1.1"])
    },
    TestCase(name: "DiscoveryAliasManagerTests.appliesAndRemovesAliasesWithIfconfig") {
        let recorder = CommandRecorder()
        let manager = DiscoveryAliasManager { arguments in
            await recorder.append(arguments)
        }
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
    }
]

private actor CommandRecorder {
    private var recordedCommands: [[String]] = []

    func append(_ arguments: [String]) {
        recordedCommands.append(arguments)
    }

    func commands() -> [[String]] {
        recordedCommands
    }
}
