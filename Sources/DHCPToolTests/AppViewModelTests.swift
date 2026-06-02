import Foundation
import DHCPToolAppCore
import DHCPServerCore
import DHCPToolShared

let appViewModelTests: [TestCase] = [
    TestCase(name: "AppViewModelTests.refreshSetsDefaultStartIPWithoutError") {
        let interface = NetworkInterface(
            id: "en5",
            displayName: "USB LAN",
            ipv4Address: try IPv4Address("10.10.10.100"),
            subnetMask: try IPv4Address("255.255.255.0"),
            isWired: true,
            isActive: true
        )
        let viewModel = await MainActor.run {
            AppViewModel(
                interfaceProvider: StubInterfaceProvider(interfaces: [interface]),
                helperClient: MockHelperClient(),
                settingsStore: InMemoryAppSettingsStore()
            )
        }

        try await viewModel.refreshInterfaces()

        try await MainActor.run {
            try expectEqual(viewModel.startIPText, "10.10.10.101")
            try expectEqual(viewModel.endIPText, "10.10.10.254")
            try expectEqual(viewModel.poolRangeText, "可分配范围：10.10.10.101 - 10.10.10.254")
            try expectEqual(viewModel.status, .stopped)
            try expectEqual(viewModel.errorMessage, nil)
        }
    },
    TestCase(name: "AppViewModelTests.emptyStartIPShowsPromptWithoutErrorState") {
        let interface = NetworkInterface(
            id: "en5",
            displayName: "USB LAN",
            ipv4Address: try IPv4Address("10.10.10.100"),
            subnetMask: try IPv4Address("255.255.255.0"),
            isWired: true,
            isActive: true
        )
        let viewModel = await MainActor.run {
            AppViewModel(
                interfaceProvider: StubInterfaceProvider(interfaces: [interface]),
                helperClient: MockHelperClient(),
                settingsStore: InMemoryAppSettingsStore()
            )
        }

        try await viewModel.refreshInterfaces()

        try await MainActor.run {
            viewModel.startIPText = ""
            viewModel.recalculatePool()

            try expectEqual(viewModel.poolRangeText, "请输入开始 IP")
            try expectEqual(viewModel.status, .stopped)
            try expectEqual(viewModel.errorMessage, nil)
        }
    },
    TestCase(name: "AppViewModelTests.segmentedBlankStartIPShowsPromptWithoutErrorState") {
        let interface = NetworkInterface(
            id: "en5",
            displayName: "USB LAN",
            ipv4Address: try IPv4Address("10.10.10.100"),
            subnetMask: try IPv4Address("255.255.255.0"),
            isWired: true,
            isActive: true
        )
        let viewModel = await MainActor.run {
            AppViewModel(
                interfaceProvider: StubInterfaceProvider(interfaces: [interface]),
                helperClient: MockHelperClient(),
                settingsStore: InMemoryAppSettingsStore()
            )
        }

        try await viewModel.refreshInterfaces()

        try await MainActor.run {
            viewModel.startIPText = "..."
            viewModel.recalculatePool()

            try expectEqual(viewModel.poolRangeText, "请输入开始 IP")
            try expectEqual(viewModel.errorMessage, nil)
        }
    },
    TestCase(name: "AppViewModelTests.refreshTreatsSegmentedBlankStartIPAsEmpty") {
        let interface = NetworkInterface(
            id: "en5",
            displayName: "USB LAN",
            ipv4Address: try IPv4Address("10.10.10.100"),
            subnetMask: try IPv4Address("255.255.255.0"),
            isWired: true,
            isActive: true
        )
        let viewModel = await MainActor.run {
            AppViewModel(
                interfaceProvider: StubInterfaceProvider(interfaces: [interface]),
                helperClient: MockHelperClient(),
                settingsStore: InMemoryAppSettingsStore()
            )
        }

        await MainActor.run {
            viewModel.startIPText = "..."
        }
        try await viewModel.refreshInterfaces()

        try await MainActor.run {
            try expectEqual(viewModel.startIPText, "10.10.10.101")
            try expectEqual(viewModel.poolRangeText, "可分配范围：10.10.10.101 - 10.10.10.254")
            try expectEqual(viewModel.errorMessage, nil)
        }
    },
    TestCase(name: "AppViewModelTests.refreshSelectsFirstInterfaceAndShowsPoolRange") {
        let interface = NetworkInterface(
            id: "en5",
            displayName: "USB LAN",
            ipv4Address: try IPv4Address("192.168.8.1"),
            subnetMask: try IPv4Address("255.255.255.0"),
            isWired: true,
            isActive: true
        )
        let viewModel = await MainActor.run {
            AppViewModel(
                interfaceProvider: StubInterfaceProvider(interfaces: [interface]),
                helperClient: MockHelperClient(),
                settingsStore: InMemoryAppSettingsStore()
            )
        }

        try await viewModel.refreshInterfaces()
        try await MainActor.run {
            viewModel.startIPText = "192.168.8.50"
            viewModel.endIPText = "192.168.8.80"
            viewModel.recalculatePool()

            try expectEqual(viewModel.selectedInterface?.id, "en5")
            try expectEqual(viewModel.poolRangeText, "可分配范围：192.168.8.50 - 192.168.8.80")
        }
    },
    TestCase(name: "AppViewModelTests.refreshRestoresSavedConfiguration") {
        let interfaces = [
            NetworkInterface(
                id: "en5",
                displayName: "USB LAN 1",
                ipv4Address: try IPv4Address("10.10.10.100"),
                subnetMask: try IPv4Address("255.255.255.0"),
                isWired: true,
                isActive: true
            ),
            NetworkInterface(
                id: "en7",
                displayName: "USB LAN 2",
                ipv4Address: try IPv4Address("192.168.8.1"),
                subnetMask: try IPv4Address("255.255.255.0"),
                isWired: true,
                isActive: true
            )
        ]
        let store = InMemoryAppSettingsStore(settings: DHCPToolAppSettings(
            selectedInterfaceId: "en7",
            startIPText: "192.168.8.50",
            endIPText: "192.168.8.80"
        ))
        let viewModel = await MainActor.run {
            AppViewModel(
                interfaceProvider: StubInterfaceProvider(interfaces: interfaces),
                helperClient: MockHelperClient(),
                settingsStore: store
            )
        }

        try await viewModel.refreshInterfaces()

        try await MainActor.run {
            try expectEqual(viewModel.selectedInterface?.id, "en7")
            try expectEqual(viewModel.startIPText, "192.168.8.50")
            try expectEqual(viewModel.endIPText, "192.168.8.80")
            try expectEqual(viewModel.poolRangeText, "可分配范围：192.168.8.50 - 192.168.8.80")
        }
    },
    TestCase(name: "AppViewModelTests.selectingSecondAddressOnSameInterfaceUsesThatSubnetAndSystemInterface") {
        let interfaces = [
            NetworkInterface(
                id: "en5@10.10.10.100",
                systemInterfaceId: "en5",
                displayName: "USB LAN",
                ipv4Address: try IPv4Address("10.10.10.100"),
                subnetMask: try IPv4Address("255.255.255.0"),
                gatewayAddress: try IPv4Address("10.10.10.1"),
                dnsServers: [try IPv4Address("10.10.10.1")],
                isWired: true,
                isActive: true
            ),
            NetworkInterface(
                id: "en5@192.168.8.1",
                systemInterfaceId: "en5",
                displayName: "USB LAN",
                ipv4Address: try IPv4Address("192.168.8.1"),
                subnetMask: try IPv4Address("255.255.255.0"),
                gatewayAddress: try IPv4Address("192.168.8.1"),
                dnsServers: [try IPv4Address("192.168.8.1")],
                isWired: true,
                isActive: true
            )
        ]
        let helper = MockHelperClient()
        let viewModel = await MainActor.run {
            AppViewModel(
                interfaceProvider: StubInterfaceProvider(interfaces: interfaces),
                helperClient: helper,
                settingsStore: InMemoryAppSettingsStore()
            )
        }

        try await viewModel.refreshInterfaces()
        await MainActor.run {
            viewModel.selectedInterface = interfaces[1]
            viewModel.resetConfiguration()
        }
        try await viewModel.startService()

        try await MainActor.run {
            try expectEqual(viewModel.selectedInterface?.id, "en5@192.168.8.1")
            try expectEqual(viewModel.selectedInterface?.systemInterfaceId, "en5")
            try expectEqual(viewModel.startIPText, "192.168.8.2")
            try expectEqual(viewModel.endIPText, "192.168.8.254")
            try expectEqual(viewModel.gatewayText, "192.168.8.1")
            try expectEqual(viewModel.dnsText, "192.168.8.1")
            try expectEqual(helper.startedConfig?.interfaceId, "en5")
            try expectEqual(helper.startedConfig?.serverAddress.description, "192.168.8.1")
        }
    },
    TestCase(name: "AppViewModelTests.recalculatePersistsConfiguration") {
        let interface = NetworkInterface(
            id: "en5",
            displayName: "USB LAN",
            ipv4Address: try IPv4Address("10.10.10.100"),
            subnetMask: try IPv4Address("255.255.255.0"),
            isWired: true,
            isActive: true
        )
        let store = InMemoryAppSettingsStore()
        let viewModel = await MainActor.run {
            AppViewModel(
                interfaceProvider: StubInterfaceProvider(interfaces: [interface]),
                helperClient: MockHelperClient(),
                settingsStore: store
            )
        }

        try await viewModel.refreshInterfaces()
        try await MainActor.run {
            viewModel.startIPText = "10.10.10.120"
            viewModel.endIPText = "10.10.10.130"
            viewModel.recalculatePool()

            try expectEqual(store.settings.selectedInterfaceId, "en5")
            try expectEqual(store.settings.startIPText, "10.10.10.120")
            try expectEqual(store.settings.endIPText, "10.10.10.130")
        }
    },
    TestCase(name: "AppViewModelTests.startSendsConfigToHelperAndLocksRunningState") {
        let interface = NetworkInterface(
            id: "en5",
            displayName: "USB LAN",
            ipv4Address: try IPv4Address("192.168.8.1"),
            subnetMask: try IPv4Address("255.255.255.0"),
            gatewayAddress: try IPv4Address("192.168.8.1"),
            dnsServers: [try IPv4Address("192.168.8.1"), try IPv4Address("8.8.8.8")],
            isWired: true,
            isActive: true
        )
        let helper = MockHelperClient()
        let viewModel = await MainActor.run {
            AppViewModel(
                interfaceProvider: StubInterfaceProvider(interfaces: [interface]),
                helperClient: helper,
                settingsStore: InMemoryAppSettingsStore()
            )
        }

        try await viewModel.refreshInterfaces()
        await MainActor.run {
            viewModel.startIPText = "192.168.8.50"
            viewModel.endIPText = "192.168.8.80"
        }
        try await viewModel.startService()

        try await MainActor.run {
            try expectEqual(helper.startedConfig?.poolStart.description, "192.168.8.50")
            try expectEqual(helper.startedConfig?.poolEnd.description, "192.168.8.80")
            try expectEqual(helper.startedConfig?.leaseDurationSeconds, 60)
            try expectEqual(helper.startedConfig?.subnetMask.description, "255.255.255.0")
            try expectEqual(helper.startedConfig?.routerAddress?.description, "192.168.8.1")
            try expectEqual(helper.startedConfig?.dnsServers.map(\.description), ["192.168.8.1", "8.8.8.8"])
            try expectEqual(viewModel.status, .running)
        }
    },
    TestCase(name: "AppViewModelTests.localDevelopmentStartRunsWithoutHelperUnavailableBanner") {
        let interface = NetworkInterface(
            id: "en5",
            displayName: "USB LAN",
            ipv4Address: try IPv4Address("10.10.10.100"),
            subnetMask: try IPv4Address("255.255.255.0"),
            isWired: true,
            isActive: true
        )
        let transport = RecordingTransport()
        let helper = LocalDevelopmentHelperClient(transportFactory: { transport })
        let viewModel = await MainActor.run {
            AppViewModel(
                interfaceProvider: StubInterfaceProvider(interfaces: [interface]),
                helperClient: helper,
                settingsStore: InMemoryAppSettingsStore()
            )
        }

        try await viewModel.refreshInterfaces()
        try await viewModel.startService()
        try await Task.sleep(nanoseconds: 50_000_000)

        try await MainActor.run {
            try expectEqual(viewModel.status, .running)
            try expectEqual(viewModel.errorMessage, nil)
            try expect(
                viewModel.logs.contains { $0.contains("开发模式") },
                "Local development start should explain that DHCP runs in the app process"
            )
        }
        try expectEqual(transport.openedInterfaceId, "en5")

        try await viewModel.stopService()
    },
    TestCase(name: "AppViewModelTests.startFailureKeepsConfigurationEditable") {
        let interface = NetworkInterface(
            id: "en5",
            displayName: "USB LAN",
            ipv4Address: try IPv4Address("10.10.10.100"),
            subnetMask: try IPv4Address("255.255.255.0"),
            isWired: true,
            isActive: true
        )
        let viewModel = await MainActor.run {
            AppViewModel(
                interfaceProvider: StubInterfaceProvider(interfaces: [interface]),
                helperClient: FailingHelperClient(),
                settingsStore: InMemoryAppSettingsStore()
            )
        }

        try await viewModel.refreshInterfaces()
        await viewModel.handlePrimaryButton()

        try await MainActor.run {
            try expectEqual(viewModel.status, .stopped)
            try expect(viewModel.canEditConfiguration, "Configuration should be editable after start failure")
            try expectEqual(viewModel.errorMessage, "DHCP Helper 未安装或未授权，无法启动 DHCP 服务")

            viewModel.startIPText = "10.10.10.120"
            viewModel.endIPText = "10.10.10.130"
            viewModel.recalculatePool()
            try expectEqual(viewModel.poolRangeText, "可分配范围：10.10.10.120 - 10.10.10.130")
        }
    },
    TestCase(name: "AppViewModelTests.preflightFailureDoesNotEnterStarting") {
        let interface = NetworkInterface(
            id: "en5",
            displayName: "USB LAN",
            ipv4Address: try IPv4Address("10.10.10.100"),
            subnetMask: try IPv4Address("255.255.255.0"),
            isWired: true,
            isActive: true
        )
        let helper = PreflightFailingHelperClient()
        let viewModel = await MainActor.run {
            AppViewModel(
                interfaceProvider: StubInterfaceProvider(interfaces: [interface]),
                helperClient: helper,
                settingsStore: InMemoryAppSettingsStore()
            )
        }

        try await viewModel.refreshInterfaces()
        await viewModel.handlePrimaryButton()

        try await MainActor.run {
            try expectEqual(viewModel.status, .stopped)
            try expect(viewModel.canEditConfiguration, "Configuration should stay editable after preflight failure")
            try expectEqual(viewModel.errorMessage, "Helper 状态不可用：需要在系统设置中批准后台项目")
            try expectEqual(viewModel.preflightStatusText, "启动前检查失败：Helper 状态不可用：需要在系统设置中批准后台项目")
            try expect(!helper.startCalled, "Start should not be called when preflight fails")
        }
    },
    TestCase(name: "AppViewModelTests.preflightDetectsAddressConflictBeforeStart") {
        let interface = NetworkInterface(
            id: "en5",
            displayName: "USB LAN",
            ipv4Address: try IPv4Address("10.10.10.100"),
            subnetMask: try IPv4Address("255.255.255.0"),
            isWired: true,
            isActive: true
        )
        let helper = MockHelperClient()
        let conflictChecker = StubPoolConflictChecker(conflicts: [try IPv4Address("10.10.10.120")])
        let viewModel = await MainActor.run {
            AppViewModel(
                interfaceProvider: StubInterfaceProvider(interfaces: [interface]),
                helperClient: helper,
                conflictChecker: conflictChecker,
                settingsStore: InMemoryAppSettingsStore()
            )
        }

        try await viewModel.refreshInterfaces()
        await MainActor.run {
            viewModel.startIPText = "10.10.10.101"
            viewModel.endIPText = "10.10.10.130"
        }
        await viewModel.handlePrimaryButton()

        try await MainActor.run {
            try expectEqual(viewModel.status, .stopped)
            try expectEqual(viewModel.errorMessage, "地址池已有设备响应：10.10.10.120")
            try expectEqual(viewModel.preflightStatusText, "启动前检查失败：地址池已有设备响应：10.10.10.120")
            try expectEqual(helper.startedConfig, nil)
            try expectEqual(conflictChecker.checkedConfig?.poolStart.description, "10.10.10.101")
            try expectEqual(conflictChecker.checkedConfig?.poolEnd.description, "10.10.10.130")
        }
    },
    TestCase(name: "AppViewModelTests.repairHelperRegistrationLogsSuccess") {
        let helper = MockHelperClient()
        let viewModel = await MainActor.run {
            AppViewModel(helperClient: helper, settingsStore: InMemoryAppSettingsStore())
        }

        await viewModel.repairHelper()

        try await MainActor.run {
            try expect(helper.repairCalled, "Repair action should call the helper client")
            try expectEqual(viewModel.errorMessage, nil)
            try expectEqual(viewModel.preflightStatusText, "后台服务已重新注册")
            try expect(
                viewModel.logs.contains { $0 == "后台 Helper 已重新注册" },
                "Repair action should add a user-visible log entry"
            )
        }
    },
    TestCase(name: "AppViewModelTests.uninstallHelperLogsSuccess") {
        let helper = MockHelperClient()
        let viewModel = await MainActor.run {
            AppViewModel(helperClient: helper, settingsStore: InMemoryAppSettingsStore())
        }

        await viewModel.uninstallHelper()

        try await MainActor.run {
            try expect(helper.uninstallCalled, "Uninstall action should call helper client")
            try expectEqual(viewModel.errorMessage, nil)
            try expectEqual(viewModel.preflightStatusText, "后台服务已卸载")
            try expect(viewModel.logs.contains("后台 Helper 已卸载"), "Uninstall should be logged")
        }
    },
    TestCase(name: "AppViewModelTests.resetConfigurationRestoresInterfaceDefaults") {
        let interface = NetworkInterface(
            id: "en5",
            displayName: "USB LAN",
            ipv4Address: try IPv4Address("192.168.8.1"),
            subnetMask: try IPv4Address("255.255.255.0"),
            gatewayAddress: try IPv4Address("192.168.8.1"),
            dnsServers: [try IPv4Address("192.168.8.1")],
            isWired: true,
            isActive: true
        )
        let store = InMemoryAppSettingsStore()
        let viewModel = await MainActor.run {
            AppViewModel(
                interfaceProvider: StubInterfaceProvider(interfaces: [interface]),
                helperClient: MockHelperClient(),
                settingsStore: store
            )
        }

        try await viewModel.refreshInterfaces()
        try await MainActor.run {
            viewModel.startIPText = "192.168.8.50"
            viewModel.endIPText = "192.168.8.80"
            viewModel.subnetMaskText = "255.255.254.0"
            viewModel.gatewayText = ""
            viewModel.dnsText = "1.1.1.1"

            viewModel.resetConfiguration()

            try expectEqual(viewModel.startIPText, "192.168.8.2")
            try expectEqual(viewModel.endIPText, "192.168.8.254")
            try expectEqual(viewModel.subnetMaskText, "255.255.255.0")
            try expectEqual(viewModel.gatewayText, "192.168.8.1")
            try expectEqual(viewModel.dnsText, "192.168.8.1")
            try expectEqual(store.settings.startIPText, "192.168.8.2")
        }
    },
    TestCase(name: "AppViewModelTests.startTimeoutRestoresEditableState") {
        let interface = NetworkInterface(
            id: "en5",
            displayName: "USB LAN",
            ipv4Address: try IPv4Address("10.10.10.100"),
            subnetMask: try IPv4Address("255.255.255.0"),
            isWired: true,
            isActive: true
        )
        let viewModel = await MainActor.run {
            AppViewModel(
                interfaceProvider: StubInterfaceProvider(interfaces: [interface]),
                helperClient: SlowStartingHelperClient(),
                conflictChecker: StubPoolConflictChecker(conflicts: []),
                settingsStore: InMemoryAppSettingsStore(),
                startTimeoutSeconds: 0.05
            )
        }

        try await viewModel.refreshInterfaces()
        await viewModel.handlePrimaryButton()

        try await MainActor.run {
            try expectEqual(viewModel.status, .stopped)
            try expect(viewModel.canEditConfiguration, "Configuration should be editable after helper start timeout")
            try expectEqual(viewModel.errorMessage, "启动 DHCP 超时，请确认后台 Helper 已授权后重试")
        }
    },
    TestCase(name: "AppViewModelTests.startTimeoutReturnsWhenHelperNeverReplies") {
        let interface = NetworkInterface(
            id: "en5",
            displayName: "USB LAN",
            ipv4Address: try IPv4Address("10.10.10.100"),
            subnetMask: try IPv4Address("255.255.255.0"),
            isWired: true,
            isActive: true
        )
        let completionProbe = CompletionProbe()
        let viewModel = await MainActor.run {
            AppViewModel(
                interfaceProvider: StubInterfaceProvider(interfaces: [interface]),
                helperClient: NeverReplyingHelperClient(),
                conflictChecker: StubPoolConflictChecker(conflicts: []),
                settingsStore: InMemoryAppSettingsStore(),
                startTimeoutSeconds: 0.05
            )
        }

        try await viewModel.refreshInterfaces()
        let startTask = Task {
            await viewModel.handlePrimaryButton()
            await completionProbe.markComplete()
        }
        try await Task.sleep(nanoseconds: 250_000_000)

        try await MainActor.run {
            try expectEqual(viewModel.status, .stopped)
            try expect(viewModel.canEditConfiguration, "Configuration should be editable when helper never replies")
            try expectEqual(viewModel.errorMessage, "启动 DHCP 超时，请确认后台 Helper 已授权后重试")
        }
        let didComplete = await completionProbe.isComplete()
        try expect(didComplete, "Start should return after timeout even when helper ignores cancellation")
        startTask.cancel()
    },
    TestCase(name: "AppViewModelTests.busyStatesDisablePrimaryButton") {
        let viewModel = await MainActor.run {
            AppViewModel(helperClient: MockHelperClient(), settingsStore: InMemoryAppSettingsStore())
        }

        try await MainActor.run {
            viewModel.status = .starting
            try expectEqual(viewModel.primaryButtonTitle, "启动中...")
            try expect(!viewModel.canUsePrimaryButton, "Primary button should be disabled while starting")

            viewModel.status = .stopping
            try expectEqual(viewModel.primaryButtonTitle, "停止中...")
            try expect(!viewModel.canUsePrimaryButton, "Primary button should be disabled while stopping")
        }
    },
    TestCase(name: "AppViewModelTests.stopClearsLocalLeasesAndLogsClientExpiryNote") {
        let interface = NetworkInterface(
            id: "en5",
            displayName: "USB LAN",
            ipv4Address: try IPv4Address("10.10.10.100"),
            subnetMask: try IPv4Address("255.255.255.0"),
            isWired: true,
            isActive: true
        )
        let helper = MockHelperClient()
        let viewModel = await MainActor.run {
            AppViewModel(
                interfaceProvider: StubInterfaceProvider(interfaces: [interface]),
                helperClient: helper,
                settingsStore: InMemoryAppSettingsStore()
            )
        }

        try await viewModel.refreshInterfaces()
        try await viewModel.startService()
        await MainActor.run {
            viewModel.handle(event: .leaseAssigned(DHCPLease(
                clientMacAddress: "3C:EC:EF:12:34:56",
                assignedAddress: try! IPv4Address("10.10.10.101"),
                assignedAt: Date(),
                expiresAt: Date().addingTimeInterval(60),
                state: .acknowledged
            )))
        }

        try await viewModel.stopService()

        try await MainActor.run {
            try expectEqual(viewModel.leases.count, 0)
            try expect(
                viewModel.logs.contains { $0.contains("短租约过期") },
                "Stop should tell the user client-side addresses cannot be forcibly deleted"
            )
        }
    }
]

