import Foundation

public struct AddressPool: Codable, Equatable, Sendable {
    public let poolStart: IPv4Address
    public let poolEnd: IPv4Address
}

public enum PoolValidationError: Error, Equatable, LocalizedError, Sendable {
    case interfaceInactive
    case startAddressOutsideSubnet
    case startAddressIsNetworkAddress
    case startAddressIsBroadcastAddress
    case startAddressIsServerAddress
    case endAddressOutsideSubnet
    case endAddressIsNetworkAddress
    case endAddressIsBroadcastAddress
    case endAddressIsServerAddress
    case endAddressBeforeStartAddress
    case serverAddressInsidePool
    case emptyPool

    public var errorDescription: String? {
        switch self {
        case .interfaceInactive:
            return "所选网卡不可用"
        case .startAddressOutsideSubnet:
            return "开始 IP 必须和所选网卡位于同一网段"
        case .startAddressIsNetworkAddress:
            return "开始 IP 不能是网络地址"
        case .startAddressIsBroadcastAddress:
            return "开始 IP 不能是广播地址"
        case .startAddressIsServerAddress:
            return "开始 IP 不能是 Mac 本机地址"
        case .endAddressOutsideSubnet:
            return "结束 IP 必须和所选网卡位于同一网段"
        case .endAddressIsNetworkAddress:
            return "结束 IP 不能是网络地址"
        case .endAddressIsBroadcastAddress:
            return "结束 IP 不能是广播地址"
        case .endAddressIsServerAddress:
            return "结束 IP 不能是 Mac 本机地址"
        case .endAddressBeforeStartAddress:
            return "结束 IP 不能小于开始 IP"
        case .serverAddressInsidePool:
            return "地址池不能包含 Mac 本机地址，请调整开始或结束 IP"
        case .emptyPool:
            return "地址池没有可用地址"
        }
    }
}

public enum PoolCalculator {
    public static func calculate(interface: NetworkInterface, poolStart: IPv4Address, subnetMask: IPv4Address? = nil) throws -> AddressPool {
        let effectiveMask = subnetMask ?? interface.subnetMask
        let broadcast = interface.ipv4Address.broadcastAddress(mask: effectiveMask)
        return try calculate(interface: interface, poolStart: poolStart, poolEnd: IPv4Address(rawValue: broadcast.rawValue - 1), subnetMask: effectiveMask)
    }

    public static func calculate(interface: NetworkInterface, poolStart: IPv4Address, poolEnd: IPv4Address, subnetMask: IPv4Address? = nil) throws -> AddressPool {
        guard interface.isActive else { throw PoolValidationError.interfaceInactive }

        let effectiveMask = subnetMask ?? interface.subnetMask
        let network = interface.ipv4Address.networkAddress(mask: effectiveMask)
        let broadcast = interface.ipv4Address.broadcastAddress(mask: effectiveMask)

        guard poolStart.isInSameSubnet(as: interface.ipv4Address, mask: effectiveMask) else {
            throw PoolValidationError.startAddressOutsideSubnet
        }
        guard poolStart != network else { throw PoolValidationError.startAddressIsNetworkAddress }
        guard poolStart != broadcast else { throw PoolValidationError.startAddressIsBroadcastAddress }
        guard poolStart != interface.ipv4Address else { throw PoolValidationError.startAddressIsServerAddress }
        guard poolEnd.isInSameSubnet(as: interface.ipv4Address, mask: effectiveMask) else {
            throw PoolValidationError.endAddressOutsideSubnet
        }
        guard poolEnd != network else { throw PoolValidationError.endAddressIsNetworkAddress }
        guard poolEnd != broadcast else { throw PoolValidationError.endAddressIsBroadcastAddress }
        guard poolEnd != interface.ipv4Address else { throw PoolValidationError.endAddressIsServerAddress }
        guard poolStart <= poolEnd else { throw PoolValidationError.endAddressBeforeStartAddress }

        // The server's own address must never fall within the assignable range,
        // otherwise the allocator could hand the host's IP to a client and cause
        // an address conflict. (The allocator also skips it at runtime, but
        // rejecting it here keeps the usable pool size honest.)
        let server = interface.ipv4Address
        guard server < poolStart || server > poolEnd else {
            throw PoolValidationError.serverAddressInsidePool
        }

        return AddressPool(poolStart: poolStart, poolEnd: poolEnd)
    }

    public static func makeConfig(
        interface: NetworkInterface,
        poolStart: IPv4Address,
        subnetMask: IPv4Address? = nil,
        routerAddress: IPv4Address? = nil,
        dnsServers: [IPv4Address] = [],
        leaseDurationSeconds: TimeInterval = 3600,
        releaseOnDisconnect: Bool = false
    ) throws -> DHCPConfig {
        let effectiveMask = subnetMask ?? interface.subnetMask
        let pool = try calculate(interface: interface, poolStart: poolStart, subnetMask: effectiveMask)
        return makeConfig(
            interface: interface,
            pool: pool,
            subnetMask: effectiveMask,
            routerAddress: routerAddress,
            dnsServers: dnsServers,
            leaseDurationSeconds: leaseDurationSeconds,
            releaseOnDisconnect: releaseOnDisconnect
        )
    }

    public static func makeConfig(
        interface: NetworkInterface,
        poolStart: IPv4Address,
        poolEnd: IPv4Address,
        subnetMask: IPv4Address? = nil,
        routerAddress: IPv4Address? = nil,
        dnsServers: [IPv4Address] = [],
        leaseDurationSeconds: TimeInterval = 3600,
        releaseOnDisconnect: Bool = false
    ) throws -> DHCPConfig {
        let effectiveMask = subnetMask ?? interface.subnetMask
        let pool = try calculate(interface: interface, poolStart: poolStart, poolEnd: poolEnd, subnetMask: effectiveMask)
        return makeConfig(
            interface: interface,
            pool: pool,
            subnetMask: effectiveMask,
            routerAddress: routerAddress,
            dnsServers: dnsServers,
            leaseDurationSeconds: leaseDurationSeconds,
            releaseOnDisconnect: releaseOnDisconnect
        )
    }

    private static func makeConfig(
        interface: NetworkInterface,
        pool: AddressPool,
        subnetMask: IPv4Address,
        routerAddress: IPv4Address?,
        dnsServers: [IPv4Address],
        leaseDurationSeconds: TimeInterval,
        releaseOnDisconnect: Bool
    ) -> DHCPConfig {
        return DHCPConfig(
            interfaceId: interface.systemInterfaceId,
            serverAddress: interface.ipv4Address,
            subnetMask: subnetMask,
            poolStart: pool.poolStart,
            poolEnd: pool.poolEnd,
            leaseDurationSeconds: leaseDurationSeconds,
            releaseOnDisconnect: releaseOnDisconnect,
            routerAddress: routerAddress,
            dnsServers: dnsServers
        )
    }
}
