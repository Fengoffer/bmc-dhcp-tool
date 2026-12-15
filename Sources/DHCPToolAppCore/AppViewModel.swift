import Foundation
import DHCPToolShared

@MainActor
public final class AppViewModel: ObservableObject {
    @Published public var interfaces: [NetworkInterface] = []
    @Published public var selectedInterface: NetworkInterface? {
        didSet {
            guard canEditConfiguration, !isRestoringSettings else { return }
            if let selectedInterface {
                if let saved = pendingInterfaceSettings, matches(saved, on: selectedInterface) {
                    pendingInterfaceSettings = nil
                    restorePool(saved, on: selectedInterface)
                    recalculatePool()
                    return
                }
                pendingInterfaceSettings = nil
            } else if let oldValue, hasLoadedSettings {
                let saved = settingsStore.load()
                if saved.selectedInterfaceId == oldValue.id { pendingInterfaceSettings = saved }
            }
            if let oldValue, let selectedInterface,
               oldValue.systemInterfaceId == selectedInterface.systemInterfaceId,
               oldValue.ipv4Address == selectedInterface.ipv4Address {
                if oldValue.subnetMask != selectedInterface.subnetMask {
                    refreshMaskDefaults(from: oldValue.subnetMask, to: selectedInterface)
                }
                return
            }
            if let oldValue, oldValue.systemInterfaceId != selectedInterface?.systemInterfaceId {
                leases.removeAll()
            } else if let selectedInterface, !leases.isEmpty {
                let mask = selectedInterface.subnetMask
                let server = selectedInterface.ipv4Address
                leases.removeAll { $0.assignedAddress == server || !$0.assignedAddress.isInSameSubnet(as: server, mask: mask) }
            }
            populateDefaults(force: true)
            recalculatePool()
        }
    }
    @Published public var startIPText = "" {
        didSet { if editingAddressFields && oldValue != startIPText { usesCustomPool = true } }
    }
    @Published public var endIPText = "" {
        didSet { if editingAddressFields && oldValue != endIPText { usesCustomPool = true } }
    }
    @Published public var subnetMaskText = "" {
        didSet {
            if editingAddressFields, oldValue != subnetMaskText {
                usesCustomSubnetMask = normalizedAddressInput(subnetMaskText) != selectedInterface?.subnetMask.description
            }
        }
    }
    @Published public var gatewayText = ""
    @Published public var dnsText = ""
    @Published public var leaseDurationMinutes = 0 {
        didSet {
            guard oldValue != leaseDurationMinutes else { return }
            let bounded = min(10_080, max(0, leaseDurationMinutes))
            if bounded != leaseDurationMinutes {
                leaseDurationMinutes = bounded
            }
            guard !isRestoringSettings else { return }
            persistSettingsIfLoaded()
        }
    }
    @Published public var poolRangeText = "请选择网卡并输入地址池"
    @Published public var status: ServiceStatus = .stopped
    @Published public var leases: [DHCPLease] = [] {
        didSet { scheduleLeaseExpiry() }
    }
    @Published public var logs: [String] = []
    @Published public var errorMessage: String?
    @Published public var preflightStatusText = "启动前检查：待检查"
    @Published public var diagnosticsExportMessage: String?
    @Published public var autoStartOnInterfaceAttach = true {
        didSet {
            guard oldValue != autoStartOnInterfaceAttach else { return }
            guard !isRestoringSettings else { return }
            persistSettingsIfLoaded()
            logs.insert(autoStartOnInterfaceAttach ? "已开启：插入有线网卡时自动启用 DHCP" : "已关闭：插入有线网卡时不自动启用 DHCP", at: 0)
        }
    }
    @Published public var reconnectGraceSeconds: TimeInterval = 45 {
        didSet {
            guard oldValue != reconnectGraceSeconds else { return }
            guard !isRestoringSettings else { return }
            reconnectGraceSeconds = max(0.05, min(300, reconnectGraceSeconds))
            persistSettingsIfLoaded()
        }
    }
    @Published public private(set) var isWaitingForReconnect = false

    private let interfaceProvider: NetworkInterfaceProviding
    private let helperClient: HelperClientProtocol
    private let conflictChecker: PoolConflictChecking
    private let settingsStore: AppSettingsStoring
    private let startTimeoutSeconds: TimeInterval
    @Published private var isMaintainingHelper = false
    private var hasLoadedSettings = false
    private var pendingInterfaceSettings: DHCPToolAppSettings?
    private var usesCustomPool = false
    private var usesCustomSubnetMask = false
    private var applyingDefaults = false
    private var editingAddressFields: Bool { !isRestoringSettings && !applyingDefaults }
    private var isRestoringSettings = false
    private var hasCompletedInitialInterfaceRefresh = false
    private var pendingReconnectInterface: NetworkInterface?
    private var leaseExpiryTask: Task<Void, Never>?
    private var reconnectGraceTask: Task<Void, Never>?
    private var startAttemptGeneration: UInt64 = 0
    private var pendingStart: (requestID: UUID, task: Task<Void, Error>)?
    private var service: (requestID: UUID, config: DHCPConfig)?