private struct StubInterfaceProvider: NetworkInterfaceProviding {
    let interfaces: [NetworkInterface]

    func wiredIPv4Interfaces() throws -> [NetworkInterface] {
        interfaces
    }
}

private final class InMemoryAppSettingsStore: AppSettingsStoring {
    var settings: DHCPToolAppSettings

    init(settings: DHCPToolAppSettings = DHCPToolAppSettings()) {
        self.settings = settings
    }

    func load() -> DHCPToolAppSettings {
        settings
    }

    func save(_ settings: DHCPToolAppSettings) {
        self.settings = settings
    }

    func reset() {
        settings = DHCPToolAppSettings()
    }
}

private final class MockHelperClient: HelperClientProtocol {
    var onEvent: ((HelperEvent) -> Void)?
    var startedConfig: DHCPConfig?
    var repairCalled = false
    var uninstallCalled = false

    func start(config: DHCPConfig) async throws {
        startedConfig = config
    }

    func prepareForStart() async throws {}

    func repairHelperRegistration() async throws {
        repairCalled = true
    }

    func uninstallHelperRegistration() async throws {
        uninstallCalled = true
    }

    func stop() async throws {}
}

private final class StubPoolConflictChecker: PoolConflictChecking {
    let conflicts: [IPv4Address]
    var checkedConfig: DHCPConfig?

