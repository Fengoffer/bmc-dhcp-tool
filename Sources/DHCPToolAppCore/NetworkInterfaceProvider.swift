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
    public let isHiddenConfiguration: Bool

    public init(
        id: String,
        displayName: String,
        ipv4: String?,
        subnetMask: String?,
        gateway: String? = nil,
        dnsServers: [String] = [],
        type: InterfaceKind,
        isActive: Bool,
        isHiddenConfiguration: Bool = false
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
        self.isHiddenConfiguration = isHiddenConfiguration
    }

    public init(
        id: String,
        displayName: String,
        ipv4Addresses: [InterfaceIPv4Address],
        gateway: String? = nil,
        dnsServers: [String] = [],
        type: InterfaceKind,
        isActive: Bool,
        isHiddenConfiguration: Bool = false
    ) {
        self.id = id
        self.displayName = displayName
        self.ipv4Addresses = ipv4Addresses
        self.gateway = gateway
        self.dnsServers = dnsServers
        self.type = type
        self.isActive = isActive
        self.isHiddenConfiguration = isHiddenConfiguration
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
    func linkStatesByInterfaceId() -> [String: Bool]
}

public extension NetworkInterfaceProviding {
    func linkStatesByInterfaceId() -> [String: Bool] { [:] }
}

public struct NetworkInterfaceProvider: NetworkInterfaceProviding {
    private static let defaultDHCPServerAddress = try! IPv4Address("10.10.10.100")
    private static let defaultDHCPSubnetMask = try! IPv4Address("255.255.255.0")

    public init() {}

    public func wiredIPv4Interfaces() throws -> [NetworkInterface] {
        let candidates = SystemInterfaceReader.readCandidates()
        return try Self.filterCandidates(candidates)
    }

    public func linkStatesByInterfaceId() -> [String: Bool] {
        SystemInterfaceReader.readLinkStates()
    }

    public static func filterCandidates(_ candidates: [InterfaceCandidate]) throws -> [NetworkInterface] {
        try candidates.flatMap { candidate -> [NetworkInterface] in
            guard candidate.isSelectableDHCPInterface else { return [] }
            if candidate.ipv4Addresses.isEmpty {
                let address = defaultDHCPServerAddress
                return [
                    NetworkInterface(
                        id: selectionId(systemInterfaceId: candidate.id, address: address),
                        systemInterfaceId: candidate.id,
                        displayName: candidate.displayName,
                        ipv4Address: address,
                        subnetMask: defaultDHCPSubnetMask,
                        gatewayAddress: nil,
                        dnsServers: [],
                        isWired: true,
                        isActive: true
                    )
                ]
            }
            return try candidate.ipv4Addresses.map { ipv4 in
                let address = try IPv4Address(ipv4.address)
                return NetworkInterface(
                    id: selectionId(systemInterfaceId: candidate.id, address: address),
                    systemInterfaceId: candidate.id,
                    displayName: candidate.displayName,
                    ipv4Address: address,
                    subnetMask: try IPv4Address(ipv4.subnetMask),
                    gatewayAddress: candidate.gateway.flatMap(Self.validIPv4Address),
                    dnsServers: candidate.dnsServers.compactMap(Self.validIPv4Address),
                    isWired: true,
                    isActive: true
                )
            }
        }
    }

    private static func selectionId(systemInterfaceId: String, address: IPv4Address) -> String {
        "\(systemInterfaceId)@\(address.description)"
    }

    private static func validIPv4Address(_ value: String) -> IPv4Address? {
        try? IPv4Address(value)
    }
}

private extension InterfaceCandidate {
    var isSelectableDHCPInterface: Bool {
        guard isActive || !ipv4Addresses.isEmpty else { return false }
        guard type != .wifi else { return false }
        guard !id.hasPrefix("lo"),
              !id.hasPrefix("awdl"),
              !id.hasPrefix("llw"),
              !id.hasPrefix("utun"),
              !id.hasPrefix("bridge"),
              !id.hasPrefix("gif"),
              !id.hasPrefix("stf"),
              !id.hasPrefix("ap") else {
            return false
        }
        if !ipv4Addresses.isEmpty {
            return true
        }
        let isKnownWiredAdapter = type == .ethernet || looksLikeUSBWiredAdapter
        return isKnownWiredAdapter && !isHiddenConfiguration && !looksLikeBuiltInOrVirtualEthernet
    }

