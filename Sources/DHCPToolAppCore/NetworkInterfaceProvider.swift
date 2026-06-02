import Darwin
import Foundation
import SystemConfiguration
import DHCPToolShared

public enum InterfaceKind: Equatable, Sendable {
    case ethernet
    case wifi
    case other
}

public struct InterfaceCandidate: Equatable, Sendable {
    public let id: String
    public let displayName: String
    public let ipv4Addresses: [InterfaceIPv4Address]
    public let gateway: String?
    public let dnsServers: [String]
    public let type: InterfaceKind
    public let isActive: Bool

    public init(
        id: String,
        displayName: String,
        ipv4: String?,
        subnetMask: String?,
        gateway: String? = nil,
        dnsServers: [String] = [],
        type: InterfaceKind,
        isActive: Bool
    ) {
        self.id = id
        self.displayName = displayName
        if let ipv4, let subnetMask {
            self.ipv4Addresses = [InterfaceIPv4Address(address: ipv4, subnetMask: subnetMask)]
        } else {
            self.ipv4Addresses = []
        }
        self.gateway = gateway
        self.dnsServers = dnsServers
        self.type = type
        self.isActive = isActive
    }

    public init(
        id: String,
        displayName: String,
        ipv4Addresses: [InterfaceIPv4Address],
        gateway: String? = nil,
        dnsServers: [String] = [],
        type: InterfaceKind,
        isActive: Bool
    ) {
        self.id = id
        self.displayName = displayName
        self.ipv4Addresses = ipv4Addresses
        self.gateway = gateway
        self.dnsServers = dnsServers
        self.type = type
        self.isActive = isActive
    }
}

public struct InterfaceIPv4Address: Equatable, Sendable {
    public let address: String
    public let subnetMask: String

    public init(address: String, subnetMask: String) {
        self.address = address
        self.subnetMask = subnetMask
    }
}

public protocol NetworkInterfaceProviding: Sendable {
    func wiredIPv4Interfaces() throws -> [NetworkInterface]
}

public struct NetworkInterfaceProvider: NetworkInterfaceProviding {
    public init() {}

    public func wiredIPv4Interfaces() throws -> [NetworkInterface] {
        let candidates = SystemInterfaceReader.readCandidates()
        return try Self.filterCandidates(candidates)
    }

    public static func filterCandidates(_ candidates: [InterfaceCandidate]) throws -> [NetworkInterface] {
        try candidates.flatMap { candidate -> [NetworkInterface] in
            guard candidate.type == .ethernet, candidate.isActive else { return [] }
            return try candidate.ipv4Addresses.map { ipv4 in
                let address = try IPv4Address(ipv4.address)
                return NetworkInterface(
                    id: selectionId(systemInterfaceId: candidate.id, address: address),
                    systemInterfaceId: candidate.id,
                    displayName: candidate.displayName,
                    ipv4Address: address,
                    subnetMask: try IPv4Address(ipv4.subnetMask),
                    gatewayAddress: try candidate.gateway.map(IPv4Address.init),
                    dnsServers: try candidate.dnsServers.map(IPv4Address.init),
                    isWired: true,
                    isActive: true
                )
            }
        }
    }

    private static func selectionId(systemInterfaceId: String, address: IPv4Address) -> String {
        "\(systemInterfaceId)@\(address.description)"
    }
}

enum SystemInterfaceReader {
    static func readCandidates() -> [InterfaceCandidate] {
        let ipv4ByName = readIPv4ByInterfaceName()
        let networkDefaults = readNetworkDefaults()
        var candidates: [InterfaceCandidate] = []

        if let scInterfaces = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] {
            for scInterface in scInterfaces {
                guard let bsdName = SCNetworkInterfaceGetBSDName(scInterface) as String? else { continue }
                let displayName = (SCNetworkInterfaceGetLocalizedDisplayName(scInterface) as String?) ?? bsdName
                let type = kind(for: scInterface)
                let ipv4 = ipv4ByName[bsdName] ?? []
                candidates.append(InterfaceCandidate(
                    id: bsdName,
                    displayName: displayName,
                    ipv4Addresses: ipv4.map {
                        InterfaceIPv4Address(address: $0.address, subnetMask: $0.mask)
                    },
                    gateway: networkDefaults.gatewayByInterface[bsdName],
                    dnsServers: networkDefaults.dnsByInterface[bsdName] ?? networkDefaults.globalDNS,
                    type: type,
                    isActive: !ipv4.isEmpty
                ))
            }
        }

