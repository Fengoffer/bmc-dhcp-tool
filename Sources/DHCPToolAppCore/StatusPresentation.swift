import DHCPToolShared
import Foundation

public enum PresentationTone: Equatable, Sendable {
    case neutral
    case progress
    case success
    case warning
    case danger
}

public struct ServiceStatusPresentation: Equatable, Sendable {
    public let title: String
    public let detail: String
    public let symbolName: String
    public let tone: PresentationTone

    public init(status: ServiceStatus) {
        switch status {
        case .stopped:
            self.title = "未运行"
            self.detail = "等待启动 DHCP"
            self.symbolName = "power"
            self.tone = .neutral
        case .starting:
            self.title = "启动中"
            self.detail = "正在准备后台服务"
            self.symbolName = "bolt.horizontal"
            self.tone = .progress
        case .running:
            self.title = "运行中"
            self.detail = "DHCP 服务正在监听"
            self.symbolName = "antenna.radiowaves.left.and.right"
            self.tone = .success
        case .stopping:
            self.title = "停止中"
            self.detail = "正在释放本机状态"
            self.symbolName = "pause.circle"
            self.tone = .warning
        case .error:
            self.title = "错误"
            self.detail = "需要处理后重试"
            self.symbolName = "exclamationmark.triangle"
            self.tone = .danger
        }
    }
}
