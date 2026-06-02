import BMCDiscoveryCore
import DHCPToolShared
import Foundation

public protocol PoolConflictChecking: AnyObject {
    func usedAddresses(in config: DHCPConfig) async -> [IPv4Address]
}

public final class ActivePoolConflictChecker: PoolConflictChecking {
    private let runner: ActiveIPProbeRunner
    private let maxAddresses: UInt32

    public init(
        runner: ActiveIPProbeRunner = ActiveIPProbeRunner(ports: [80, 443, 623], maxConcurrentTargets: 64),
        maxAddresses: UInt32 = 512
    ) {
        self.runner = runner
        self.maxAddresses = max(1, maxAddresses)
    }

    public func usedAddresses(in config: DHCPConfig) async -> [IPv4Address] {
        let targets = targetsForPool(config)
        let results = await runner.scan(targets: targets) { _ in }
        return results.map(\.ipAddress).sorted()
    }

    private func targetsForPool(_ config: DHCPConfig) -> [DiscoveryTarget] {
        guard config.poolStart <= config.poolEnd else {
            return []
        }

        let count = min(config.poolEnd.rawValue - config.poolStart.rawValue + 1, maxAddresses)
        return (0..<count).map { offset in
            let address = config.poolStart.advanced(by: offset)
            return DiscoveryTarget(address: address, label: "地址池冲突检测")
        }
    }
}