    private var looksLikeUSBWiredAdapter: Bool {
        let normalizedName = displayName.lowercased()
        return normalizedName.contains("usb")
            || normalizedName.contains("ax88179")
            || normalizedName.contains("asix")
            || normalizedName.contains("rtl815")
            || normalizedName.contains("realtek")
    }

    private var looksLikeBuiltInOrVirtualEthernet: Bool {
        let normalizedName = displayName.lowercased()
        return normalizedName.contains("thunderbolt")
            || normalizedName.contains("雷雳")
            || normalizedName.contains("bridge")
            || normalizedName.contains("vmnet")
            || normalizedName.contains("vmenet")
            || normalizedName.contains("virtual")
    }
}

enum SystemInterfaceReader {
    static func readLinkStates() -> [String: Bool] {
        let patterns = ["State:/Network/Interface/[^/]+/Link"] as CFArray
        guard let entries = SCDynamicStoreCopyMultiple(nil, nil, patterns) as? [String: Any] else { return [:] }
        var result: [String: Bool] = [:]
        for (key, value) in entries {
            let components = key.split(separator: "/")
            guard components.count == 5, let values = value as? [String: Any],
                  let active = values[kSCPropNetLinkActive as String] as? Bool else { continue }
            result[String(components[3])] = active
        }
        return result
    }

    static func readCandidates() -> [InterfaceCandidate] {
        let ipv4ByName = readIPv4ByInterfaceName()
        let networkDefaults = readNetworkDefaults()
        let setupInterfaces = readSetupInterfaces()
        let configuredIPv4ByName = readConfiguredIPv4ByInterface()
        var candidates: [InterfaceCandidate] = []

        if let scInterfaces = SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] {
            for scInterface in scInterfaces {
                guard let bsdName = SCNetworkInterfaceGetBSDName(scInterface) as String?,
                      if_nametoindex(bsdName) != 0 else { continue }
                let setupInterface = setupInterfaces[bsdName]
                let displayName = setupInterface?.displayName ?? (SCNetworkInterfaceGetLocalizedDisplayName(scInterface) as String?) ?? bsdName
                let type = kind(for: scInterface)
                let liveIPv4 = ipv4ByName[bsdName] ?? []
                let setupIPv4 = setupInterface?.ipv4Addresses ?? []
                let configuredIPv4 = setupIPv4.isEmpty ? (configuredIPv4ByName[bsdName] ?? []) : setupIPv4
                let ipv4 = configuredIPv4.isEmpty ? liveIPv4 : configuredIPv4
                candidates.append(InterfaceCandidate(
                    id: bsdName,
                    displayName: displayName,
                    ipv4Addresses: ipv4.map {
                        InterfaceIPv4Address(address: $0.address, subnetMask: $0.mask)
                    },
                    gateway: networkDefaults.gatewayByInterface[bsdName],
                    dnsServers: networkDefaults.dnsByInterface[bsdName] ?? [],
                    type: type,
                    isActive: true,
                    isHiddenConfiguration: setupInterface?.isHiddenConfiguration ?? false
                ))
            }
        }

        let existingIds = Set(candidates.map(\.id))
        let fallbackInterfaceIds = Set(ipv4ByName.keys)
            .union(setupInterfaces.keys)
            .union(configuredIPv4ByName.keys)
        for bsdName in fallbackInterfaceIds where !existingIds.contains(bsdName) {
            // Saved network services can outlive a removed USB adapter. An
            // installed adapter still has an interface index without carrier.
            guard if_nametoindex(bsdName) != 0 else { continue }
            let liveIPv4 = ipv4ByName[bsdName] ?? []
            let setupIPv4 = setupInterfaces[bsdName]?.ipv4Addresses ?? []
            let configuredIPv4 = setupIPv4.isEmpty ? (configuredIPv4ByName[bsdName] ?? []) : setupIPv4
            let ipv4 = configuredIPv4.isEmpty ? liveIPv4 : configuredIPv4
            candidates.append(InterfaceCandidate(
                id: bsdName,
                displayName: setupInterfaces[bsdName]?.displayName ?? bsdName,
                ipv4Addresses: ipv4.map {
                    InterfaceIPv4Address(address: $0.address, subnetMask: $0.mask)
                },
                gateway: networkDefaults.gatewayByInterface[bsdName],
                dnsServers: networkDefaults.dnsByInterface[bsdName] ?? [],
                type: .other,
                isActive: !ipv4.isEmpty
            ))
        }