    public init(
        interfaceProvider: NetworkInterfaceProviding = NetworkInterfaceProvider(),
        helperClient: HelperClientProtocol = XPCHelperClient(),
        conflictChecker: PoolConflictChecking = ActivePoolConflictChecker(),
        settingsStore: AppSettingsStoring = UserDefaultsAppSettingsStore(),
        startTimeoutSeconds: TimeInterval = 8,
        reconnectGraceSeconds: TimeInterval = 45,
        leaseDurationMinutes: Int = 0
    ) {
        self.interfaceProvider = interfaceProvider
        self.helperClient = helperClient
        self.conflictChecker = conflictChecker
        self.settingsStore = settingsStore
        self.startTimeoutSeconds = startTimeoutSeconds
        self.reconnectGraceSeconds = reconnectGraceSeconds
        self.leaseDurationMinutes = min(10_080, max(0, leaseDurationMinutes))
        bindService(nil)
    }

    private func bindService(_ binding: (requestID: UUID, config: DHCPConfig)?) {
        service = binding
        let requestID = binding?.requestID
        // Helper and XPC notifications can originate on any queue. Only the
        // inner task owns UI state, including the final session ID check.
        helperClient.setEventHandler(for: requestID) { @Sendable [weak self] event in
            Task { @MainActor [weak self] in
                // Recheck after the actor hop. A stop or a later start may have
                // completed while this notification was waiting for the UI.
                guard let self, self.service?.requestID == requestID else { return }
                switch event {
                case .leaseAssigned, .leaseReleased, .leasesClearedOnDisconnect:
                    guard requestID != nil else { return }
                case .statusChanged, .logEvent:
                    break
                }
                self.handle(event: event)
            }
        }
    }

    public var canEditConfiguration: Bool {
        status == .stopped || isError
    }

    public var primaryButtonTitle: String {
        switch status {
        case .starting:
            return "启动中..."
        case .running:
            return "停止 DHCP"
        case .stopping:
            return "停止中..."
        case .stopped, .error:
            return "启动 DHCP"
        }
    }

    public var canUsePrimaryButton: Bool {
        guard !isMaintainingHelper else { return false }
        switch status {
        case .starting, .stopping:
            return false
        case .stopped, .running, .error:
            return true
        }
    }

    public var canRepairHelper: Bool {
        guard !isMaintainingHelper else { return false }
        switch status {
        case .stopped, .error:
            return true
        case .starting, .running, .stopping:
            return false
        }
    }

    public var canUninstallHelper: Bool {
        canRepairHelper
    }

    public var isError: Bool {
        if case .error = status { return true }
        return false
    }

    public var fieldGuideSteps: [FieldGuideStep] {
        FieldGuideBuilder.steps(
            selectedInterface: selectedInterface,
            startIPText: startIPText,
            endIPText: endIPText,
            poolRangeText: poolRangeText,
            status: status,
            leases: leases,
            errorMessage: errorMessage
        )
    }

    public func refreshInterfaces() async throws {
        let previousAdapters = Set(interfaces.map(\.systemInterfaceId))
        let previousSelectedInterface = selectedInterface
        let refreshedInterfaces = try interfaceProvider.wiredIPv4Interfaces()
        interfaces = refreshedInterfaces
        restoreSettingsIfNeeded()
        pruneExpiredLeases()

        // A bind uses the exact interface and address captured by preflight.
        // A transient list update must not select a different NIC mid-command.
        if status == .starting || status == .stopping {
            hasCompletedInitialInterfaceRefresh = true
            return
        }

        if let previousSelectedInterface {
            if let matching = matchingInterface(for: previousSelectedInterface, in: interfaces) {
                selectedInterface = matching
                // The running service observes link changes directly and confirms
                // the reset via XPC. A stopped service has only the UI's saved leases.
                if status == .stopped, leaseDurationMinutes == 0, !leases.isEmpty,
                   interfaceProvider.linkStatesByInterfaceId()[matching.systemInterfaceId] == false {
                    leases.removeAll()
                    logs.insert("网卡 \(matching.displayName) 已断开，已释放保留的租约", at: 0)
                }
                if isWaitingForReconnect {
                    resumeAfterReconnect(with: matching)
                    hasCompletedInitialInterfaceRefresh = true
                    return
                }
                if status == .running {
                    hasCompletedInitialInterfaceRefresh = true
                    return
                }
            } else {
                if status == .running {
                    beginReconnectGrace(for: previousSelectedInterface)
                    hasCompletedInitialInterfaceRefresh = true
                    return
                }
                selectedInterface = interfaces.first
            }
        }
        if selectedInterface == nil, pendingInterfaceSettings == nil {
            selectedInterface = interfaces.first
        }
        populateDefaults(force: false)
        recalculatePool()

        let wasInitialized = hasCompletedInitialInterfaceRefresh
        hasCompletedInitialInterfaceRefresh = true
        // An address added to an existing adapter, or the insertion of an
        // unrelated adapter, must never start DHCP on the selected network.
        if wasInitialized, status == .stopped, !isMaintainingHelper, autoStartOnInterfaceAttach,
           let selectedInterface, !previousAdapters.contains(selectedInterface.systemInterfaceId) {
            await autoStartServiceIfPossible(triggerInterface: selectedInterface)
        }
    }

