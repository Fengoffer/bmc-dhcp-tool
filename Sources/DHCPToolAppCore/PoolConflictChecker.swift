import BMCDiscoveryCore
import DHCPServerCore
import DHCPToolShared
import Darwin
import Foundation

public protocol PoolConflictChecking: AnyObject {
    func usedAddresses(in config: DHCPConfig) async throws -> [IPv4Address]
    func cachedUsedAddresses(in config: DHCPConfig) async throws -> [IPv4Address]
}

public extension PoolConflictChecking {
    func cachedUsedAddresses(in config: DHCPConfig) async throws -> [IPv4Address] {
        try await usedAddresses(in: config)
    }
}

public final class ActivePoolConflictChecker: PoolConflictChecking {
    public typealias ARPSnapshot = @Sendable (String) async -> [DiscoveryResult]
    public typealias ARPFallbackScanner = @Sendable (
        DHCPConfig,
        [DiscoveryTarget],
        Int
    ) async throws -> [IPv4Address]

    private let injectedRunner: ActiveIPProbeRunner?
    private let maxAddresses: UInt32
    private let injectedARPSnapshot: ARPSnapshot?
    private let arpFallbackScanner: ARPFallbackScanner

    public init(
        runner: ActiveIPProbeRunner? = nil,
        maxAddresses: UInt32 = 512,
        arpFallbackScanner: @escaping ARPFallbackScanner = ActivePoolConflictChecker.defaultARPFallbackScanner
    ) {
        self.injectedRunner = runner
        self.maxAddresses = max(1, maxAddresses)
        self.injectedARPSnapshot = nil
        self.arpFallbackScanner = arpFallbackScanner
    }

    public init(
        runner: ActiveIPProbeRunner? = nil,
        maxAddresses: UInt32 = 512,
        arpSnapshot: @escaping ARPSnapshot,
        arpFallbackScanner: @escaping ARPFallbackScanner = ActivePoolConflictChecker.defaultARPFallbackScanner
    ) {
        self.injectedRunner = runner
        self.maxAddresses = max(1, maxAddresses)
        self.injectedARPSnapshot = arpSnapshot
        self.arpFallbackScanner = arpFallbackScanner
    }

    public func usedAddresses(in config: DHCPConfig) async throws -> [IPv4Address] {
        let targets = targetsForPool(config)
        // Bind conflict probes to the DHCP interface so the pre-flight check
        // scans the wired subnet, not whatever the default route (Wi-Fi) is.
        // Otherwise it can falsely report the pool as occupied by Wi-Fi devices.
        let runner = injectedRunner ?? ActiveIPProbeRunner(
            ports: [80, 443],
            maxConcurrentTargets: 64,
            boundInterfaceName: config.interfaceId
        )
        let activeResults: [DiscoveryResult]
        var fallbackAddresses: [IPv4Address] = []
        do {
            activeResults = try await runner.scanRequiringAvailableInterface(targets: targets) { _ in }
        } catch ActiveIPProbeRunnerError.interfaceUnavailable {
            // NWPathMonitor only exposes interfaces with a currently usable
            // default path. An isolated USB NIC can be UP and routable on its
            // own subnet while being omitted from `availableInterfaces`.
            // Fall back to the BSD interface index and ARP table instead of
            // blocking DHCP startup or silently probing over Wi-Fi.
            fallbackAddresses = try await arpFallbackScanner(config, targets, 64)
            activeResults = []
        }

        // Every bound TCP/RMCP attempt asks the kernel to resolve the target at
        // layer 2. Read the interface-scoped ARP cache after the active pass so
        // a powered-on BMC is detected even when all application ports are
        // closed. Injected runners stay hermetic unless a snapshot is supplied.
        let arpResults: [DiscoveryResult]
        if let injectedARPSnapshot {
            arpResults = await injectedARPSnapshot(config.interfaceId)
        } else if injectedRunner == nil {
            arpResults = await PassiveARPWatcher().snapshot(interfaceId: config.interfaceId)
        } else {
            arpResults = []
        }

        return Set(fallbackAddresses + (activeResults + arpResults).compactMap { result -> IPv4Address? in
            guard result.ipAddress >= config.poolStart,
                  result.ipAddress <= config.poolEnd,
                  result.ipAddress != config.serverAddress else {
                return nil
            }
            return result.ipAddress
        }).sorted()
    }

    /// Startup has no reliable evidence that a cached neighbor is still present.
    /// The service verifies new and restored bindings on the selected interface.
    public func cachedUsedAddresses(in config: DHCPConfig) async throws -> [IPv4Address] {
        []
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

    /// Performs one interface-scoped ARP sweep when Network.framework cannot
    /// produce an `NWInterface` for an otherwise active BSD interface. A
    /// single final `arp -an` read avoids spawning one process per address.
    public static let defaultARPFallbackScanner: ARPFallbackScanner = { config, targets, maxConcurrentTargets in
        guard !targets.isEmpty else { return [] }
        guard if_nametoindex(config.interfaceId) != 0 else {
            throw DHCPAddressConflictProbeError.interfaceUnavailable(config.interfaceId)
        }

        let initialTable = try await ARPAddressConflictProbe.defaultNeighborTableReader(config.poolStart)
        var occupied = Set(targets.compactMap { target in
            ARPAddressConflictProbe.hasReachableNeighbor(
                initialTable,
                address: target.address,
                interfaceId: config.interfaceId
            ) ? target.address : nil
        })

        let unresolvedTargets = targets.filter { !occupied.contains($0.address) }
        try await triggerARP(for: unresolvedTargets, on: config.interfaceId, maxConcurrentTargets: maxConcurrentTargets)

        // Give the kernel enough time to finish neighbor discovery on USB
        // adapters, while keeping the preflight well below the start timeout.
        try await Task.sleep(nanoseconds: 160_000_000)
        let refreshedTable = try await ARPAddressConflictProbe.defaultNeighborTableReader(config.poolStart)
        for target in unresolvedTargets where ARPAddressConflictProbe.hasReachableNeighbor(
            refreshedTable,
            address: target.address,
            interfaceId: config.interfaceId
        ) {
            occupied.insert(target.address)
        }
        return occupied.sorted()
    }

    private static func triggerARP(
        for targets: [DiscoveryTarget],
        on interfaceId: String,
        maxConcurrentTargets: Int
    ) async throws {
        guard !targets.isEmpty else { return }
        let limit = max(1, maxConcurrentTargets)
        try await withThrowingTaskGroup(of: Void.self) { group in
            var nextIndex = 0
            var inFlight = 0

            func enqueueNext() {
                guard nextIndex < targets.count else { return }
                let target = targets[nextIndex]
                nextIndex += 1
                inFlight += 1
                group.addTask {
                    try await ARPAddressConflictProbe.defaultProbeTrigger(target.address, interfaceId)
                }
            }

            while inFlight < limit && nextIndex < targets.count {
                enqueueNext()
            }
            while try await group.next() != nil {
                inFlight -= 1
                enqueueNext()
            }
        }
    }
}
