import DHCPToolShared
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

    private let commandRunner: CommandRunner

    public init(commandRunner: @escaping CommandRunner = DiscoveryAliasManager.defaultCommandRunner) {
        self.commandRunner = commandRunner
    }

    public static func aliases(for targets: [DiscoveryTarget]) -> [DiscoveryInterfaceAlias] {
        var aliasesByPrefix: [String: DiscoveryInterfaceAlias] = [:]
        for target in targets {
            let prefix = subnetPrefix(for: target.address)
            guard aliasesByPrefix[prefix] == nil,
                  let address = try? IPv4Address("\(prefix).1"),
                  let mask = try? IPv4Address("255.255.255.0") else {
                continue
            }
            aliasesByPrefix[prefix] = DiscoveryInterfaceAlias(address: address, subnetMask: mask)
        }
        return aliasesByPrefix.values.sorted { $0.address < $1.address }
    }

    public func apply(aliases: [DiscoveryInterfaceAlias], interfaceId: String) async throws {
        for alias in aliases {
            try await commandRunner([
                interfaceId,
                "alias",
                alias.address.description,
                alias.subnetMask.description
            ])
        }
    }

    public func remove(aliases: [DiscoveryInterfaceAlias], interfaceId: String) async throws {
        for alias in aliases {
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
