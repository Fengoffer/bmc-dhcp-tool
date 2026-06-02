import DHCPToolAppCore
import DHCPToolShared
import Foundation

let diagnosticsExporterTests: [TestCase] = [
    TestCase(name: "DiagnosticsExporterTests.rendersUsefulMarkdown") {
        let interface = NetworkInterface(
            id: "en5",
            displayName: "USB LAN",
            ipv4Address: try IPv4Address("10.10.10.100"),
            subnetMask: try IPv4Address("255.255.255.0"),
            isWired: true,
            isActive: true
        )
        let lease = DHCPLease(
            clientMacAddress: "3C:EC:EF:12:34:56",
            assignedAddress: try IPv4Address("10.10.10.101"),
            assignedAt: Date(timeIntervalSince1970: 100),
            expiresAt: Date(timeIntervalSince1970: 160),
            state: .acknowledged
        )
        let snapshot = DiagnosticsSnapshot(
            generatedAt: Date(timeIntervalSince1970: 1000),
            osVersion: "macOS 15.0",
            helperStatus: "enabled",
            interfaces: [interface],
            selectedInterface: interface,
            startIPText: "10.10.10.101",
            endIPText: "10.10.10.120",
            poolRangeText: "可分配范围：10.10.10.101 - 10.10.10.120",
            serviceStatus: .running,
            preflightStatusText: "启动前检查通过",
            leases: [lease],
            logs: ["DHCP 服务已启动"]
        )

        let markdown = DiagnosticsExporter.renderMarkdown(snapshot)

        try expect(markdown.contains("# DHCP 工具诊断包"), "Missing title")
        try expect(markdown.contains("Helper 状态：enabled"), "Missing helper status")
        try expect(markdown.contains("USB LAN · en5 · 10.10.10.100"), "Missing selected interface")
        try expect(markdown.contains("3C:EC:EF:12:34:56 -> 10.10.10.101"), "Missing lease")
        try expect(markdown.contains("DHCP 服务已启动"), "Missing logs")
    }
]
