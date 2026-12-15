import DHCPToolShared
import DHCPServerCore
import Foundation

public struct DiscoveryInterfaceAlias: Equatable, Sendable {
    public let address: IPv4Address
    public let subnetMask: IPv4Address

    public init(address: IPv4Address, subnetMask: IPv4Address) {
        self.address = address
        self.subnetMask = subnetMask
    }
}

public final class DiscoveryAliasManager: @unchecked Sendable {
    public typealias CommandRunner = @Sendable ([String]) async throws -> Void
    public typealias OccupancyProbe = @Sendable (IPv4Address, String) async throws -> Bool

    public static let defaultCommandRunner: CommandRunner = { arguments in
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/sbin/ifconfig")
        process.arguments = arguments
        try process.run()
        process.waitUntilExit()
        if process.terminationStatus != 0 {
            throw DiscoveryAliasError.ifconfigFailed(arguments.joined(separator: " "))
        }
    }

    public static let defaultOccupancyProbe: OccupancyProbe = { address, interfaceId in
        try await ARPAddressConflictProbe().isAddressInUse(address, on: interfaceId)
    }

    private let commandRunner: CommandRunner
    private let occupancyProbe: OccupancyProbe

    public init(
        occupancyProbe: @escaping OccupancyProbe = DiscoveryAliasManager.defaultOccupancyProbe,
        commandRunner: @escaping CommandRunner = DiscoveryAliasManager.defaultCommandRunner
    ) {
        self.commandRunner = commandRunner
        self.occupancyProbe = occupancyProbe
    }

    public static func aliases(for targets: [DiscoveryTarget]) -> [DiscoveryInterfaceAlias] {
        var aliasesByPrefix: [String: DiscoveryInterfaceAlias] = [:]
        for target in targets {
            let prefix = subnetPrefix(for: target.address)
            let host = target.address.rawValue & 0xff
            guard host != 1,
                  let mask = try? IPv4Address("255.255.255.0") else {
                continue
            }
            if let existing = aliasesByPrefix[prefix], existing.address >= target.address {
                continue
            }
            aliasesByPrefix[prefix] = DiscoveryInterfaceAlias(address: target.address, subnetMask: mask)
        }
        return aliasesByPrefix.values.sorted { $0.address < $1.address }
    }

    @discardableResult
    public func apply(
        aliases: [DiscoveryInterfaceAlias],
        interfaceId: String
    ) async throws -> [DiscoveryInterfaceAlias] {
        var appliedAliases: [DiscoveryInterfaceAlias] = []
        do {
            for alias in aliases {
                if try await occupancyProbe(alias.address, interfaceId) {
                    continue
                }
                try await commandRunner([
                    interfaceId,
                    "alias",
                    alias.address.description,
                    alias.subnetMask.description
                ])
                appliedAliases.append(alias)
            }
            return appliedAliases
        } catch {
            for alias in appliedAliases.reversed() {
                try? await commandRunner([
                    interfaceId,
                    "-alias",
                    alias.address.description
                ])
            }
            throw error
        }
    }

    public func remove(aliases: [DiscoveryInterfaceAlias], interfaceId: String) async throws {
        for alias in aliases.reversed() {
            try await commandRunner([
                interfaceId,
                "-alias",
                alias.address.description
            ])
        }
    }

    private static func subnetPrefix(for address: IPv4Address) -> String {
        let first = (address.rawValue >> 24) & 0xff
        let second = (address.rawValue >> 16) & 0xff
        let third = (address.rawValue >> 8) & 0xff
        return "\(first).\(second).\(third)"
    }

}

public enum DiscoveryAliasError: Error, LocalizedError, Sendable {
    case ifconfigFailed(String)

    public var errorDescription: String? {
        switch self {
        case .ifconfigFailed(let command):
            return "临时配置探测地址失败：ifconfig \(command)"
        }
    }
}
