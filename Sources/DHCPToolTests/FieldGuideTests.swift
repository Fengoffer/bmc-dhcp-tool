import DHCPToolAppCore
import DHCPToolShared
import Foundation

let fieldGuideTests: [TestCase] = [
    TestCase(name: "FieldGuideTests.showsPendingStepsBeforeLease") {
        let interface = NetworkInterface(
            id: "en5",
            displayName: "USB LAN",
            ipv4Address: try IPv4Address("10.10.10.100"),
            subnetMask: try IPv4Address("255.255.255.0"),
            isWired: true,
            isActive: true
        )

        let steps = FieldGuideBuilder.steps(
            selectedInterface: interface,
            startIPText: "10.10.10.101",
            endIPText: "10.10.10.120",
            poolRangeText: "可分配范围：10.10.10.101 - 10.10.10.120",
            status: .stopped,
            leases: [],
            errorMessage: nil
        )

        try expectEqual(steps.map(\.state), [.passed, .passed, .pending, .pending, .pending])
    },
    TestCase(name: "FieldGuideTests.showsReadyToOpenWhenLeaseExists") {
        let lease = DHCPLease(
            clientMacAddress: "3C:EC:EF:12:34:56",
            assignedAddress: try IPv4Address("10.10.10.101"),
            assignedAt: Date(timeIntervalSince1970: 100),
            expiresAt: Date(timeIntervalSince1970: 160),
            state: .acknowledged
        )

        let steps = FieldGuideBuilder.steps(
            selectedInterface: nil,
            startIPText: "",
            endIPText: "",
            poolRangeText: "请输入开始 IP",
            status: .running,
            leases: [lease],
            errorMessage: nil
        )

        try expectEqual(steps[2].state, .passed)
        try expectEqual(steps[3].detail, "已分配 1 个地址")
        try expectEqual(steps[4].detail, "可打开 10.10.10.101")
    }
]