    init(conflicts: [IPv4Address]) {
        self.conflicts = conflicts
    }

    func usedAddresses(in config: DHCPConfig) async -> [IPv4Address] {
        checkedConfig = config
        return conflicts
    }
}

private final class RecordingTransport: DHCPTransport {
    var openedInterfaceId: String?

    func open(interfaceId: String) throws {
        openedInterfaceId = interfaceId
    }

    func receive() async throws -> [UInt8]? {
        nil
    }

    func send(_ packet: [UInt8]) throws {}

    func close() {}
}

private final class FailingHelperClient: HelperClientProtocol {
    var onEvent: ((HelperEvent) -> Void)?

    func start(config: DHCPConfig) async throws {
        throw HelperClientError.helperUnavailable
    }

    func prepareForStart() async throws {}

    func repairHelperRegistration() async throws {}

    func uninstallHelperRegistration() async throws {}

    func stop() async throws {}
}

private final class PreflightFailingHelperClient: HelperClientProtocol {
    var onEvent: ((HelperEvent) -> Void)?
    var startCalled = false

    func prepareForStart() async throws {
        throw HelperRegistrationError.unavailableStatus("需要在系统设置中批准后台项目")
    }

    func start(config: DHCPConfig) async throws {
        startCalled = true
    }

    func repairHelperRegistration() async throws {}

    func uninstallHelperRegistration() async throws {}

    func stop() async throws {}
}

private final class SlowStartingHelperClient: HelperClientProtocol {
    var onEvent: ((HelperEvent) -> Void)?

    func prepareForStart() async throws {}

    func start(config: DHCPConfig) async throws {
        try await Task.sleep(nanoseconds: 5_000_000_000)
    }

    func repairHelperRegistration() async throws {}

    func uninstallHelperRegistration() async throws {}

    func stop() async throws {}
}

private final class NeverReplyingHelperClient: HelperClientProtocol {
    var onEvent: ((HelperEvent) -> Void)?

    func prepareForStart() async throws {}

    func start(config: DHCPConfig) async throws {
        while true {
            do {
                try await Task.sleep(nanoseconds: 5_000_000_000)
            } catch {
                continue
            }
        }
    }

    func repairHelperRegistration() async throws {}

    func uninstallHelperRegistration() async throws {}

    func stop() async throws {}
}

private actor CompletionProbe {
    private var complete = false

    func markComplete() {
        complete = true
    }

    func isComplete() -> Bool {
        complete
    }
}
