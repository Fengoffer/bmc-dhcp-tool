import DHCPToolShared
import Foundation

public struct DiscoveryTarget: Equatable, Sendable {
    public let address: IPv4Address
    public let label: String

    public init(address: IPv4Address, label: String) {
        self.address = address
        self.label = label
    }
}

public enum DiscoveryTargetError: Error, Equatable, LocalizedError, Sendable {
    case tooManyTargets(limit: Int, actual: Int)

    public var errorDescription: String? {
        switch self {
        case .tooManyTargets(let limit, let actual):
            return "扫描目标过多：\(actual)，上限 \(limit)"
        }
    }
}

public enum DiscoveryTargetGenerator {
    private static let commonSubnets: [(prefix: String, label: String)] = [
        ("192.168.0", "192.168.0.0/24"),
        ("192.168.1", "192.168.1.0/24"),
        ("192.168.2", "192.168.2.0/24"),
        ("192.168.100", "192.168.100.0/24"),
        ("192.168.254", "192.168.254.0/24"),
        ("10.10.10", "10.10.10.0/24"),
        ("10.0.0", "10.0.0.0/24"),
        ("172.16.0", "172.16.0.0/24")
    ]

    public static func commonBMCTargets(maxTargets: Int = 4096) throws -> [DiscoveryTarget] {
        let targets = try commonSubnets.flatMap { subnet in
            try (1...254).map { host in
                DiscoveryTarget(address: try IPv4Address("\(subnet.prefix).\(host)"), label: subnet.label)
            }
        }
        guard targets.count <= maxTargets else {
            throw DiscoveryTargetError.tooManyTargets(limit: maxTargets, actual: targets.count)
        }
        return targets
    }
}
