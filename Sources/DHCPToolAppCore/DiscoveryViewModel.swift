import BMCDiscoveryCore
import DHCPToolShared
import Foundation

@MainActor
public final class DiscoveryViewModel: ObservableObject {
    public typealias ScanClosure = @Sendable (
        [DiscoveryTarget],
        String?,
        @escaping @Sendable (String) -> Void,
        @escaping @Sendable (DiscoveryResult) -> Void
    ) async -> [DiscoveryResult]
    public typealias PassiveSnapshotClosure = @Sendable (String) async -> [DiscoveryResult]
    public typealias PassivePacketStreamClosure = @Sendable (String, IPv4Address?) -> AsyncStream<DiscoveryResult>
    public typealias AliasPlanner = @Sendable ([DiscoveryTarget]) -> [DiscoveryInterfaceAlias]
    public typealias AliasApplyClosure = @Sendable ([DiscoveryInterfaceAlias], String) async throws -> [DiscoveryInterfaceAlias]
    public typealias AliasMutationClosure = @Sendable ([DiscoveryInterfaceAlias], String) async throws -> Void

    public enum Mode: String, CaseIterable, Identifiable, Sendable {
        case active
        case passive

        public var id: String { rawValue }

        public var displayName: String {
            switch self {
            case .active: return "主动扫描"
            case .passive: return "被动监听"
            }
        }
    }

    @Published public var interfaces: [NetworkInterface] = []
    @Published public var selectedInterface: NetworkInterface?
    @Published public var discoveryMode: Mode = .active
    @Published public var status: DiscoveryRunStatus = .stopped
    @Published public var progressText = "未开始"
    @Published public var results: [DiscoveryResult] = []
    @Published public var message: String?

    private let interfaceProvider: NetworkInterfaceProviding
    private let scan: ScanClosure
    private let passiveSnapshot: PassiveSnapshotClosure
    private let passivePacketStream: PassivePacketStreamClosure
    private let aliasPlanner: AliasPlanner
    private let applyAliases: AliasApplyClosure
    private let removeAliases: AliasMutationClosure
    private var task: Task<Void, Never>?
    private var activeAliasCleanup: DiscoveryAliasCleanup?
    private var runSerial = 0
    private var activeStore = DiscoveryResultStore()
    private var passiveStore = DiscoveryResultStore()

    public init(
        interfaceProvider: NetworkInterfaceProviding = NetworkInterfaceProvider(),
        scan: @escaping ScanClosure = { targets, boundInterfaceName, progress, result in
            await ActiveIPProbeRunner(boundInterfaceName: boundInterfaceName)
                .scan(targets: targets, progress: progress, result: result)
        },
        passiveSnapshot: @escaping PassiveSnapshotClosure = { interfaceId in
            await PassiveARPWatcher().snapshot(interfaceId: interfaceId)
        },
        passivePacketStream: @escaping PassivePacketStreamClosure = { interfaceId, localAddress in
            PassivePacketWatcher().stream(interfaceId: interfaceId, localAddress: localAddress)
        },
        aliasPlanner: @escaping AliasPlanner = { targets in
            DiscoveryAliasManager.aliases(for: targets)
        },
        applyAliases: @escaping AliasApplyClosure = { aliases, interfaceId in
            try await DiscoveryAliasManager().apply(aliases: aliases, interfaceId: interfaceId)
        },
        removeAliases: @escaping AliasMutationClosure = { aliases, interfaceId in
            try await DiscoveryAliasManager().remove(aliases: aliases, interfaceId: interfaceId)
        }
    ) {
        self.interfaceProvider = interfaceProvider
        self.scan = scan
        self.passiveSnapshot = passiveSnapshot
        self.passivePacketStream = passivePacketStream
        self.aliasPlanner = aliasPlanner
        self.applyAliases = applyAliases
        self.removeAliases = removeAliases
    }

