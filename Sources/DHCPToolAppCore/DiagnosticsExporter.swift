import Foundation
import DHCPToolShared

public struct DiagnosticsSnapshot: Equatable, Sendable {
    public let generatedAt: Date
    public let osVersion: String
    public let helperStatus: String
    public let interfaces: [NetworkInterface]
    public let selectedInterface: NetworkInterface?
    public let startIPText: String
    public let endIPText: String
    public let subnetMaskText: String
    public let gatewayText: String
    public let dnsText: String
    public let poolRangeText: String
    public let serviceStatus: ServiceStatus
    public let preflightStatusText: String
    public let leases: [DHCPLease]
    public let logs: [String]

    public init(
        generatedAt: Date,
        osVersion: String,
        helperStatus: String,
        interfaces: [NetworkInterface],
        selectedInterface: NetworkInterface?,
        startIPText: String,
        endIPText: String,
        subnetMaskText: String = "",
        gatewayText: String = "",
        dnsText: String = "",
        poolRangeText: String,
        serviceStatus: ServiceStatus,
        preflightStatusText: String,
        leases: [DHCPLease],
        logs: [String]
    ) {
        self.generatedAt = generatedAt
        self.osVersion = osVersion
        self.helperStatus = helperStatus
        self.interfaces = interfaces
        self.selectedInterface = selectedInterface
        self.startIPText = startIPText
        self.endIPText = endIPText
        self.subnetMaskText = subnetMaskText
        self.gatewayText = gatewayText
        self.dnsText = dnsText
        self.poolRangeText = poolRangeText
        self.serviceStatus = serviceStatus
        self.preflightStatusText = preflightStatusText
        self.leases = leases
        self.logs = logs
    }
}

public protocol HelperStatusProviding {
    func helperStatusDescription() -> String
}

extension HelperRegistration: HelperStatusProviding {
    public func helperStatusDescription() -> String {
        switch currentStatus {
        case .enabled:
            return "enabled"
        case .notRegistered:
            return "notRegistered"
        case .notFound:
            return "notFound"
        case .requiresApproval:
            return "requiresApproval"
        case .unknown:
            return "unknown"
        }
    }
}

public enum DiagnosticsExporter {
    public static func renderMarkdown(_ snapshot: DiagnosticsSnapshot) -> String {
        let formatter = ISO8601DateFormatter()
        var lines: [String] = []
        lines.append("# DHCP 工具诊断包")
        lines.append("")
        lines.append("- 生成时间：\(formatter.string(from: snapshot.generatedAt))")
        lines.append("- macOS：\(snapshot.osVersion)")
        lines.append("- Helper 状态：\(snapshot.helperStatus)")
        lines.append("- DHCP 状态：\(snapshot.serviceStatus.displayText)")
        lines.append("- 启动前检查：\(snapshot.preflightStatusText)")
        lines.append("")
        lines.append("## 当前配置")
        lines.append("")
        lines.append("- 选中网卡：\(snapshot.selectedInterface.map { "\($0.displayName) · \($0.systemInterfaceId) · \($0.ipv4Address)" } ?? "未选择")")
        lines.append("- 起始地址：\(snapshot.startIPText)")
        lines.append("- 结束地址：\(snapshot.endIPText)")
        lines.append("- 子网掩码：\(snapshot.subnetMaskText)")
        lines.append("- 网关：\(snapshot.gatewayText.isEmpty ? "未下发" : snapshot.gatewayText)")
        lines.append("- DNS：\(snapshot.dnsText.isEmpty ? "未下发" : snapshot.dnsText)")
        lines.append("- 地址池：\(snapshot.poolRangeText)")
        lines.append("")
        lines.append("## 网卡列表")
        lines.append("")
        for item in snapshot.interfaces {
            lines.append("- \(item.displayName) · \(item.systemInterfaceId) · \(item.ipv4Address) / \(item.subnetMask) · wired=\(item.isWired) active=\(item.isActive)")
        }
        if snapshot.interfaces.isEmpty {
            lines.append("- 未发现可用于 DHCP 的有线网卡")
        }
        lines.append("")
        lines.append("## 租约")
        lines.append("")
        for lease in snapshot.leases {
            let details = [
                lease.bmcHint.map { "BMC=\($0)" },
                lease.hostName.map { "host=\($0)" },
                lease.vendorClassIdentifier.map { "vendorClass=\($0)" }
            ].compactMap { $0 }.joined(separator: " · ")
            let suffix = details.isEmpty ? "" : " · \(details)"
            lines.append("- \(lease.clientMacAddress) -> \(lease.assignedAddress) · \(lease.state.rawValue) · \(formatter.string(from: lease.assignedAt))\(suffix)")
        }
        if snapshot.leases.isEmpty {
            lines.append("- 暂无租约")
        }
        lines.append("")
        lines.append("## 运行日志")
        lines.append("")
        for log in snapshot.logs {
            lines.append("- \(log)")
        }
        if snapshot.logs.isEmpty {
            lines.append("- 暂无日志")
        }
        lines.append("")
        return lines.joined(separator: "\n")
    }

    public static func write(_ snapshot: DiagnosticsSnapshot, to url: URL) throws {
        try renderMarkdown(snapshot).write(to: url, atomically: true, encoding: .utf8)
    }
}

extension ServiceStatus {
    fileprivate var displayText: String {
        switch self {
        case .stopped:
            return "stopped"
        case .starting:
            return "starting"
        case .running:
            return "running"
        case .stopping:
            return "stopping"
        case .error(let message):
            return "error: \(message)"
        }
    }
}