    public func recalculatePool() {
        guard let selectedInterface else {
            poolRangeText = interfaces.isEmpty ? "未找到可用于 DHCP 的有线网卡" : "请选择要使用的有线网卡"
            errorMessage = nil
            return
        }
        let trimmedStartIP = normalizedAddressInput(startIPText)
        guard !trimmedStartIP.isEmpty else {
            poolRangeText = "请输入开始 IP"
            errorMessage = nil
            return
        }
        guard isCompleteIPv4Input(trimmedStartIP) else {
            poolRangeText = "请输入完整开始 IP"
            errorMessage = nil
            return
        }
        let trimmedEndIP = normalizedAddressInput(endIPText)
        guard !trimmedEndIP.isEmpty else {
            poolRangeText = "请输入结束 IP"
            errorMessage = nil
            return
        }
        guard isCompleteIPv4Input(trimmedEndIP) else {
            poolRangeText = "请输入完整结束 IP"
            errorMessage = nil
            return
        }
        do {
            let start = try IPv4Address(trimmedStartIP)
            let end = try IPv4Address(trimmedEndIP)
            let subnetMask = try IPv4Address(normalizedAddressInput(subnetMaskText))
            let pool = try PoolCalculator.calculate(interface: selectedInterface, poolStart: start, poolEnd: end, subnetMask: subnetMask)
            if !normalizedAddressInput(gatewayText).isEmpty {
                _ = try IPv4Address(normalizedAddressInput(gatewayText))
            }
            _ = try dnsServersFromText()
            poolRangeText = "可分配范围：\(pool.poolStart.description) - \(pool.poolEnd.description)"
            errorMessage = nil
            persistSettings()
        } catch {
            poolRangeText = "地址池不可用"
            errorMessage = error.localizedDescription
        }
    }

    public func startService() async throws {
        // Enter the transitional state synchronously, before the first `await`,
        // so the primary button is disabled and a second tap cannot launch a
        // concurrent start during the (potentially slow) preflight scan.
        guard canEditConfiguration, !isMaintainingHelper else { return }
        startAttemptGeneration &+= 1
        let generation = startAttemptGeneration
        cancelReconnectGrace()
        pruneExpiredLeases()
        if service != nil { bindService(nil) }
        status = .starting
        do {
            let config = try await runStartupPreflight(generation: generation)
            guard generation == startAttemptGeneration else { throw CancellationError() }
            if config.releaseOnDisconnect, !leases.isEmpty,
               interfaceProvider.linkStatesByInterfaceId()[config.interfaceId] == false {
                leases.removeAll()
            }
            let retainedLeases = retainedLeasesForStart(config: config)
            try await startHelper(config: config, retainedLeases: retainedLeases, generation: generation)
            guard generation == startAttemptGeneration else { throw CancellationError() }
            // Preserve any ACK received during startup, but drop rows that
            // the new address pool cannot serve.
            leases = retainedLeasesForStart(config: config)
            errorMessage = nil
            status = .running
            if let bound = servingInterface(for: config), bound.subnetMask == selectedInterface?.subnetMask {
                selectedInterface = bound
            } else if let selectedInterface {
                beginReconnectGrace(for: selectedInterface)
            }
            logs.insert("DHCP 服务已启动", at: 0)
        } catch {
            guard generation == startAttemptGeneration else { throw CancellationError() }
            bindService(nil)
            // Roll back so configuration stays editable and the error surfaces.
            status = .stopped
            reconcileStoppedSelection()
            throw error
        }
    }

    public func stopService() async throws {
        guard status != .stopping else { return }
        startAttemptGeneration &+= 1
        let generation = startAttemptGeneration
        let pending = pendingStart
        pendingStart = nil
        pending?.task.cancel()
        cancelReconnectGrace()
        pruneExpiredLeases()
        status = .stopping
        do {
            try await helperClient.stop(requestID: pending?.requestID)
        } catch {
            if generation == startAttemptGeneration {
                bindService(nil)
                status = .error(error.localizedDescription)
            }
            throw error
        }
        guard generation == startAttemptGeneration else { return }
        bindService(nil)
        status = .stopped
        reconcileStoppedSelection()
        logs.insert("DHCP 服务已停止", at: 0)
        if leases.isEmpty {
            logs.insert("当前没有未到期租约需要保留", at: 0)
        } else {
            logs.insert("已保留未到期租约 \(leases.count) 条，关闭 App 前可继续按原 IP 访问 BMC", at: 0)
        }
    }

    public func repairHelper() async {
        guard canRepairHelper else { return }
        isMaintainingHelper = true
        defer { isMaintainingHelper = false }
        do {
            try await helperClient.repairHelperRegistration()
            status = .stopped
            errorMessage = nil
            preflightStatusText = "后台服务已重新注册"
            logs.insert("后台 Helper 已重新注册", at: 0)
        } catch {
            status = .stopped
            errorMessage = error.localizedDescription
            preflightStatusText = "后台服务修复失败：\(error.localizedDescription)"
        }
    }

