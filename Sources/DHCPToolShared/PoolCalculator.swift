import Foundation

public struct AddressPool: Codable, Equatable, Sendable {
    public let poolStart: IPv4Address
    public let poolEnd: IPv4Address
}

public enum PoolValidationError: Error, Equatable, LocalizedError, Sendable {
    case interfaceInactive
    case interfaceNotWired
    case startAddressOutsideSubnet
    case startAddressIsNetworkAddress
    case startAddressIsBroadcastAddress
    case startAddressIsServerAddress
    case endAddressOutsideSubnet
    case endAddressIsNetworkAddress
    case endAddressIsBroadcastAddress
    case endAddressIsServerAddress
    case endAddressBeforeStartAddress
    case emptyPool

    public var errorDescription: String? {
        switch self {
        case .interfaceInactive:
            return "所选网卡不可用"
        case .interfaceNotWired:
            return "请选择有线网卡"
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
        guard interface.isWired else { throw PoolValidationError.interfaceNotWired }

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

        return AddressPool(poolStart: poolStart, poolEnd: poolEnd)
    }

    public static func makeConfig(
        interface: NetworkInterface,
        poolStart: IPv4Address,
        subnetMask: IPv4Address? = nil,
        routerAddress: IPv4Address? = nil,
        dnsServers: [IPv4Address] = []
    ) throws -> DHCPConfig {
        let effectiveMask = subnetMask ?? interface.subnetMask
        let pool = try calculate(interface: interface, poolStart: poolStart, subnetMask: effectiveMask)
        return makeConfig(interface: interface, pool: pool, subnetMask: effectiveMask, routerAddress: routerAddress, dnsServers: dnsServers)
    }

    public static func makeConfig(
        interface: NetworkInterface,
        poolStart: IPv4Address,
        poolEnd: IPv4Address,
        subnetMask: IPv4Address? = nil,
        routerAddress: IPv4Address? = nil,
        dnsServers: [IPv4Address] = []
    ) throws -> DHCPConfig {
        let effectiveMask = subnetMask ?? interface.subnetMask
        let pool = try calculate(interface: interface, poolStart: poolStart, poolEnd: poolEnd, subnetMask: effectiveMask)
        return makeConfig(interface: interface, pool: pool, subnetMask: effectiveMask, routerAddress: routerAddress, dnsServers: dnsServers)
    }

    private static func makeConfig(
        interface: NetworkInterface,
        pool: AddressPool,
        subnetMask: IPv4Address,
        routerAddress: IPv4Address?,
        dnsServers: [IPv4Address]
    ) -> DHCPConfig {
        return DHCPConfig(
            interfaceId: interface.systemInterfaceId,
            serverAddress: interface.ipv4Address,
            subnetMask: subnetMask,
            poolStart: pool.poolStart,
            poolEnd: pool.poolEnd,
            leaseDurationSeconds: 60,
            routerAddress: routerAddress,
            dnsServers: dnsServers
        )
    }
}
