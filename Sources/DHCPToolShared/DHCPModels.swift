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
    public let routerAddress: IPv4Address?
    public let dnsServers: [IPv4Address]

    public init(
        interfaceId: String,
        serverAddress: IPv4Address,
        subnetMask: IPv4Address,
        poolStart: IPv4Address,
        poolEnd: IPv4Address,
        leaseDurationSeconds: TimeInterval = 3600,
        routerAddress: IPv4Address? = nil,
        dnsServers: [IPv4Address] = []
    ) {
        self.interfaceId = interfaceId
        self.serverAddress = serverAddress
        self.subnetMask = subnetMask
        self.poolStart = poolStart
        self.poolEnd = poolEnd
        self.leaseDurationSeconds = leaseDurationSeconds
        self.routerAddress = routerAddress
        self.dnsServers = dnsServers
    }
}

public struct DHCPLease: Codable, Equatable, Identifiable, Sendable {
    public enum State: String, Codable, Sendable {
        case offered
        case acknowledged
    }

    public var id: String { clientMacAddress }
    public let clientMacAddress: String
    public let assignedAddress: IPv4Address
    public let assignedAt: Date
    public let expiresAt: Date
    public let state: State
    public let hostName: String?
    public let vendorClassIdentifier: String?
    public let clientIdentifier: String?
    public let bmcHint: String?

    public init(
        clientMacAddress: String,
        assignedAddress: IPv4Address,
        assignedAt: Date,
        expiresAt: Date,
        state: State,
        hostName: String? = nil,
        vendorClassIdentifier: String? = nil,
        clientIdentifier: String? = nil,
        bmcHint: String? = nil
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
    }
}

public enum ServiceStatus: Codable, Equatable, Sendable {
    case stopped
    case starting
    case running
    case stopping
    case error(String)
}