    public func uninstallHelper() async {
        guard canUninstallHelper else { return }
        isMaintainingHelper = true
        defer { isMaintainingHelper = false }
        do {
            try await helperClient.uninstallHelperRegistration()
            status = .stopped
            errorMessage = nil
            preflightStatusText = "后台服务已卸载"
            logs.insert("后台 Helper 已卸载", at: 0)
        } catch {
            status = .stopped
            errorMessage = error.localizedDescription
            preflightStatusText = "后台服务卸载失败：\(error.localizedDescription)"
        }
    }

    public func resetConfiguration() {
        settingsStore.reset()
        pendingInterfaceSettings = nil
        if selectedInterface == nil { selectedInterface = interfaces.first }
        startIPText = ""
        endIPText = ""
        subnetMaskText = ""
        gatewayText = ""
        dnsText = ""
        isRestoringSettings = true
        leaseDurationMinutes = 0
        isRestoringSettings = false
        errorMessage = nil
        diagnosticsExportMessage = nil
        populateDefaults(force: true)
        recalculatePool()
        logs.insert("配置已重置为当前网卡默认值", at: 0)
    }

    public func clearLeases() {
        leases.removeAll()
        logs.insert("已手动清空租约记录", at: 0)
    }

    public func exportDiagnostics(to directory: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Desktop")) {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let fileName = "DHCP工具诊断-\(formatter.string(from: Date())).md"
        let destination = directory.appendingPathComponent(fileName)
        let snapshot = DiagnosticsSnapshot(
            generatedAt: Date(),
            osVersion: ProcessInfo.processInfo.operatingSystemVersionString,
            helperStatus: HelperRegistration().helperStatusDescription(),
            interfaces: interfaces,
            selectedInterface: selectedInterface,
            startIPText: startIPText,
            endIPText: endIPText,
            subnetMaskText: subnetMaskText,
            gatewayText: gatewayText,
            dnsText: dnsText,
            poolRangeText: poolRangeText,
            serviceStatus: status,
            preflightStatusText: preflightStatusText,
            leases: leases,
            logs: logs
        )

        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try DiagnosticsExporter.write(snapshot, to: destination)
            diagnosticsExportMessage = "诊断包已导出：\(destination.path)"
            logs.insert("诊断包已导出：\(destination.path)", at: 0)
        } catch {
            diagnosticsExportMessage = "诊断包导出失败：\(error.localizedDescription)"
            errorMessage = error.localizedDescription
        }
    }

    public func stopService(reason: String) async throws {
        try await stopService()
        logs.insert(reason, at: 0)
    }

    public func handlePrimaryButton() async {
        // Ignore taps while a start/stop transition is already in flight.
        guard canUsePrimaryButton else { return }
        do {
            if status == .running {
                try await stopService()
            } else {
                try await startService()
            }
        } catch is CancellationError {
            return
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    public func handle(event: HelperEvent) {
        switch event {
        case .statusChanged(let status):
            // Start/stop replies are scoped to the current command. A queued
            // status notification cannot undo a subsequent stop or restart.
            if case .error(let message) = status {
                // A service failure can arrive before its start reply. Invalidate
                // the attempt now so a late success cannot put the UI back in
                // running state with no event binding.
                if self.status == .starting {
                    startAttemptGeneration &+= 1
                    if let pending = pendingStart {
                        pendingStart = nil
                        pending.task.cancel()
                        let generation = startAttemptGeneration
                        Task { [weak self] in
                            guard let self, self.startAttemptGeneration == generation else { return }
                            try? await self.helperClient.stop(requestID: pending.requestID)
                        }
                    }
                }
                cancelReconnectGrace()
                bindService(nil)
                self.status = status
                errorMessage = message
            }
        case .leaseAssigned(let lease):
            let now = Date()
            guard lease.state == .acknowledged, lease.expiresAt > now else { return }
            // A queued notification from the old subnet may arrive after the
            // picker has switched or after the next helper has already started.
            if let config = service?.config {
                guard lease.assignedAddress >= config.poolStart, lease.assignedAddress <= config.poolEnd,
                      lease.assignedAddress != config.serverAddress else { return }
            } else if let selectedInterface {
                let mask = (try? IPv4Address(normalizedAddressInput(subnetMaskText))) ?? selectedInterface.subnetMask
                guard lease.assignedAddress != selectedInterface.ipv4Address,
                      lease.assignedAddress.isInSameSubnet(as: selectedInterface.ipv4Address, mask: mask) else { return }
            }
            if leases.contains(where: { ($0.id == lease.id || $0.assignedAddress == lease.assignedAddress) && $0.assignedAt > lease.assignedAt }) { return }
            leases = (leases.filter {
                $0.expiresAt > now && $0.id != lease.id && $0.assignedAddress != lease.assignedAddress
            } + [lease]).sorted { $0.assignedAddress < $1.assignedAddress }
        case .leasesClearedOnDisconnect:
            guard leaseDurationMinutes == 0 else { return }
            let count = leases.count
            leases.removeAll()
            logs.insert("网线已断开，已释放 \(count) 条租约，DHCP 继续监听", at: 0)
        case .leaseReleased(let lease):
            leases.removeAll { $0.id == lease.id && $0.assignedAddress == lease.assignedAddress && $0.assignedAt <= lease.assignedAt }
            logs.insert("收到客户端释放：\(lease.clientMacAddress) -> \(lease.assignedAddress.description)，已从活动租约中移除", at: 0)
        case .logEvent(let message):
            logs.insert(message, at: 0)
        }
    }

    private func runStartupPreflight(generation: UInt64) async throws -> DHCPConfig {
        do {
            var config = try makeCurrentConfig()
            try await helperClient.prepareForStart()
            guard generation == startAttemptGeneration else { throw CancellationError() }
            let current = try await validateStartup(config, generation: generation)
            if let previous = selectedInterface, previous.subnetMask != current.subnetMask {
                // A mask-only change preserves the adapter selection and user
                // overrides. Recheck the resulting pool before starting the helper.
                selectedInterface = current
                refreshMaskDefaults(from: previous.subnetMask, to: current)
                config = try makeCurrentConfig()
                let confirmed = try await validateStartup(config, generation: generation)
                guard confirmed.subnetMask == current.subnetMask else {
                    throw AppViewModelError.interfaceChanged(config.interfaceId, config.serverAddress)
                }
            }
            preflightStatusText = "启动前检查通过"
            logs.insert("启动前检查通过，分配地址时会主动检查 ARP 冲突", at: 0)
            return config
        } catch {
            guard generation == startAttemptGeneration else { throw CancellationError() }
            preflightStatusText = "启动前检查失败：\(error.localizedDescription)"
            throw error
        }
    }

    private func validateStartup(_ config: DHCPConfig, generation: UInt64) async throws -> NetworkInterface {
        let detected = try await conflictChecker.cachedUsedAddresses(in: config)
        guard generation == startAttemptGeneration else { throw CancellationError() }
        let conflicts = Set(detected.filter {
            $0 >= config.poolStart && $0 <= config.poolEnd && $0 != config.serverAddress
        }).sorted()
        if !conflicts.isEmpty {
            let error = AppViewModelError.addressConflict(conflicts)
            logs.insert("已阻止 DHCP 启动：\(error.localizedDescription)", at: 0)
            throw error
        }
        // An adapter notification can be waiting in the refresh debounce window.
        let previous = interfaces
        let latest = try await Task.detached(priority: .userInitiated) { [interfaceProvider] in
            try interfaceProvider.wiredIPv4Interfaces()
        }.value
        guard generation == startAttemptGeneration else { throw CancellationError() }
        if interfaces == previous { interfaces = latest }
        guard let current = servingInterface(for: config),
              let snapshot = servingInterface(for: config, in: latest),
              current.subnetMask == snapshot.subnetMask else {
            throw AppViewModelError.interfaceChanged(config.interfaceId, config.serverAddress)
        }
        return current
    }

    private func servingInterface(for config: DHCPConfig, in inventory: [NetworkInterface]? = nil) -> NetworkInterface? {
        (inventory ?? interfaces).first {
            $0.systemInterfaceId == config.interfaceId && $0.ipv4Address == config.serverAddress
        }
    }

    private func makeCurrentConfig() throws -> DHCPConfig {
        guard let selectedInterface else {
            throw AppViewModelError.missingInterface
        }
        let start = try IPv4Address(normalizedAddressInput(startIPText))
        let end = try IPv4Address(normalizedAddressInput(endIPText))
        let subnetMask = try IPv4Address(normalizedAddressInput(subnetMaskText))
        let routerAddress = try normalizedAddressInput(gatewayText).isEmpty ? nil : IPv4Address(normalizedAddressInput(gatewayText))
        return try PoolCalculator.makeConfig(
            interface: selectedInterface,
            poolStart: start,
            poolEnd: end,
            subnetMask: subnetMask,
            routerAddress: routerAddress,
            dnsServers: try dnsServersFromText(),
            leaseDurationSeconds: leaseDurationMinutes == 0
                ? 3_600
                : TimeInterval(leaseDurationMinutes * 60),
            releaseOnDisconnect: leaseDurationMinutes == 0
        )
    }

    // During start/stop, refreshes only update the inventory. Consume that
    // snapshot when editing resumes without triggering attach auto-start.
    private func reconcileStoppedSelection() {
        guard hasCompletedInitialInterfaceRefresh, pendingInterfaceSettings == nil else { return }
        let selection = selectedInterface.flatMap { matchingInterface(for: $0, in: interfaces) } ?? interfaces.first
        if selection != selectedInterface { selectedInterface = selection }
    }

    private func matchingInterface(for missingInterface: NetworkInterface, in candidates: [NetworkInterface]) -> NetworkInterface? {
        if let exact = candidates.first(where: {
            $0.systemInterfaceId == missingInterface.systemInterfaceId && $0.ipv4Address == missingInterface.ipv4Address
        }) {
            // Keep the original mask visible while the helper is still serving
            // it. Stopping will reconcile the defaults with the new network.
            if !canEditConfiguration, exact.subnetMask != missingInterface.subnetMask { return nil }
            return exact
        }
        // A running helper continues serving its original address. A second
        // IPv4 on this adapter cannot stand in for the missing address.
        guard canEditConfiguration else { return nil }
        if let sameSystemInterface = candidates.first(where: { $0.systemInterfaceId == missingInterface.systemInterfaceId }) {
            return sameSystemInterface
        }
        return candidates.first {
            $0.displayName == missingInterface.displayName
                && $0.ipv4Address == missingInterface.ipv4Address
                && $0.subnetMask == missingInterface.subnetMask
        }
    }

    private func beginReconnectGrace(for interface: NetworkInterface) {
        if isWaitingForReconnect {
            return
        }
        isWaitingForReconnect = true
        pendingReconnectInterface = interface
        let graceSeconds = reconnectGraceSeconds
        logs.insert("所选网卡 \(interface.displayName) 暂时不可用，DHCP 服务和未到期租约会继续保留；\(durationText(graceSeconds)) 秒后仍未恢复时会再次提示", at: 0)

        reconnectGraceTask?.cancel()
        reconnectGraceTask = Task { @MainActor [weak self] in
            let nanoseconds = UInt64(max(0.01, graceSeconds) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: nanoseconds)
            guard !Task.isCancelled else { return }
            self?.expireReconnectGrace(for: interface, graceSeconds: graceSeconds)
        }
    }

    private func cancelReconnectGrace() {
        reconnectGraceTask?.cancel()
        reconnectGraceTask = nil
        pendingReconnectInterface = nil
        isWaitingForReconnect = false
    }

    private func resumeAfterReconnect(with interface: NetworkInterface) {
        reconnectGraceTask?.cancel()
        reconnectGraceTask = nil
        pendingReconnectInterface = nil
        isWaitingForReconnect = false
        selectedInterface = interface
        logs.insert("所选网卡 \(interface.displayName) 已恢复，原 DHCP 服务和租约继续使用", at: 0)
    }

    private func expireReconnectGrace(for interface: NetworkInterface, graceSeconds: TimeInterval) {
        guard isWaitingForReconnect,
              pendingReconnectInterface?.id == interface.id,
              status == .running else {
            return
        }
        reconnectGraceTask = nil
        logs.insert("所选网卡 \(interface.displayName) 超过 \(durationText(graceSeconds)) 秒仍未恢复，DHCP 服务继续运行，未到期租约继续保留", at: 0)
    }

    private func autoStartServiceIfPossible(triggerInterface: NetworkInterface) async {
        let interfaceName = triggerInterface.displayName
        do {
            try await startService()
            logs.insert("检测到新有线网卡 \(interfaceName)，已自动启用 DHCP（可在配置中关闭）", at: 0)
        } catch is CancellationError {
            return
        } catch {
            errorMessage = error.localizedDescription
            logs.insert("检测到新有线网卡 \(interfaceName)，自动启用 DHCP 失败：\(error.localizedDescription)", at: 0)
        }
    }

    private func retainedLeasesForStart(config: DHCPConfig) -> [DHCPLease] {
        let now = Date()
        return leases.filter {
            $0.state == .acknowledged
                && $0.expiresAt > now
                && $0.assignedAddress >= config.poolStart
                && $0.assignedAddress <= config.poolEnd
                && $0.assignedAddress != config.serverAddress
        }
    }

    private func pruneExpiredLeases() {
        let now = Date()
        let originalCount = leases.count
        leases.removeAll { $0.expiresAt <= now }
        if originalCount != leases.count {
            logs.insert("已清理到期租约 \(originalCount - leases.count) 条", at: 0)
        }
    }

    private func scheduleLeaseExpiry() {
        leaseExpiryTask?.cancel()
        leaseExpiryTask = nil
        guard let next = leases.map(\.expiresAt).min() else { return }
        leaseExpiryTask = Task { @MainActor [weak self] in
            let seconds = min(604_800, max(0, next.timeIntervalSinceNow))
            do { try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
            catch { return }
            self?.pruneExpiredLeases()
        }
    }

    private func durationText(_ seconds: TimeInterval) -> String {
        if seconds.rounded() == seconds {
            return "\(Int(seconds))"
        }
        if seconds < 1 {
            return String(format: "%.2f", seconds)
        }
        return String(format: "%.1f", seconds)
    }

    private func matches(_ settings: DHCPToolAppSettings, on interface: NetworkInterface) -> Bool {
        guard let id = settings.selectedInterfaceId else { return false }
        if interface.id == id { return true }
        // Older versions stored only the BSD name. Never migrate by name
        // alone when the adapter now serves a different network.
        guard id == interface.systemInterfaceId,
              let start = try? IPv4Address(normalizedAddressInput(settings.startIPText)),
              let end = try? IPv4Address(normalizedAddressInput(settings.endIPText)) else { return false }
        return start.isInSameSubnet(as: interface.ipv4Address, mask: interface.subnetMask)
            && end.isInSameSubnet(as: interface.ipv4Address, mask: interface.subnetMask)
    }

    private func restoreSettingsIfNeeded() {
        if !hasLoadedSettings {
            hasLoadedSettings = true
            let settings = settingsStore.load()
            isRestoringSettings = true
            autoStartOnInterfaceAttach = settings.autoStartOnInterfaceAttach
            reconnectGraceSeconds = max(0.05, min(300, settings.reconnectGraceSeconds))
            leaseDurationMinutes = min(10_080, max(0, settings.leaseDurationMinutes))
            isRestoringSettings = false
            if settings.selectedInterfaceId != nil { pendingInterfaceSettings = settings }
        }
        // A USB adapter may not be enumerated on the first refresh. Do not
        // apply its pool or auto-start on another adapter or secondary IP.
        guard canEditConfiguration, let settings = pendingInterfaceSettings else { return }
        let candidates = interfaces.filter { matches(settings, on: $0) }
        // Multiple matches require an explicit choice. Selection then restores
        // the same pool using the same logic as automatic selection.
        if candidates.count == 1 { selectedInterface = candidates.first }
    }

    private func restorePool(_ settings: DHCPToolAppSettings, on savedInterface: NetworkInterface) {
        isRestoringSettings = true
        defer { isRestoringSettings = false }
        populateDefaults(force: true)

        let savedStart = try? IPv4Address(normalizedAddressInput(settings.startIPText))
        let savedEnd = try? IPv4Address(normalizedAddressInput(settings.endIPText))
        let mask = (try? IPv4Address(normalizedAddressInput(settings.subnetMaskText))) ?? savedInterface.subnetMask
        let previous = defaultRange(for: savedInterface.ipv4Address, mask: mask)
        usesCustomPool = settings.usesCustomPool == true || (
            (savedStart != nil && savedStart?.description != previous.start) ||
            (savedEnd != nil && savedEnd?.description != previous.end)
        )
        // With no saved system mask there is no evidence of an override.
        // Validate the custom pool against the live adapter before starting.
        usesCustomSubnetMask = settings.usesCustomSubnetMask ?? (
            settings.interfaceSubnetMaskText.map { $0 != mask.description } ?? false
        )
        if usesCustomSubnetMask { subnetMaskText = mask.description }
        if usesCustomPool {
            if let savedStart { startIPText = savedStart.description }
            if let savedEnd { endIPText = savedEnd.description }
        } else if usesCustomSubnetMask {
            startIPText = previous.start
            endIPText = previous.end
        }
    }

    private func persistSettings(preservingPoolFrom saved: DHCPToolAppSettings? = nil) {
        guard !isRestoringSettings else { return }
        var settings = saved ?? DHCPToolAppSettings(
            selectedInterfaceId: selectedInterface?.id,
            startIPText: startIPText,
            endIPText: endIPText,
            subnetMaskText: subnetMaskText,
            interfaceSubnetMaskText: selectedInterface?.subnetMask.description,
            usesCustomPool: usesCustomPool,
            usesCustomSubnetMask: usesCustomSubnetMask,
            gatewayText: gatewayText,
            dnsText: dnsText
        )
        settings.autoStartOnInterfaceAttach = autoStartOnInterfaceAttach
        settings.reconnectGraceSeconds = reconnectGraceSeconds
        settings.leaseDurationMinutes = leaseDurationMinutes
        settingsStore.save(settings)
    }

    private func persistSettingsIfLoaded() {
        guard hasLoadedSettings else { return }
        // Preference changes must not persist incomplete fields or replace a
        // pending adapter's pool. Only recalculatePool saves a validated range.
        persistSettings(preservingPoolFrom: settingsStore.load())
    }

    private func populateDefaults(force: Bool) {
        guard let selectedInterface else {
            return
        }

        applyingDefaults = true
        defer { applyingDefaults = false }
        if force {
            usesCustomPool = false
            usesCustomSubnetMask = false
            subnetMaskText = selectedInterface.subnetMask.description
            let defaults = defaultRange(for: selectedInterface.ipv4Address, mask: selectedInterface.subnetMask)
            startIPText = defaults.start
            endIPText = defaults.end
        }

        if force || normalizedAddressInput(gatewayText).isEmpty {
            gatewayText = selectedInterface.gatewayAddress?.description ?? ""
        }

        if force || normalizedAddressInput(dnsText).isEmpty {
            dnsText = selectedInterface.dnsServers.map(\.description).joined(separator: ", ")
        }
    }

    private func defaultRange(for server: IPv4Address, mask: IPv4Address) -> (start: String, end: String) {
        let network = server.networkAddress(mask: mask)
        let broadcast = server.broadcastAddress(mask: mask)
        guard broadcast.rawValue - network.rawValue > 2 else { return ("", "") }
        let last = IPv4Address(rawValue: broadcast.rawValue - 1)
        let first = server < last ? server.advanced(by: 1) : network.advanced(by: 1)
        let end = server == last ? IPv4Address(rawValue: last.rawValue - 1) : last
        return (first.description, end.description)
    }

    private func refreshMaskDefaults(from oldMask: IPv4Address, to new: NetworkInterface) {
        guard !usesCustomSubnetMask, oldMask != new.subnetMask else { return }
        applyingDefaults = true
        defer { applyingDefaults = false }
        subnetMaskText = new.subnetMask.description
        if !usesCustomPool {
            let current = defaultRange(for: new.ipv4Address, mask: new.subnetMask)
            startIPText = current.start
            endIPText = current.end
        }
        leases.removeAll { !$0.assignedAddress.isInSameSubnet(as: new.ipv4Address, mask: new.subnetMask) }
        recalculatePool()
    }

    private func normalizedAddressInput(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.filter(\.isNumber).isEmpty {
            return ""
        }
        return trimmed
    }

    private func isCompleteIPv4Input(_ value: String) -> Bool {
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts.allSatisfy { !$0.isEmpty }
    }

    private func dnsServersFromText() throws -> [IPv4Address] {
        try dnsText
            .split { $0 == "," || $0 == " " || $0 == "\n" || $0 == "\t" || $0 == "，" }
            .map { try IPv4Address(String($0)) }
    }

    private func withTimeout<T: Sendable>(
        seconds: TimeInterval,
        operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        try await withCheckedThrowingContinuation { continuation in
            let race = TimeoutRace<T>()
            let operationTask = Task {
                do {
                    let value = try await operation()
                    race.resume(.success(value), continuation: continuation)
                } catch {
                    race.resume(.failure(error), continuation: continuation)
                }
            }
            race.setOperationTask(operationTask)

            Task {
                let nanoseconds = UInt64(max(0.1, seconds) * 1_000_000_000)
                try? await Task.sleep(nanoseconds: nanoseconds)
                race.resume(.failure(AppViewModelError.startTimeout), continuation: continuation)
            }
        }
    }

    private func startHelper(config: DHCPConfig, retainedLeases: [DHCPLease], generation: UInt64) async throws {
        let requestID = UUID()
        bindService((requestID, config))
        let helperClient = helperClient
        let startTask = Task { @MainActor [weak self] in
            try Task.checkCancellation()
            guard let bound = self?.servingInterface(for: config),
                  bound.subnetMask == self?.selectedInterface?.subnetMask else {
                throw AppViewModelError.interfaceChanged(config.interfaceId, config.serverAddress)
            }
            try await helperClient.start(
                config: config,
                retainedLeases: retainedLeases,
                requestID: requestID
            )
            // Some helpers finish binding after the cancellation and the
            // first stop have both returned. Clean up that request only.
            if Task.isCancelled, let self,
               self.startAttemptGeneration == generation || self.status == .stopped || self.status == .stopping || self.isError {
                try? await helperClient.stop(requestID: requestID)
            }
        }
        pendingStart = (requestID, startTask)
        defer {
            if pendingStart?.requestID == requestID { pendingStart = nil }
        }

        do {
            try await withTimeout(seconds: startTimeoutSeconds) {
                try await startTask.value
            }
        } catch {
            guard generation == startAttemptGeneration else { throw CancellationError() }
            guard case AppViewModelError.startTimeout = error else {
                startTask.cancel()
                throw error
            }

            startTask.cancel()
            Task {
                try? await helperClient.stop(requestID: requestID)
            }
            throw error
        }
    }
}

private final class TimeoutRace<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var didResume = false
    private var operationTask: Task<Void, Never>?

    func setOperationTask(_ task: Task<Void, Never>) {
        lock.lock()
        if didResume {
            lock.unlock()
            task.cancel()
            return
        }
        operationTask = task
        lock.unlock()
    }

    func resume(_ result: Result<T, Error>, continuation: CheckedContinuation<T, any Error>) {
        lock.lock()
        guard !didResume else {
            lock.unlock()
            return
        }
        didResume = true
        let taskToCancel = operationTask
        operationTask = nil
        lock.unlock()

        taskToCancel?.cancel()
        switch result {
        case .success(let value):
            continuation.resume(returning: value)
        case .failure(let error):
            continuation.resume(throwing: error)
        }
    }
}

public enum AppViewModelError: Error, LocalizedError, Sendable {
    case addressConflict([IPv4Address])
    case missingInterface
    case interfaceChanged(String, IPv4Address)
    case startTimeout

    public var errorDescription: String? {
        switch self {
        case .addressConflict(let addresses):
            let text = addresses.prefix(5).map(\.description).joined(separator: "、")
            let suffix = addresses.count > 5 ? " 等 \(addresses.count) 个地址" : ""
            return "地址池已有设备响应：\(text)\(suffix)"
        case .missingInterface:
            return "请先选择网络接口"
        case .interfaceChanged(let interface, let address):
            return "网卡 \(interface) 或地址 \(address) 已不可用，请重新选择后启动 DHCP"
        case .startTimeout:
            return "启动 DHCP 超时，请确认后台 Helper 已授权后重试"
        }
    }
}