    public func refreshInterfaces() async throws {
        let previousSelectedId = selectedInterface?.id
        interfaces = try interfaceProvider.wiredIPv4Interfaces()
        if let previousSelectedId,
           let matching = interfaces.first(where: { $0.id == previousSelectedId }) {
            selectedInterface = matching
        } else if previousSelectedId != nil || selectedInterface == nil {
            selectedInterface = interfaces.first
        }
    }

    public func startDiscovery() async {
        guard let selectedInterface else {
            status = .error("请先选择网络接口")
            message = "请先选择网络接口"
            return
        }

        runSerial += 1
        let currentRunSerial = runSerial
        let previousTask = task
        previousTask?.cancel()
        // Alias mutations belong to one scan at a time. Waiting here prevents
        // a cancelled scan's late cleanup from removing the replacement scan's
        // live aliases.
        await previousTask?.value
        guard runSerial == currentRunSerial else {
            return
        }
        task = nil
        let staleAliasCleanup = activeAliasCleanup
        activeAliasCleanup = nil
        await staleAliasCleanup?.cleanup()

        if discoveryMode == .passive {
            await startPassiveDiscovery(
                interfaceId: selectedInterface.systemInterfaceId,
                localAddress: selectedInterface.ipv4Address,
                runSerial: currentRunSerial
            )
            return
        }

        do {
            let targets = try DiscoveryTargetGenerator.commonBMCTargets(
                preferredAddress: selectedInterface.ipv4Address,
                maxTargets: 4096
            )
            status = .listening
            message = nil
            progressText = "正在准备扫描常见 BMC 网段"
            results = []
            activeStore = DiscoveryResultStore()

            let scan = self.scan
            let passivePacketStream = self.passivePacketStream
            let aliasPlanner = self.aliasPlanner
            let applyAliases = self.applyAliases
            let removeAliases = self.removeAliases
            let aliases = aliasPlanner(targets)
            let interfaceId = selectedInterface.systemInterfaceId
            let localAddress = selectedInterface.ipv4Address
            task = Task {
                var warningMessage: String?
                var aliasCleanup: DiscoveryAliasCleanup?
                var targetsToScan = targets

                if !aliases.isEmpty, !Task.isCancelled {
                    await MainActor.run {
                        guard self.runSerial == currentRunSerial else { return }
                        self.progressText = "正在临时添加常见网段探测地址"
                    }
                    do {
                        let appliedAliases = try await applyAliases(aliases, interfaceId)
                        let appliedAliasAddresses = Set(appliedAliases.map(\.address))
                        targetsToScan.removeAll { appliedAliasAddresses.contains($0.address) }
                        let cleanup = DiscoveryAliasCleanup(
                            aliases: appliedAliases,
                            interfaceId: interfaceId,
                            removeAliases: removeAliases
                        )
                        aliasCleanup = appliedAliases.isEmpty ? nil : cleanup
                        if Task.isCancelled {
                            await aliasCleanup?.cleanup()
                            return
                        }
                        await MainActor.run {
                            guard self.runSerial == currentRunSerial else { return }
                            self.activeAliasCleanup = appliedAliases.isEmpty ? nil : cleanup
                            self.progressText = appliedAliases.isEmpty
                                ? "候选临时地址已被占用，继续扫描"
                                : "已临时添加常见网段探测地址"
                        }
                    } catch {
                        warningMessage = "无法临时添加探测地址，请使用 sudo 运行以提高发现率；已继续扫描可达网段"
                        await MainActor.run {
                            guard self.runSerial == currentRunSerial else { return }
                            self.message = warningMessage
                            self.progressText = "继续扫描常见 BMC 网段"
                        }
                    }
                }

                let packetTask = Task {
                    for await item in passivePacketStream(interfaceId, localAddress) {
                        if Task.isCancelled { break }
                        await MainActor.run {
                            guard self.runSerial == currentRunSerial else { return }
                            self.activeStore.upsert(item)
                            self.results = self.activeStore.results
                            self.progressText = "已发现 \(self.results.count) 个候选地址，继续扫描"
                        }
                    }
                }

                let found = await scan(
                    targetsToScan,
                    interfaceId,
                    { label in
                        Task { @MainActor in
                            guard self.runSerial == currentRunSerial else { return }
                            self.status = .scanning(label)
                            self.progressText = "正在扫描 \(label)"
                        }
                    },
                    { item in
                        Task { @MainActor in
                            guard self.runSerial == currentRunSerial else { return }
                            self.activeStore.upsert(item)
                            self.results = self.activeStore.results
                            self.progressText = "已发现 \(self.results.count) 个候选地址，继续扫描"
                        }
                    }
                )

                packetTask.cancel()
                await packetTask.value
                await aliasCleanup?.cleanup()
                let wasCancelled = Task.isCancelled
                await MainActor.run {
                    guard self.runSerial == currentRunSerial else { return }
                    self.activeAliasCleanup = nil
                    guard !wasCancelled else {
                        self.status = .stopped
                        self.progressText = "已停止"
                        return
                    }

                    for item in found {
                        self.activeStore.upsert(item)
                    }
                    self.results = self.activeStore.results
                    self.status = .completed
                    self.message = warningMessage
                    self.progressText = found.isEmpty ? "未发现候选地址" : "探测完成"
                }
            }
            await task?.value
        } catch {
            status = .error(error.localizedDescription)
            message = error.localizedDescription
        }
    }

