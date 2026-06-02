import Foundation
import DHCPToolShared

@MainActor
public final class AppViewModel: ObservableObject {
    @Published public var interfaces: [NetworkInterface] = []
    @Published public var selectedInterface: NetworkInterface? {
        didSet {
            guard oldValue?.id != selectedInterface?.id else { return }
            guard canEditConfiguration else { return }
            populateDefaults(force: true)
            recalculatePool()
        }
    }
    @Published public var startIPText = ""
    @Published public var endIPText = ""
    @Published public var subnetMaskText = ""
    @Published public var gatewayText = ""
    @Published public var dnsText = ""
    @Published public var poolRangeText = "请选择网卡并输入地址池"
    @Published public var status: ServiceStatus = .stopped
    @Published public var leases: [DHCPLease] = []
    @Published public var logs: [String] = []
    @Published public var errorMessage: String?
    @Published public var preflightStatusText = "启动前检查：待检查"
    @Published public var diagnosticsExportMessage: String?

    private let interfaceProvider: NetworkInterfaceProviding
    private let helperClient: HelperClientProtocol
    private let conflictChecker: PoolConflictChecking
    private let settingsStore: AppSettingsStoring
    private let startTimeoutSeconds: TimeInterval
    private var hasLoadedSettings = false

    public init(
        interfaceProvider: NetworkInterfaceProviding = NetworkInterfaceProvider(),
        helperClient: HelperClientProtocol = XPCHelperClient(),
        conflictChecker: PoolConflictChecking = ActivePoolConflictChecker(),
        settingsStore: AppSettingsStoring = UserDefaultsAppSettingsStore(),
        startTimeoutSeconds: TimeInterval = 8
    ) {
        self.interfaceProvider = interfaceProvider
        self.helperClient = helperClient
        self.conflictChecker = conflictChecker
        self.settingsStore = settingsStore
        self.startTimeoutSeconds = startTimeoutSeconds
        self.helperClient.onEvent = { [weak self] event in
            Task { @MainActor in
                self?.handle(event: event)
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
        switch status {
        case .starting, .stopping:
            return false
        case .stopped, .running, .error:
            return true
        }
    }

    public var canRepairHelper: Bool {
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
        let previousSelectedId = selectedInterface?.id
        interfaces = try interfaceProvider.wiredIPv4Interfaces()
        restoreSettingsIfNeeded()
        if let previousSelectedId, !interfaces.contains(where: { $0.id == previousSelectedId }), status == .running {
            try await stopService(reason: "所选网卡已断开，DHCP 服务已停止")
            selectedInterface = interfaces.first
            return
        }
        if selectedInterface == nil {
            selectedInterface = interfaces.first
        }
        populateDefaultsForSelectionChange(previousSelectedId: previousSelectedId)
        recalculatePool()
    }

    public func recalculatePool() {
        guard let selectedInterface else {
            poolRangeText = "未找到已配置 IPv4 的有线网卡"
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
        let config = try await runStartupPreflight()
        status = .starting
        try await withTimeout(seconds: startTimeoutSeconds) {
            try await self.helperClient.start(config: config)
        }
        status = .running
        logs.insert("DHCP 服务已启动", at: 0)
    }

    public func stopService() async throws {
        status = .stopping
        try await helperClient.stop()
        status = .stopped
        leases.removeAll()
        logs.insert("DHCP 服务已停止", at: 0)
        logs.insert("已清空本机租约记录；对端 BMC 需重新 DHCP 或等待短租约过期", at: 0)
    }

    public func repairHelper() async {
        guard canRepairHelper else { return }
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
        do {
            if status == .running {
                try await stopService()
            }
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
        startIPText = ""
        endIPText = ""
        subnetMaskText = ""
        gatewayText = ""
        dnsText = ""
        errorMessage = nil
        diagnosticsExportMessage = nil
        populateDefaults(force: true)
        recalculatePool()
        logs.insert("配置已重置为当前网卡默认值", at: 0)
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
        do {
            if status == .running {
                try await stopService()
            } else {
                try await startService()
            }
        } catch {
            status = .stopped
            errorMessage = error.localizedDescription
        }
    }

    public func handle(event: HelperEvent) {
        switch event {
        case .statusChanged(let status):
            self.status = status
            if case .error(let message) = status {
                errorMessage = message
            }
        case .leaseAssigned(let lease):
            leases.removeAll { $0.clientMacAddress == lease.clientMacAddress }
            leases.append(lease)
            leases.sort { $0.assignedAddress < $1.assignedAddress }
        case .logEvent(let message):
            logs.insert(message, at: 0)
        }
    }

    private func runStartupPreflight() async throws -> DHCPConfig {
        do {
            let config = try makeCurrentConfig()
            try await helperClient.prepareForStart()
            let conflicts = await conflictChecker.usedAddresses(in: config)
            guard conflicts.isEmpty else {
                throw AppViewModelError.addressConflict(conflicts)
            }
            preflightStatusText = "启动前检查通过"
            logs.insert("启动前检查通过", at: 0)
            return config
        } catch {
            preflightStatusText = "启动前检查失败：\(error.localizedDescription)"
            throw error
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
            dnsServers: try dnsServersFromText()
        )
    }

    private func restoreSettingsIfNeeded() {
        guard !hasLoadedSettings else {
            return
        }
        hasLoadedSettings = true

        let settings = settingsStore.load()
        if let selectedInterfaceId = settings.selectedInterfaceId,
           let savedInterface = interfaces.first(where: { $0.id == selectedInterfaceId }) {
            selectedInterface = savedInterface
        }
        if !settings.startIPText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            startIPText = settings.startIPText
        }
        if !settings.endIPText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            endIPText = settings.endIPText
        }
        if !settings.subnetMaskText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            subnetMaskText = settings.subnetMaskText
        }
        if !settings.gatewayText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            gatewayText = settings.gatewayText
        }
        if !settings.dnsText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            dnsText = settings.dnsText
        }
    }

    private func persistSettings() {
        settingsStore.save(DHCPToolAppSettings(
            selectedInterfaceId: selectedInterface?.id,
            startIPText: startIPText,
            endIPText: endIPText,
            subnetMaskText: subnetMaskText,
            gatewayText: gatewayText,
            dnsText: dnsText
        ))
    }

    private func populateDefaultsIfNeeded() {
        populateDefaults(force: false)
    }

    private func populateDefaultsForSelectionChange(previousSelectedId: String?) {
        let didSelectDifferentAddress = previousSelectedId != nil && previousSelectedId != selectedInterface?.id
        populateDefaults(force: didSelectDifferentAddress)
    }

    private func populateDefaults(force: Bool) {
        guard let selectedInterface else {
            return
        }

        if force || normalizedAddressInput(subnetMaskText).isEmpty {
            subnetMaskText = selectedInterface.subnetMask.description
        }

        if force || normalizedAddressInput(gatewayText).isEmpty {
            gatewayText = selectedInterface.gatewayAddress?.description ?? selectedInterface.ipv4Address.description
        }

        if force || normalizedAddressInput(dnsText).isEmpty {
            dnsText = selectedInterface.dnsServers.map(\.description).joined(separator: ", ")
        }

        let mask = (try? IPv4Address(normalizedAddressInput(subnetMaskText))) ?? selectedInterface.subnetMask
        let network = selectedInterface.ipv4Address.networkAddress(mask: mask)
        let broadcast = selectedInterface.ipv4Address.broadcastAddress(mask: mask)
        let server = selectedInterface.ipv4Address

        if force || normalizedAddressInput(startIPText).isEmpty {
            let firstCandidate: IPv4Address
            if server.rawValue + 1 < broadcast.rawValue {
                firstCandidate = server.advanced(by: 1)
            } else {
                firstCandidate = network.advanced(by: 1)
            }

            if firstCandidate != server, firstCandidate > network, firstCandidate < broadcast {
                startIPText = firstCandidate.description
            }
        }

        if force || normalizedAddressInput(endIPText).isEmpty {
            let lastUsable = IPv4Address(rawValue: broadcast.rawValue - 1)
            if lastUsable != server, lastUsable > network, lastUsable < broadcast {
                endIPText = lastUsable.description
            }
        }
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
    case startTimeout

    public var errorDescription: String? {
        switch self {
        case .addressConflict(let addresses):
            let text = addresses.prefix(5).map(\.description).joined(separator: "、")
            let suffix = addresses.count > 5 ? " 等 \(addresses.count) 个地址" : ""
            return "地址池已有设备响应：\(text)\(suffix)"
        case .missingInterface:
            return "请先选择有线网卡"
        case .startTimeout:
            return "启动 DHCP 超时，请确认后台 Helper 已授权后重试"
        }
    }
}
