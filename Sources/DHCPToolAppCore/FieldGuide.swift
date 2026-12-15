import Foundation
import DHCPToolShared

public struct FieldGuideStep: Identifiable, Equatable, Sendable {
    public enum State: String, Equatable, Sendable {
        case pending
        case passed
        case warning
        case failed
    }

    public let id: String
    public let title: String
    public let detail: String
    public let state: State

    public init(id: String, title: String, detail: String, state: State) {
        self.id = id
        self.title = title
        self.detail = detail
        self.state = state
    }
}

public enum FieldGuideBuilder {
    public static func steps(
        selectedInterface: NetworkInterface?,
        startIPText: String,
        endIPText: String,
        poolRangeText: String,
        status: ServiceStatus,
        leases: [DHCPLease],
        errorMessage: String?
    ) -> [FieldGuideStep] {
        [
            interfaceStep(selectedInterface),
            poolStep(startIPText: startIPText, endIPText: endIPText, poolRangeText: poolRangeText),
            serviceStep(status: status, errorMessage: errorMessage),
            leaseStep(leases: leases),
            openBMCSuggestionStep(leases: leases)
        ]
    }

    private static func interfaceStep(_ selectedInterface: NetworkInterface?) -> FieldGuideStep {
        guard let selectedInterface else {
            return FieldGuideStep(id: "interface", title: "选择网络接口", detail: "请选择连接 BMC 管理口的网卡或 USB 扩展坞接口", state: .failed)
        }
        return FieldGuideStep(
            id: "interface",
            title: "选择网络接口",
            detail: "\(selectedInterface.displayName) · \(selectedInterface.systemInterfaceId) · \(selectedInterface.ipv4Address)",
            state: .passed
        )
    }

    private static func poolStep(startIPText: String, endIPText: String, poolRangeText: String) -> FieldGuideStep {
        let hasStart = !startIPText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hasEnd = !endIPText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let isAvailable = poolRangeText.hasPrefix("可分配范围")
        if hasStart, hasEnd, isAvailable {
            return FieldGuideStep(id: "pool", title: "设置地址池", detail: poolRangeText, state: .passed)
        }
        return FieldGuideStep(id: "pool", title: "设置地址池", detail: poolRangeText, state: hasStart || hasEnd ? .warning : .pending)
    }

    private static func serviceStep(status: ServiceStatus, errorMessage: String?) -> FieldGuideStep {
        switch status {
        case .running:
            return FieldGuideStep(id: "service", title: "启动 DHCP", detail: "DHCP 服务正在运行", state: .passed)
        case .starting:
            return FieldGuideStep(id: "service", title: "启动 DHCP", detail: "正在启动 DHCP 服务", state: .pending)
        case .stopping:
            return FieldGuideStep(id: "service", title: "启动 DHCP", detail: "正在停止 DHCP 服务", state: .pending)
        case .error:
            return FieldGuideStep(id: "service", title: "启动 DHCP", detail: errorMessage ?? "DHCP 服务错误", state: .failed)
        case .stopped:
            return FieldGuideStep(id: "service", title: "启动 DHCP", detail: "点击启动 DHCP 后等待 BMC 获取地址", state: .pending)
        }
    }

    private static func leaseStep(leases: [DHCPLease]) -> FieldGuideStep {
        guard !leases.isEmpty else {
            return FieldGuideStep(id: "lease", title: "观察 BMC 地址", detail: "等待 BMC 发送 DHCP 请求", state: .pending)
        }
        return FieldGuideStep(id: "lease", title: "观察 BMC 地址", detail: "已分配 \(leases.count) 个地址", state: .passed)
    }

    private static func openBMCSuggestionStep(leases: [DHCPLease]) -> FieldGuideStep {
        guard let firstLease = leases.sorted(by: { $0.assignedAddress < $1.assignedAddress }).first else {
            return FieldGuideStep(id: "open", title: "打开 BMC", detail: "分配到地址后点击表格里的“打开”", state: .pending)
        }
        return FieldGuideStep(id: "open", title: "打开 BMC", detail: "可打开 \(firstLease.assignedAddress.description)", state: .passed)
    }
}