        return candidates
    }

    private static func readNetworkDefaults() -> (gatewayByInterface: [String: String], dnsByInterface: [String: [String]]) {
        var gatewayByInterface: [String: String] = [:]
        var dnsByInterface: [String: [String]] = [:]

        guard let store = SCDynamicStoreCreate(nil, "DHCPTool.NetworkDefaults" as CFString, nil, nil) else {
            return (gatewayByInterface, dnsByInterface)
        }

        if let global = SCDynamicStoreCopyValue(store, "State:/Network/Global/IPv4" as CFString) as? [String: Any],
           let primaryInterface = global["PrimaryInterface"] as? String,
           let router = global["Router"] as? String {
            gatewayByInterface[primaryInterface] = router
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

        return (gatewayByInterface, dnsByInterface)
    }

    private static func readSetupInterfaces() -> [String: (displayName: String, isHiddenConfiguration: Bool, ipv4Addresses: [(address: String, mask: String)])] {
        var interfaces: [String: (displayName: String, isHiddenConfiguration: Bool, ipv4Addresses: [(address: String, mask: String)])] = [:]
        guard let store = SCDynamicStoreCreate(nil, "DHCPTool.SetupInterfaces" as CFString, nil, nil),
              let keys = SCDynamicStoreCopyKeyList(store, "Setup:/Network/Service/.*/Interface" as CFString) as? [String] else {
            return interfaces
        }

        for key in keys {
            guard let service = SCDynamicStoreCopyValue(store, key as CFString) as? [String: Any],
                  let deviceName = service["DeviceName"] as? String else {
                continue
            }
            let displayName = (service["UserDefinedName"] as? String) ?? deviceName
            let isHiddenConfiguration = (service["HiddenConfiguration"] as? Bool) ?? false
            let serviceIdentifier = key.split(separator: "/").dropLast().last.map(String.init) ?? ""
            let ipv4Key = "Setup:/Network/Service/\(serviceIdentifier)/IPv4" as CFString
            let ipv4Settings = SCDynamicStoreCopyValue(store, ipv4Key) as? [String: Any]
            let addresses = ipv4Settings?["Addresses"] as? [String] ?? []
            let subnetMasks = ipv4Settings?["SubnetMasks"] as? [String] ?? []
            let configuredIPv4 = Array(zip(addresses, subnetMasks)).map { (address: $0.0, mask: $0.1) }
            interfaces[deviceName] = (
                displayName: displayName,
                isHiddenConfiguration: isHiddenConfiguration,
                ipv4Addresses: configuredIPv4
            )
        }
        return interfaces
    }

    private static func readConfiguredIPv4ByInterface() -> [String: [(address: String, mask: String)]] {
        var addressesByInterface: [String: [(address: String, mask: String)]] = [:]
        guard let preferences = SCPreferencesCreate(nil, "DHCPTool.ConfiguredInterfaces" as CFString, nil),
              let currentSet = SCNetworkSetCopyCurrent(preferences),
              let services = SCNetworkSetCopyServices(currentSet) as? [SCNetworkService] else {
            return addressesByInterface
        }

        for service in services {
            guard let interface = SCNetworkServiceGetInterface(service),
                  let bsdName = SCNetworkInterfaceGetBSDName(interface) as String?,
                  let ipv4Protocol = SCNetworkServiceCopyProtocol(service, kSCNetworkProtocolTypeIPv4),
                  let settings = SCNetworkProtocolGetConfiguration(ipv4Protocol) as? [String: Any] else {
                continue
            }
            let addresses = settings["Addresses"] as? [String] ?? []
            let subnetMasks = settings["SubnetMasks"] as? [String] ?? []
            let configuredAddresses = Array(zip(addresses, subnetMasks)).map {
                (address: $0.0, mask: $0.1)
            }
            if !configuredAddresses.isEmpty {
                addressesByInterface[bsdName] = configuredAddresses
            }
        }
        return addressesByInterface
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
