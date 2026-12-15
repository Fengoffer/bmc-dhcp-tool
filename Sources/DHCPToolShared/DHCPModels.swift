import Foundation

public enum DHCPToolSharedPackage {
    public static let isLinked = true
}

public struct NetworkInterface: Codable, Hashable, Identifiable, Sendable {
    public let id: String
    public let systemInterfaceId: String
    public let displayName: String
    public let ipv4Address: IPv4Address
    public let subnetMask: IPv4Address
    public let gatewayAddress: IPv4Address?
    public let dnsServers: [IPv4Address]
    public let isWired: Bool
    public let isActive: Bool

    public init(
        id: String,
        systemInterfaceId: String? = nil,
        displayName: String,
        ipv4Address: IPv4Address,
        subnetMask: IPv4Address,
        gatewayAddress: IPv4Address? = nil,
        dnsServers: [IPv4Address] = [],
        isWired: Bool,
        isActive: Bool
    ) {
        self.id = id
        self.systemInterfaceId = systemInterfaceId ?? id
        self.displayName = displayName
        self.ipv4Address = ipv4Address
        self.subnetMask = subnetMask
        self.gatewayAddress = gatewayAddress
        self.dnsServers = dnsServers
        self.isWired = isWired
        self.isActive = isActive
    }
}

public struct DHCPConfig: Codable, Equatable, Sendable {
    public let interfaceId: String
    public let serverAddress: IPv4Address
    public let subnetMask: IPv4Address
    public let poolStart: IPv4Address
    public let poolEnd: IPv4Address
    public let leaseDurationSeconds: TimeInterval
    /// Local disconnect policy. DHCP option 51 always carries a positive duration.
    public let releaseOnDisconnect: Bool
    public let routerAddress: IPv4Address?
    public let dnsServers: [IPv4Address]

    public init(
        interfaceId: String,
        serverAddress: IPv4Address,
        subnetMask: IPv4Address,
        poolStart: IPv4Address,
        poolEnd: IPv4Address,
        leaseDurationSeconds: TimeInterval = 3600,
        releaseOnDisconnect: Bool = false,
        routerAddress: IPv4Address? = nil,
        dnsServers: [IPv4Address] = []
    ) {
        self.interfaceId = interfaceId
        self.serverAddress = serverAddress
        self.subnetMask = subnetMask
        self.poolStart = poolStart
        self.poolEnd = poolEnd
        self.leaseDurationSeconds = leaseDurationSeconds
        self.releaseOnDisconnect = releaseOnDisconnect
        self.routerAddress = routerAddress
        self.dnsServers = dnsServers
    }

    private enum CodingKeys: String, CodingKey {
        case interfaceId
        case serverAddress
        case subnetMask
        case poolStart
        case poolEnd
        case leaseDurationSeconds
        case releaseOnDisconnect
        case routerAddress
        case dnsServers
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        interfaceId = try container.decode(String.self, forKey: .interfaceId)
        serverAddress = try container.decode(IPv4Address.self, forKey: .serverAddress)
        subnetMask = try container.decode(IPv4Address.self, forKey: .subnetMask)
        poolStart = try container.decode(IPv4Address.self, forKey: .poolStart)
        poolEnd = try container.decode(IPv4Address.self, forKey: .poolEnd)
        leaseDurationSeconds = try container.decodeIfPresent(TimeInterval.self, forKey: .leaseDurationSeconds) ?? 3600
        releaseOnDisconnect = try container.decodeIfPresent(Bool.self, forKey: .releaseOnDisconnect) ?? false
        routerAddress = try container.decodeIfPresent(IPv4Address.self, forKey: .routerAddress)
        dnsServers = try container.decodeIfPresent([IPv4Address].self, forKey: .dnsServers) ?? []
    }
}

public struct DHCPLease: Codable, Equatable, Identifiable, Sendable {
    public enum State: String, Codable, Sendable {
        case offered
        case acknowledged
    }

    public var id: String {
        if let clientIdentifier, !clientIdentifier.isEmpty {
            return "CLIENT-ID:\(clientIdentifier.uppercased())"
        }
        return "MAC:\(clientMacAddress.uppercased())"
    }
    public let clientMacAddress: String
    public let assignedAddress: IPv4Address
    public let assignedAt: Date
    public let expiresAt: Date
    public let state: State
    public let hostName: String?
    public let vendorClassIdentifier: String?
    public let clientIdentifier: String?
    public let bmcHint: String?
    /// Preserves how the last ACK was delivered when a BMC sometimes omits
    /// Option 61. Absent on legacy payloads, which require an exact ID match.
    public let acknowledgedByMAC: Bool?

    public init(
        clientMacAddress: String,
        assignedAddress: IPv4Address,
        assignedAt: Date,
        expiresAt: Date,
        state: State,
        hostName: String? = nil,
        vendorClassIdentifier: String? = nil,
        clientIdentifier: String? = nil,
        bmcHint: String? = nil,
        acknowledgedByMAC: Bool? = nil
    ) {
        self.clientMacAddress = clientMacAddress
        self.assignedAddress = assignedAddress
        self.assignedAt = assignedAt
        self.expiresAt = expiresAt
        self.state = state
        self.hostName = hostName
        self.vendorClassIdentifier = vendorClassIdentifier
        self.clientIdentifier = clientIdentifier
        self.bmcHint = bmcHint
        self.acknowledgedByMAC = acknowledgedByMAC
    }
}

public enum ServiceStatus: Codable, Equatable, Sendable {
    case stopped
    case starting
    case running
    case stopping
    case error(String)
}
