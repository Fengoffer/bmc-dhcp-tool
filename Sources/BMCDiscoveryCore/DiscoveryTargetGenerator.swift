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

    public static func commonBMCTargets(
        preferredAddress: IPv4Address? = nil,
        maxTargets: Int = 4096
    ) throws -> [DiscoveryTarget] {
        var subnets = commonSubnets
        if let preferredAddress {
            let raw = preferredAddress.rawValue
            let prefix = "\((raw >> 24) & 0xff).\((raw >> 16) & 0xff).\((raw >> 8) & 0xff)"
            let preferredSubnet = (prefix: prefix, label: "\(prefix).0/24")
            subnets.removeAll { $0.prefix == prefix }
            subnets.insert(preferredSubnet, at: 0)
        }

        let targets = try subnets.flatMap { subnet in
            try (1...254).compactMap { host -> DiscoveryTarget? in
                let address = try IPv4Address("\(subnet.prefix).\(host)")
                guard address != preferredAddress else { return nil }
                return DiscoveryTarget(address: address, label: subnet.label)
            }
        }
        guard targets.count <= maxTargets else {
            throw DiscoveryTargetError.tooManyTargets(limit: maxTargets, actual: targets.count)
        }
        return targets
    }
}