    private func startPassiveDiscovery(interfaceId: String, localAddress: IPv4Address?, runSerial currentRunSerial: Int) async {
        status = .listening
        message = "被动监听会读取本机 ARP 缓存，并在权限允许时监听 ARP/IPv4 流量；请让 BMC 与本机发生通信。"
        progressText = "正在被动监听 ARP 线索"
        results = []
        // A single store owned by the MainActor is shared by both the packet
        // stream and the periodic ARP snapshot, so neither writer erases the
        // other's discoveries (previously the 2-second ARP refresh overwrote
        // all passive-traffic results).
        passiveStore = DiscoveryResultStore()

        let passiveSnapshot = self.passiveSnapshot
        let passivePacketStream = self.passivePacketStream
        task = Task {
            let packetTask = Task {
                for await item in passivePacketStream(interfaceId, localAddress) {
                    if Task.isCancelled { break }
                    await MainActor.run {
                        guard self.runSerial == currentRunSerial else { return }
                        self.passiveStore.upsert(item)
                        self.results = self.passiveStore.results
                        self.progressText = "已发现 \(self.results.count) 个被动线索"
                    }
                }
            }

            while !Task.isCancelled {
                let found = await passiveSnapshot(interfaceId)
                await MainActor.run {
                    guard self.runSerial == currentRunSerial else { return }
                    for item in found {
                        self.passiveStore.upsert(item)
                    }
                    let snapshot = self.passiveStore.results
                    self.results = snapshot
                    self.status = .listening
                    self.progressText = snapshot.isEmpty ? "正在被动监听 ARP 线索" : "已发现 \(snapshot.count) 个被动线索"
                }
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
            packetTask.cancel()
        }

        await task?.value
    }

    public func stopDiscovery() {
        runSerial += 1
        task?.cancel()
        let aliasCleanup = activeAliasCleanup
        activeAliasCleanup = nil
        Task {
            await aliasCleanup?.cleanup()
        }
        status = .stopped
        progressText = "已停止"
    }
}

private actor DiscoveryAliasCleanup {
    private let aliases: [DiscoveryInterfaceAlias]
    private let interfaceId: String
    private let removeAliases: DiscoveryViewModel.AliasMutationClosure
    private var didCleanup = false

    init(
        aliases: [DiscoveryInterfaceAlias],
        interfaceId: String,
        removeAliases: @escaping DiscoveryViewModel.AliasMutationClosure
    ) {
        self.aliases = aliases
        self.interfaceId = interfaceId
        self.removeAliases = removeAliases
    }

    func cleanup() async {
        guard !didCleanup else {
            return
        }
        didCleanup = true
        try? await removeAliases(aliases, interfaceId)
    }
}