        return candidates
    }

    private static func readNetworkDefaults() -> (gatewayByInterface: [String: String], dnsByInterface: [String: [String]], globalDNS: [String]) {
        var gatewayByInterface: [String: String] = [:]
        var dnsByInterface: [String: [String]] = [:]
        var globalDNS: [String] = []

        guard let store = SCDynamicStoreCreate(nil, "DHCPTool.NetworkDefaults" as CFString, nil, nil) else {
            return (gatewayByInterface, dnsByInterface, globalDNS)
        }

        if let global = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString) as? [String: Any],
           let primaryInterface = global["PrimaryInterface"] as? String,
           let router = global["Router"] as? String {
            gatewayByInterface[primaryInterface] = router
        }

        if let dns = SCDynamicStoreCopyValue(store, "State:/Network/Global/DNS" as CFString) as? [String: Any],
           let servers = dns["ServerAddresses"] as? [String] {
            globalDNS = servers
        }

        if let keys = SCDynamicStoreCopyKeyList(store, "State:/Network/Service/.*/DNS" as CFString) as? [String] {
            for key in keys {
                guard let service = SCDynamicStoreCopyValue(store, key as CFString) as? [String: Any],
                      let interfaceName = service["InterfaceName"] as? String,
                      let servers = service["ServerAddresses"] as? [String] else {
                    continue
                }
                dnsByInterface[interfaceName] = servers
            }
        }

        if let keys = SCDynamicStoreCopyKeyList(store, "State:/Network/Service/.*/IPv4" as CFString) as? [String] {
            for key in keys {
                guard let service = SCDynamicStoreCopyValue(store, key as CFString) as? [String: Any],
                      let interfaceName = service["InterfaceName"] as? String,
                      let router = service["Router"] as? String else {
                    continue
                }
                gatewayByInterface[interfaceName] = router
            }
        }

        return (gatewayByInterface, dnsByInterface, globalDNS)
    }

    private static func readIPv4ByInterfaceName() -> [String: [(address: String, mask: String)]] {
        var interfaces: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&interfaces) == 0, let first = interfaces else {
            return [:]
        }
        defer { freeifaddrs(interfaces) }

        var ipv4ByName: [String: [(address: String, mask: String)]] = [:]
        var pointer: UnsafeMutablePointer<ifaddrs>? = first
        while let current = pointer {
            let item = current.pointee
            let name = String(cString: item.ifa_name)
            if item.ifa_addr.pointee.sa_family == UInt8(AF_INET) {
                var addressBuffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                var maskBuffer = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                getnameinfo(item.ifa_addr, socklen_t(item.ifa_addr.pointee.sa_len), &addressBuffer, socklen_t(addressBuffer.count), nil, 0, NI_NUMERICHOST)
                getnameinfo(item.ifa_netmask, socklen_t(item.ifa_netmask.pointee.sa_len), &maskBuffer, socklen_t(maskBuffer.count), nil, 0, NI_NUMERICHOST)
                ipv4ByName[name, default: []].append((String(cString: addressBuffer), String(cString: maskBuffer)))
            }
            pointer = item.ifa_next
        }
        return ipv4ByName
    }

    private static func kind(for interface: SCNetworkInterface) -> InterfaceKind {
        let type = SCNetworkInterfaceGetInterfaceType(interface) as String?
        if type == kSCNetworkInterfaceTypeEthernet as String {
            return .ethernet
        }
        if type == kSCNetworkInterfaceTypeIEEE80211 as String {
            return .wifi
        }
        return .other
    }
}
