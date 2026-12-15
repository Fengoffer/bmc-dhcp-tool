import DHCPToolShared
import Foundation

public enum BMCDiscoveryCorePackage {
    public static let isLinked = true
}

public enum DiscoveryConfidence: Int, Codable, Comparable, Sendable {
    case low = 1
    case medium = 2
    case high = 3

    public static func < (lhs: DiscoveryConfidence, rhs: DiscoveryConfidence) -> Bool {
        lhs.rawValue < rhs.rawValue
    }

    public var displayName: String {
        switch self {
        case .low: return "低"
        case .medium: return "中"
        case .high: return "高"
        }
    }
}

public enum DiscoverySource: Equatable, Codable, Sendable {
    case passiveARP
    case passiveTraffic
    case dhcpHint
    case tcpPort(Int)
    case udpPort(Int)

    public var displayName: String {
        switch self {
        case .passiveARP: return "被动 ARP"
        case .passiveTraffic: return "被动流量"
        case .dhcpHint: return "DHCP 线索"
        case .tcpPort(80): return "HTTP 响应"
        case .tcpPort(443): return "HTTPS 响应"
        case .tcpPort(623): return "IPMI 端口"
        case .tcpPort(let port): return "端口 \(port) 响应"
        case .udpPort(623): return "IPMI RMCP 响应"
        case .udpPort(let port): return "UDP \(port) 响应"
        }
    }
}

public struct DiscoveryResult: Identifiable, Equatable, Codable, Sendable {
    public var id: String { ipAddress.description }
    public let ipAddress: IPv4Address
    public let macAddress: String?
    public let source: DiscoverySource
    public let confidence: DiscoveryConfidence
    public let lastSeenAt: Date
    public let notes: String
    public let serviceHint: String?

    public init(
        ipAddress: IPv4Address,
        macAddress: String?,
        source: DiscoverySource,
        confidence: DiscoveryConfidence,
        lastSeenAt: Date,
        notes: String,
        serviceHint: String? = nil
    ) {
        self.ipAddress = ipAddress
        self.macAddress = macAddress
        self.source = source
        self.confidence = confidence
        self.lastSeenAt = lastSeenAt
        self.notes = notes
        self.serviceHint = serviceHint
    }
}

public enum DiscoveryRunStatus: Equatable, Sendable {
    case stopped
    case listening
    case scanning(String)
    case completed
    case error(String)
}
