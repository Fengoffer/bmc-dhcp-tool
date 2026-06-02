import Foundation
import DHCPToolAppCore
import DHCPToolShared

let helperEventHandlingTests: [TestCase] = [
    TestCase(name: "HelperEventHandlingTests.leaseEventAddsLeaseToViewModel") {
        let viewModel = await MainActor.run {
            AppViewModel(
                interfaceProvider: EmptyInterfaceProvider(),
                helperClient: LocalDevelopmentHelperClient()
            )
        }
        let lease = DHCPLease(
            clientMacAddress: "3C:EC:EF:12:34:56",
            assignedAddress: try IPv4Address("192.168.8.50"),
            assignedAt: Date(timeIntervalSince1970: 100),
            expiresAt: Date(timeIntervalSince1970: 3700),
            state: .acknowledged
        )

        await MainActor.run {
            viewModel.handle(event: .leaseAssigned(lease))
        }

        try await MainActor.run {
            try expectEqual(viewModel.leases, [lease])
        }
    }
]

private struct EmptyInterfaceProvider: NetworkInterfaceProviding {
    func wiredIPv4Interfaces() throws -> [NetworkInterface] {
        []
    }
}

