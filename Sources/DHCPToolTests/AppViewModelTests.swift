import Foundation
import BMCDiscoveryCore
import DHCPToolAppCore
import DHCPServerCore
import DHCPToolShared

let appViewModelTests: [TestCase] = [
    TestCase(name: "AppViewModelTests.attachDuringHelperMaintenanceCannotRaceRegistration") {
        for repairing in [true, false] {
            let provider = MutableInterfaceProvider(interfaces: [])
            let helper = MockHelperClient()
            let model = await MainActor.run {
                AppViewModel(interfaceProvider: provider, helperClient: helper,
                             conflictChecker: StubPoolConflictChecker(conflicts: []), settingsStore: InMemoryAppSettingsStore())
            }
            try await model.refreshInterfaces()
            helper.registrationWork = { [weak model] in
                provider.interfaces = [leaseTestInterface("en5")]
                try? await model?.refreshInterfaces()
                await model?.handlePrimaryButton()
            }
            if repairing { await model.repairHelper() } else { await model.uninstallHelper() }
            try await MainActor.run {
                try expectEqual(model.status, .stopped)
                try expectEqual(helper.startCallCount, 0)
                try expect(model.canUsePrimaryButton, "Manual start should be available after maintenance")
                try expect(!model.logs.contains { $0.contains("已自动启用 DHCP") }, "A blocked start must not log success")
            }
        }
    },
    TestCase(name: "AppViewModelTests.pendingSavedPoolSurvivesAnUnrelatedAdapterAndStartTap") {
        let saved = leaseTestInterface("en5")
        let other = leaseTestInterface("en6")
        let helper = MockHelperClient()
        let settings = DHCPToolAppSettings(selectedInterfaceId: saved.id, startIPText: "192.168.8.50",
                                          endIPText: "192.168.8.59", subnetMaskText: "255.255.255.0")
        let store = InMemoryAppSettingsStore(settings: settings)
        let provider = MutableInterfaceProvider(interfaces: [])
        let model = await MainActor.run {
            AppViewModel(interfaceProvider: provider, helperClient: helper,
                         conflictChecker: StubPoolConflictChecker(conflicts: []), settingsStore: store)
        }
        try await model.refreshInterfaces()
        provider.interfaces = [other]
        try await model.refreshInterfaces()
        await MainActor.run { model.leaseDurationMinutes = 5 }
        await model.handlePrimaryButton()
        try await MainActor.run {
            try expectEqual(helper.startCallCount, 0)
            try expectEqual(model.selectedInterface, nil)
            try expectEqual(store.settings.startIPText, settings.startIPText)
            try expectEqual(store.settings.selectedInterfaceId, saved.id)
        }
        provider.interfaces = [other, saved]
        try await model.refreshInterfaces()
        try expectEqual(helper.startedConfig?.interfaceId, "en5")
        try expectEqual(helper.startedConfig?.poolStart.description, settings.startIPText)
        try expectEqual(helper.startedConfig?.poolEnd.description, settings.endIPText)
        try expectEqual(helper.startedConfig?.leaseDurationSeconds, 300)
        try await model.stopService()
    },
    TestCase(name: "AppViewModelTests.unfinishedPoolEditingSurvivesInventoryRefresh") {
        let store = InMemoryAppSettingsStore()
        let model = await MainActor.run {
            AppViewModel(interfaceProvider: StubInterfaceProvider(interfaces: [leaseTestInterface("en5")]),
                         helperClient: MockHelperClient(), settingsStore: store)
        }
        try await model.refreshInterfaces()
        await MainActor.run {
            model.startIPText = "192.168.8.50"
            model.endIPText = "192.168.8.59"
            model.recalculatePool()
            model.endIPText = ""
        }
        try await model.refreshInterfaces()
        try await MainActor.run {
            try expectEqual(model.endIPText, "")
            try expectEqual(model.poolRangeText, "请输入结束 IP")
            model.leaseDurationMinutes = 5
            try expectEqual(store.settings.endIPText, "192.168.8.59")
            try expectEqual(store.settings.leaseDurationMinutes, 5)
        }
    },
    TestCase(name: "AppViewModelTests.ambiguousLegacyAdapterNeedsExplicitChoice") {
        let adapters = ["192.168.8.1", "192.168.8.2"].map {
            InterfaceCandidate(id: "en5", displayName: "USB Ethernet", ipv4: $0,
                               subnetMask: "255.255.255.0", type: .ethernet, isActive: false)
        }
        let settings = DHCPToolAppSettings(selectedInterfaceId: "en5", startIPText: "192.168.8.50",
                                          endIPText: "192.168.8.59", subnetMaskText: "255.255.255.0")
        let provider = MutableInterfaceProvider(interfaces: [])
        let store = InMemoryAppSettingsStore(settings: settings)
        let helper = MockHelperClient()
        let model = await MainActor.run {
            AppViewModel(interfaceProvider: provider, helperClient: helper,
                         conflictChecker: StubPoolConflictChecker(conflicts: []), settingsStore: store)
        }
        try await model.refreshInterfaces()
        provider.interfaces = try NetworkInterfaceProvider.filterCandidates(adapters)
        try await model.refreshInterfaces()
        try await MainActor.run {
            try expectEqual(helper.startCallCount, 0)
            try expectEqual(model.selectedInterface, nil)
            model.selectedInterface = model.interfaces.last
            try expectEqual(model.startIPText, settings.startIPText)
            try expectEqual(model.endIPText, settings.endIPText)
            try expectEqual(store.settings.selectedInterfaceId, "en5@192.168.8.2")
        }
    },
    TestCase(name: "AppViewModelTests.errorDuringStartBeatsLateSuccess") {
        let helper = SessionEventHelper()
        helper.failureDuringStart = "连接中断"
        let provider = MutableInterfaceProvider(interfaces: [leaseTestInterface("en5")])
        let model = await MainActor.run {
            AppViewModel(interfaceProvider: provider, helperClient: helper,
                         conflictChecker: StubPoolConflictChecker(conflicts: []), settingsStore: InMemoryAppSettingsStore())
        }
        try await model.refreshInterfaces()
        await model.handlePrimaryButton()
        try await MainActor.run {
            try expect(model.canEditConfiguration, "A failed service cannot be shown as running")
            try expectEqual(model.errorMessage, "连接中断")
        }
        helper.failureDuringStart = nil
        try await model.startService()
        let status = await model.status
        try expectEqual(status, .running)
        try await model.stopService()
    },
    TestCase(name: "AppViewModelTests.maskOverrideDoesNotWidenPoolOnRelaunch") {
        let helper = MockHelperClient()
        let provider = MutableInterfaceProvider(interfaces: [leaseTestInterface("en5")])
        let store = InMemoryAppSettingsStore()
        @MainActor func makeModel() -> AppViewModel {
            AppViewModel(interfaceProvider: provider, helperClient: helper,
                         conflictChecker: StubPoolConflictChecker(conflicts: []), settingsStore: store)
        }
        let model = await makeModel()
        try await model.refreshInterfaces()
        await MainActor.run {
            model.subnetMaskText = "255.255.254.0"
            model.recalculatePool()
        }
        let saved = store.settings
        let reopened = await makeModel()
        try await reopened.refreshInterfaces()
        try await reopened.startService()
        try await reopened.stopService()
        try expectEqual(helper.startedConfig?.subnetMask.description, "255.255.254.0")
        try expectEqual(helper.startedConfig?.poolEnd.description, saved.endIPText)
    },
    TestCase(name: "AppViewModelTests.importsLegacySystemIDOnlyOnMatchingSubnet") {
        let adapter = InterfaceCandidate(id: "en5", displayName: "USB Ethernet", ipv4: "192.168.8.1",
                                         subnetMask: "255.255.255.0", type: .ethernet, isActive: false)
        let provider = MutableInterfaceProvider(interfaces: try NetworkInterfaceProvider.filterCandidates([adapter]))
        let settings = DHCPToolAppSettings(selectedInterfaceId: "en5", startIPText: "192.168.8.50", endIPText: "192.168.8.59",
                                          subnetMaskText: "255.255.255.0", leaseDurationMinutes: 5)
        let store = InMemoryAppSettingsStore(settings: settings)
        let model = await MainActor.run {
            AppViewModel(interfaceProvider: provider, helperClient: MockHelperClient(),
                         conflictChecker: StubPoolConflictChecker(conflicts: []), settingsStore: store)
        }
        try await model.refreshInterfaces()
        try await MainActor.run {
            try expectEqual(model.selectedInterface?.id, "en5@192.168.8.1")
            try expectEqual(model.endIPText, "192.168.8.59")
            try expectEqual(store.settings.selectedInterfaceId, "en5@192.168.8.1")
        }
    },
    TestCase(name: "AppViewModelTests.restoresPoolOnPresentAdapter") { try await verifySavedAdapter(late: false) },
    TestCase(name: "AppViewModelTests.savedAdapterAppearsLater") { try await verifySavedAdapter(late: true) },
    TestCase(name: "AppViewModelTests.savedAddressIsSecondOnSameAdapter") { try await verifySavedAdapter(late: true, anotherFirst: true) },
    TestCase(name: "AppViewModelTests.customEndPreservedOnMaskChange") { try await verifyCustomPoolMaskChange(end: 253) },
    TestCase(name: "AppViewModelTests.customPoolEndingAtOldDefaultPreservedOnMaskChange") { try await verifyCustomPoolMaskChange(end: 254) },
    TestCase(name: "AppViewModelTests.blocksLegacyCustomPoolOutsidePhysicalNetwork") { try await verifyInvalidSavedPool(legacy: true) },
    TestCase(name: "AppViewModelTests.blocksCustomPoolOutsidePhysicalNetwork") { try await verifyInvalidSavedPool(legacy: false) },
    TestCase(name: "AppViewModelTests.scopedAssignmentAfterStop") { try await verifyOldLeaseDelivery(legacy: false, failedStop: false) },
    TestCase(name: "AppViewModelTests.unscopedAssignmentAfterStop") { try await verifyOldLeaseDelivery(legacy: true, failedStop: false) },
    TestCase(name: "AppViewModelTests.scopedAssignmentAfterFailedStop") { try await verifyOldLeaseDelivery(legacy: false, failedStop: true) },
    TestCase(name: "AppViewModelTests.sessionCallbacksIgnoreStaleClearAndReleaseOnSameAdapter") {
        let provider = MutableInterfaceProvider(interfaces: [leaseTestInterface("en5")])
        let helper = MockHelperClient()
        let model = await leaseSessionModel(provider, helper)
        try await model.refreshInterfaces()
        await MainActor.run { model.leaseDurationMinutes = 0 }
        try await model.startService()
        let old = helper.onEvent
        try await model.stopService()
        try await model.startService()
        let owner = leaseTestBinding()
        let outside = DHCPLease(clientMacAddress: owner.clientMacAddress, assignedAddress: IPv4Address(rawValue: 0xc0a80800),
                                assignedAt: owner.assignedAt, expiresAt: owner.expiresAt, state: .acknowledged)
        helper.onEvent?(.leaseAssigned(owner))
        await model.handle(event: .leaseAssigned(outside))
        old?(.leaseReleased(owner))
        old?(.leasesClearedOnDisconnect)
        old?(.statusChanged(.error("obsolete")))
        helper.onEvent?(.logEvent("callbacks flushed"))
        for _ in 0..<100 {
            if await model.logs.contains("callbacks flushed") { break }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        try await MainActor.run {
            try expectEqual(model.status, .running)
            try expectEqual(model.leases, [owner])
        }
        try await model.stopService()
    },
    TestCase(name: "AppViewModelTests.maskChangesWhileRunningReconcileOnStopAndPersist") {
        let initial = leaseTestInterface("en5")
        let provider = MutableInterfaceProvider(interfaces: [initial])
        let helper = MockHelperClient()
        let store = InMemoryAppSettingsStore()
        let model = await MainActor.run {
            AppViewModel(interfaceProvider: provider, helperClient: helper,
                         conflictChecker: StubPoolConflictChecker(conflicts: []), settingsStore: store)
        }
        try await model.refreshInterfaces()
        try await model.startService()
        let narrow = NetworkInterface(id: initial.id, displayName: initial.displayName, ipv4Address: initial.ipv4Address,
                                      subnetMask: try IPv4Address("255.255.255.240"), isWired: true, isActive: true)
        provider.interfaces = [narrow]
        try await model.refreshInterfaces()
        try await MainActor.run { try expect(model.isWaitingForReconnect, "The bound subnet has changed") }
        try await model.stopService()
        try await MainActor.run {
            try expectEqual(model.subnetMaskText, "255.255.255.240")
            try expectEqual(model.endIPText, "192.168.8.14")
        }
        try await model.startService()
        try expectEqual(helper.startedConfig?.poolEnd.description, "192.168.8.14")
        try await model.stopService()
        provider.interfaces = [initial]
        let restored = await MainActor.run {
            AppViewModel(interfaceProvider: provider, helperClient: helper,
                         conflictChecker: StubPoolConflictChecker(conflicts: []), settingsStore: store)
        }
        try await restored.refreshInterfaces()
        try await MainActor.run {
            try expectEqual(restored.subnetMaskText, "255.255.255.0")
            try expectEqual(restored.endIPText, "192.168.8.254")
        }
    },
    TestCase(name: "AppViewModelTests.maskChangePreservesCustomPoolAndExplicitMask") {
        for useOverride in [true, false] {
            let initial = leaseTestInterface("en5")
            let provider = MutableInterfaceProvider(interfaces: [initial])
            let helper = MockHelperClient()
            let model = await leaseSessionModel(provider, helper)
            try await model.refreshInterfaces()
            await MainActor.run {
                model.startIPText = "192.168.8.4"
                model.endIPText = "192.168.8.6"
                if useOverride { model.subnetMaskText = "255.255.255.248" }
                model.recalculatePool()
            }
            provider.interfaces = [NetworkInterface(id: initial.id, displayName: initial.displayName, ipv4Address: initial.ipv4Address,
                                                    subnetMask: try IPv4Address("255.255.255.240"), isWired: true, isActive: true)]
            try await model.startService()
            try expectEqual(helper.startedConfig?.subnetMask.description, useOverride ? "255.255.255.248" : "255.255.255.240")
            try expectEqual(helper.startedConfig?.poolStart.description, "192.168.8.4")
            try expectEqual(helper.startedConfig?.poolEnd.description, "192.168.8.6")
            try await model.stopService()
        }
    },
    TestCase(name: "AppViewModelTests.queuedAssignmentCannotSeedSecondAdapterOnSameSubnet") {
        let first = leaseTestInterface("en5")
        let other = leaseTestInterface("en6")
        let provider = MutableInterfaceProvider(interfaces: [first, other])
        let helper = MockHelperClient()
        let model = await leaseSessionModel(provider, helper)
        try await model.refreshInterfaces()
        try await model.startService()
        let owner = leaseTestBinding()
        let queued = helper.onEvent
        try await model.stopService()
        await MainActor.run {
            // The notification and picker change happen during the same MainActor turn.
            // The event handler's own MainActor task can run only after this closure.
            queued?(.leaseAssigned(owner))
            model.selectedInterface = other
        }
        try await model.startService()
        let rows = await model.leases
        try await model.stopService()
        try expectEqual(helper.startedConfig?.interfaceId, "en6")
        try expectEqual(helper.startRequestRetainedLeases.map(\.assignedAddress), [])
        try expectEqual(rows, [])
    },
    TestCase(name: "AppViewModelTests.runningPoolExcludesLateEventsFromPreviousPool") {
        let provider = MutableInterfaceProvider(interfaces: [leaseTestInterface("en5")])
        let helper = MockHelperClient()
        let model = await leaseSessionModel(provider, helper)
        try await model.refreshInterfaces()
        try await model.startService()
        let owner = leaseTestBinding()
        let queued = helper.onEvent
        try await model.stopService()
        await MainActor.run {
            model.startIPText = "192.168.8.60"
            model.endIPText = "192.168.8.69"
            model.recalculatePool()
        }
        try await model.startService()
        queued?(.leaseAssigned(owner))
        helper.onEvent?(.leaseAssigned(owner))
        helper.onEvent?(.logEvent("received current callback"))
        for _ in 0..<100 {
            if await model.logs.contains("received current callback") { break }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        let rows = await model.leases
        try await model.stopService()
        try expectEqual(helper.startedConfig?.poolStart.description, "192.168.8.60")
        try expectEqual(rows.map(\.assignedAddress), [])
    },
    TestCase(name: "AppViewModelTests.preflightSeesChangedMaskWithNoManualOverride") {
        let first = leaseTestInterface("en5")
        let provider = MutableInterfaceProvider(interfaces: [first])
        let helper = MockHelperClient()
        let model = await leaseSessionModel(provider, helper)
        try await model.refreshInterfaces()
        let narrow = NetworkInterface(id: first.id, displayName: first.displayName, ipv4Address: first.ipv4Address,
                                      subnetMask: try IPv4Address("255.255.255.240"), isWired: true, isActive: true)
        provider.interfaces = [narrow]
        try await model.startService()
        guard let launched = helper.startedConfig else { throw TestFailure.failed("Missing configuration") }
        try await model.stopService()
        try expect(launched.poolEnd.isInSameSubnet(as: narrow.ipv4Address, mask: narrow.subnetMask),
                   "An automatically selected pool must not span past the current adapter's subnet")
    },
    TestCase(name: "AppViewModelTests.reattachmentCannotStartUnrelatedAdapter") {
        let original = leaseTestInterface("en5")
        let other = leaseTestInterface("en6")
        let provider = MutableInterfaceProvider(interfaces: [original, other])
        let helper = MockHelperClient()
        let model = await MainActor.run {
            AppViewModel(interfaceProvider: provider, helperClient: helper,
                         conflictChecker: StubPoolConflictChecker(conflicts: []), settingsStore: InMemoryAppSettingsStore())
        }
        try await model.refreshInterfaces()
        try await model.startService()
        provider.interfaces = [other]
        try await model.refreshInterfaces()
        try await model.stopService()
        provider.interfaces = [original, other]
        try await model.refreshInterfaces()
        try await MainActor.run {
            try expectEqual(model.selectedInterface, other)
            try expectEqual(model.status, .stopped)
            try expectEqual(helper.startCallCount, 1)
            try expect(!model.logs.contains { $0.contains("已自动启用 DHCP") }, "No false auto-start log")
        }
        // An additional IPv4 on the selected adapter is not an insertion.
        provider.interfaces.append(try leaseTestSecondaryAddress("en6"))
        try await model.refreshInterfaces()
        try expectEqual(helper.startCallCount, 1)
    },
    TestCase(name: "AppViewModelTests.restartOnDifferentSubnetDropsIncompatibleRows") {
        let original = leaseTestInterface("en5")
        let other = try leaseTestSecondaryAddress("en5")
        let provider = MutableInterfaceProvider(interfaces: [original, other])
        let helper = MockHelperClient()
        let model = await MainActor.run {
            AppViewModel(interfaceProvider: provider, helperClient: helper, conflictChecker: StubPoolConflictChecker(conflicts: []),
                         settingsStore: InMemoryAppSettingsStore(settings: DHCPToolAppSettings(leaseDurationMinutes: 5)))
        }
        try await model.refreshInterfaces()
        try await model.startService()
        await model.handle(event: .leaseAssigned(leaseTestBinding()))
        provider.interfaces = [other]
        try await model.refreshInterfaces()
        try await MainActor.run { try expectEqual(model.leases.count, 1) }
        try await model.stopService()
        try await MainActor.run { try expectEqual(model.leases, []) }
        try await model.startService()
        try expectEqual(helper.startedConfig?.serverAddress, other.ipv4Address)
        try expectEqual(helper.startRequestRetainedLeases, [])
        await model.handle(event: .leaseAssigned(leaseTestBinding()))
        try await MainActor.run { try expectEqual(model.leases, []) }
        try await model.stopService()
    },
    TestCase(name: "AppViewModelTests.restartBeforeRefreshRejectsRemovedAdapter") {
        let provider = MutableInterfaceProvider(interfaces: [leaseTestInterface("en5")])
        let helper = MockHelperClient()
        let model = await MainActor.run {
            AppViewModel(interfaceProvider: provider, helperClient: helper,
                         conflictChecker: StubPoolConflictChecker(conflicts: []), settingsStore: InMemoryAppSettingsStore())
        }
        try await model.refreshInterfaces()
        try await model.startService()
        provider.interfaces = []
        // The UI has not yet received a debounced network-change notification.
        try await model.stopService()
        await model.handlePrimaryButton()
        try await MainActor.run {
            try expectEqual(helper.startCallCount, 1)
            try expectEqual(model.selectedInterface, nil)
            try expectEqual(model.status, .stopped)
            try expect(model.errorMessage != nil, "The missing adapter must be reported")
        }
    },
    TestCase(name: "AppViewModelTests.addressRemovedDuringPreflightCancelsBeforeBinding") {
        let original = leaseTestInterface("en5")
        let other = try leaseTestSecondaryAddress("en5")
        let provider = MutableInterfaceProvider(interfaces: [original, other])
        let helper = MockHelperClient()
        let preflight = DelayedPreflight()
        let model = await MainActor.run {
            AppViewModel(interfaceProvider: provider, helperClient: helper,
                         conflictChecker: preflight, settingsStore: InMemoryAppSettingsStore())
        }
        try await model.refreshInterfaces()
        let task = Task { await model.handlePrimaryButton() }
        defer { preflight.resume() }
        for _ in 0..<160 {
            if preflight.waiting { break }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        try expect(preflight.waiting, "Preflight did not start")
        provider.interfaces = [other]
        try await model.refreshInterfaces()
        preflight.resume()
        await task.value
        try await MainActor.run {
            try expectEqual(helper.startCallCount, 0)
            try expectEqual(model.status, .stopped)
            try expectEqual(model.selectedInterface, other)
            try expect(model.errorMessage?.contains("192.168.8.1") == true, "Show the unavailable address")
        }
    },
    TestCase(name: "AppViewModelTests.boundAddressDisappearsDuringStartupOnSameAdapter") {
        let original = leaseTestInterface("en5")
        let other = NetworkInterface(id: "en5@192.168.9.1", systemInterfaceId: "en5", displayName: "en5",
                                     ipv4Address: try IPv4Address("192.168.9.1"), subnetMask: original.subnetMask,
                                     isWired: true, isActive: true)
        let provider = MutableInterfaceProvider(interfaces: [original, other])
        let transport = BlockingBindTransport(fails: false)
        let helper = LocalDevelopmentHelperClient(
            transportFactory: { transport }, interfaceAddressConfigurator: NoopDHCPInterfaceAddressConfigurator())
        let model = await MainActor.run {
            AppViewModel(interfaceProvider: provider, helperClient: helper,
                         conflictChecker: StubPoolConflictChecker(conflicts: []), settingsStore: InMemoryAppSettingsStore())
        }
        try await model.refreshInterfaces()
        let start = Task { await model.handlePrimaryButton() }
        defer { transport.allowOpen.signal() }
        for _ in 0..<150 {
            if transport.isOpening { break }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        try expect(transport.isOpening, "Expected pending open")
        provider.interfaces = [other]
        try await model.refreshInterfaces()
        transport.allowOpen.signal()
        await start.value
        try await MainActor.run {
            try expectEqual(model.selectedInterface, original)
            try expect(model.isWaitingForReconnect, "Original IPv4 is missing after bind")
        }
        try await model.stopService()
        try await MainActor.run {
            try expectEqual(model.selectedInterface, other)
            try expectEqual(model.startIPText, "192.168.9.2")
        }
    },
    TestCase(name: "AppViewModelTests.secondaryAddressDoesNotReplaceRunningIPv4") {
        let original = leaseTestInterface("en5")
        let other = NetworkInterface(id: "en5@192.168.9.1", systemInterfaceId: "en5", displayName: "en5",
                                     ipv4Address: try IPv4Address("192.168.9.1"), subnetMask: original.subnetMask,
                                     isWired: true, isActive: true)
        let provider = MutableInterfaceProvider(interfaces: [original, other])
        let helper = MockHelperClient()
        let model = await MainActor.run {
            AppViewModel(interfaceProvider: provider, helperClient: helper,
                         conflictChecker: StubPoolConflictChecker(conflicts: []), settingsStore: InMemoryAppSettingsStore())
        }
        try await model.refreshInterfaces()
        try await model.startService()
        provider.interfaces = [other]
        try await model.refreshInterfaces()
        try await MainActor.run {
            try expectEqual(model.selectedInterface?.ipv4Address, helper.startedConfig?.serverAddress)
            try expect(model.isWaitingForReconnect, "The bound IP disappeared while another IP remained")
            try expectEqual(model.startIPText, "192.168.8.2")
        }
        provider.interfaces = [other, original]
        try await model.refreshInterfaces()
        try await MainActor.run {
            try expect(!model.isWaitingForReconnect, "The bound IP returned")
            try expectEqual(model.selectedInterface, original)
            try expectEqual(helper.startCallCount, 1)
        }
        try await model.stopService()
    },
    TestCase(name: "AppViewModelTests.stopWhileAdapterIsGoneReconcilesBeforeRestart") {
        for replacement in [[], [leaseTestInterface("en6")]] {
            let provider = MutableInterfaceProvider(interfaces: [leaseTestInterface("en5")] + replacement)
            let helper = MockHelperClient()
            let model = await MainActor.run {
                AppViewModel(interfaceProvider: provider, helperClient: helper,
                             conflictChecker: StubPoolConflictChecker(conflicts: []), settingsStore: InMemoryAppSettingsStore())
            }
            try await model.refreshInterfaces()
            try await model.startService()
            provider.interfaces = replacement
            try await model.refreshInterfaces()
            try await model.stopService()
            try await MainActor.run {
                try expectEqual(model.selectedInterface, replacement.first)
                try expectEqual(model.status, .stopped)
                try expectEqual(helper.startCallCount, 1)
            }
            await model.handlePrimaryButton()
            try expectEqual(helper.startCallCount, replacement.isEmpty ? 1 : 2)
            if !replacement.isEmpty {
                try expectEqual(helper.startedConfig?.interfaceId, "en6")
                try await model.stopService()
            }
        }
    },
    TestCase(name: "AppViewModelTests.stopDuringHelperStartRejectsLateSuccess") {
        let helper = LateStartingHelperClient(startDelay: 0.15)
        let model = await MainActor.run {
            AppViewModel(
                interfaceProvider: StubInterfaceProvider(interfaces: [leaseTestInterface("en5")]),
                helperClient: helper, conflictChecker: StubPoolConflictChecker(conflicts: []),
                settingsStore: InMemoryAppSettingsStore())
        }
        try await model.refreshInterfaces()
        let start = Task { await model.handlePrimaryButton() }
        for _ in 0..<100 {
            if helper.didStartBinding { break }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        try expect(helper.didStartBinding, "Helper should be binding")
        try await model.stopService()
        await start.value
        try await MainActor.run {
            model.handle(event: .statusChanged(.running))
            try expectEqual(model.status, .stopped)
            try expectEqual(model.errorMessage, nil)
        }
        try expect(!helper.isRunning, "Late completion must not leave a service behind after stop")
    },
    TestCase(name: "AppViewModelTests.stopDuringPreflightPreventsLateStart") {
        let client = MockHelperClient()
        let check = DelayedPreflight()
        let model = await MainActor.run {
            AppViewModel(
                interfaceProvider: StubInterfaceProvider(interfaces: [leaseTestInterface("en5")]),
                helperClient: client, conflictChecker: check, settingsStore: InMemoryAppSettingsStore())
        }
        try await model.refreshInterfaces()
        let start = Task { await model.handlePrimaryButton() }
        for _ in 0..<150 {
            if check.waiting { break }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        defer { check.resume() }
        try expect(check.waiting, "expected preflight")
        try await model.stopService(reason: "Mac 即将睡眠")
        try await MainActor.run { try expectEqual(model.status, .stopped) }
        check.resume()
        await start.value
        try expectEqual(client.startCallCount, 0)
        try expectEqual(client.stopCallCount, 1)
        try await MainActor.run { try expectEqual(model.status, .stopped) }
    },
    TestCase(name: "AppViewModelTests.interfaceChangeDuringOpenKeepsBoundSelection") {
        let provider = MutableInterfaceProvider(interfaces: [leaseTestInterface("en5"), leaseTestInterface("en6")])
        let transport = BlockingBindTransport(fails: false)
        let helper = LocalDevelopmentHelperClient(
            transportFactory: { transport }, interfaceAddressConfigurator: NoopDHCPInterfaceAddressConfigurator())
        let model = await MainActor.run {
            AppViewModel(
                interfaceProvider: provider, helperClient: helper,
                conflictChecker: StubPoolConflictChecker(conflicts: []), settingsStore: InMemoryAppSettingsStore())
        }
        try await model.refreshInterfaces()
        let start = Task { await model.handlePrimaryButton() }
        defer { transport.allowOpen.signal() }
        for _ in 0..<150 {
            if transport.isOpening { break }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        try expect(transport.isOpening, "bind pending")
        provider.interfaces = [leaseTestInterface("en6")]
        try await model.refreshInterfaces()
        try await MainActor.run { try expectEqual(model.selectedInterface?.systemInterfaceId, "en5") }
        transport.allowOpen.signal()
        await start.value
        try await MainActor.run { try expect(model.isWaitingForReconnect, "Original adapter has not returned yet") }
        provider.interfaces = [leaseTestInterface("en5"), leaseTestInterface("en6")]
        try await model.refreshInterfaces()
        let selected = await model.selectedInterface?.systemInterfaceId
        try await MainActor.run { try expectEqual(model.status, .running) }
        try await model.stopService()
        try expectEqual(selected, transport.boundInterface)
    },
    TestCase(name: "AppViewModelTests.defaultDisconnectClearsRowsWithoutRestartingHelper") {
        let helper = MockHelperClient()
        let model = await MainActor.run {
            AppViewModel(interfaceProvider: StubInterfaceProvider(interfaces: [leaseTestInterface("en5")]),
                         helperClient: helper, conflictChecker: StubPoolConflictChecker(conflicts: []),
                         settingsStore: InMemoryAppSettingsStore())
        }
        try await model.refreshInterfaces()
        try await model.startService()
        try await MainActor.run {
            try expectEqual(helper.startedConfig?.releaseOnDisconnect, true)
            try expectEqual(helper.startedConfig?.leaseDurationSeconds, 3600)
            model.handle(event: .leaseAssigned(leaseTestBinding()))
            model.handle(event: .leasesClearedOnDisconnect)
            try expectEqual(model.leases, [])
            try expectEqual(helper.startCallCount, 1)
            try expectEqual(helper.stopCallCount, 0)
            try expectEqual(model.status, .running)
        }
    },
    TestCase(name: "AppViewModelTests.savesFiveMinutesAndPreservesExplicitLegacyHour") {
        for minutes in [5, 60] {
            let settings = try JSONDecoder().decode(DHCPToolAppSettings.self, from: Data("{\"leaseDurationMinutes\":\(minutes)}".utf8))
            let store = InMemoryAppSettingsStore(settings: settings)
            let helper = MockHelperClient()
            let model = await MainActor.run {
                AppViewModel(interfaceProvider: StubInterfaceProvider(interfaces: [leaseTestInterface("en5")]),
                             helperClient: helper, conflictChecker: StubPoolConflictChecker(conflicts: []), settingsStore: store)
            }
            try await model.refreshInterfaces()
            try await model.startService()
            try await MainActor.run {
                try expectEqual(model.leaseDurationMinutes, minutes)
                try expectEqual(store.settings.leaseDurationMinutes, minutes)
                try expectEqual(helper.startedConfig?.releaseOnDisconnect, false)
                try expectEqual(helper.startedConfig?.leaseDurationSeconds, TimeInterval(60 * minutes))
            }
        }
    },
    TestCase(name: "AppViewModelTests.doesNotSeedAnotherInterfaceOnSameSubnet") {
        let helper = MockHelperClient()
        let model = await MainActor.run {
            AppViewModel(interfaceProvider: StubInterfaceProvider(interfaces: [leaseTestInterface("en5"), leaseTestInterface("en6")]),
                         helperClient: helper, conflictChecker: StubPoolConflictChecker(conflicts: []),
                         settingsStore: InMemoryAppSettingsStore(settings: DHCPToolAppSettings(leaseDurationMinutes: 5)))
        }
        try await model.refreshInterfaces()
        await MainActor.run {
            model.handle(event: .leaseAssigned(leaseTestBinding()))
            model.selectedInterface = model.interfaces[1]
        }
        try await model.startService()
        try expectEqual(helper.startedConfig?.interfaceId, "en6")
        try expectEqual(helper.startRequestRetainedLeases, [])
    },
    TestCase(name: "AppViewModelTests.reusedAddressAndAutomaticExpiryLeaveNoStaleRows") {
        let model = await MainActor.run {
            AppViewModel(helperClient: MockHelperClient(), settingsStore: InMemoryAppSettingsStore())
        }
        try await MainActor.run {
            let old = leaseTestBinding()
            let replacement = leaseTestBinding(mac: "3C:EC:EF:12:34:09", duration: 0.06)
            model.handle(event: .leaseAssigned(old))
            model.handle(event: .leaseAssigned(replacement))
            model.handle(event: .leaseReleased(old))
            try expectEqual(model.leases, [replacement])
        }
        for _ in 0..<100 {
            if await model.leases.isEmpty { break }
            try await Task.sleep(nanoseconds: 10_000_000)
        }
        try await MainActor.run { try expectEqual(model.leases, []) }
    },
    TestCase(name: "AppViewModelTests.localStartWaitsForBindingAndPropagatesBindFailure") {
        for shouldFail in [true, false] {
            let transport = BlockingBindTransport(fails: shouldFail)
            let helper = LocalDevelopmentHelperClient(transportFactory: { transport },
                                                       interfaceAddressConfigurator: NoopDHCPInterfaceAddressConfigurator())
            let model = await MainActor.run {
                AppViewModel(interfaceProvider: StubInterfaceProvider(interfaces: [leaseTestInterface("en5")]),
                             helperClient: helper, conflictChecker: StubPoolConflictChecker(conflicts: []),
                             settingsStore: InMemoryAppSettingsStore())
            }
            try await model.refreshInterfaces()
            let task = Task { await model.handlePrimaryButton() }
            defer { transport.allowOpen.signal() }
            for _ in 0..<100 {
                if transport.isOpening { break }
                try await Task.sleep(nanoseconds: 5_000_000)
            }
            try expect(transport.isOpening, "Transport should be opening")
            try await MainActor.run { try expectEqual(model.status, .starting) }
            transport.allowOpen.signal()
            await task.value
            try await MainActor.run {
                try expectEqual(model.status, shouldFail ? .stopped : .running)
                try expectEqual(model.errorMessage != nil, shouldFail)
            }
            try await model.stopService()
        }
    },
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
    TestCase(name: "AppViewModelTests.refreshReplacesStaleStoppedSelectionWhenCableChanges") {
        let original = NetworkInterface(
            id: "en5@192.168.8.1",
            systemInterfaceId: "en5",
            displayName: "Old USB LAN",
            ipv4Address: try IPv4Address("192.168.8.1"),
            subnetMask: try IPv4Address("255.255.255.0"),
            isWired: true,
            isActive: true
        )
        let replacement = NetworkInterface(
            id: "en7@10.10.10.100",
            systemInterfaceId: "en7",
            displayName: "AX88179A",
            ipv4Address: try IPv4Address("10.10.10.100"),
            subnetMask: try IPv4Address("255.255.255.0"),
            isWired: true,
            isActive: true
        )
        let provider = MutableInterfaceProvider(interfaces: [original])
        let viewModel = await MainActor.run {
            AppViewModel(
                interfaceProvider: provider,
                helperClient: MockHelperClient(),
                settingsStore: InMemoryAppSettingsStore()
            )
        }

        try await viewModel.refreshInterfaces()
        await MainActor.run {
            provider.interfaces = [replacement]
        }
        try await viewModel.refreshInterfaces()

        try await MainActor.run {
            try expectEqual(viewModel.selectedInterface?.id, "en7@10.10.10.100")
            try expectEqual(viewModel.selectedInterface?.systemInterfaceId, "en7")
            try expectEqual(viewModel.startIPText, "10.10.10.101")
            try expectEqual(viewModel.endIPText, "10.10.10.254")
            try expectEqual(viewModel.poolRangeText, "可分配范围：10.10.10.101 - 10.10.10.254")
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
                conflictChecker: StubPoolConflictChecker(conflicts: []),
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
    TestCase(name: "AppViewModelTests.leavesGatewayAndDNSBlankWhenInterfaceDoesNotProvideThem") {
        let interface = NetworkInterface(
            id: "en7@10.10.10.100",
            systemInterfaceId: "en7",
            displayName: "AX88179A",
            ipv4Address: try IPv4Address("10.10.10.100"),
            subnetMask: try IPv4Address("255.255.255.0"),
            gatewayAddress: nil,
            dnsServers: [],
            isWired: true,
            isActive: true
        )
        let helper = MockHelperClient()
        let viewModel = await MainActor.run {
            AppViewModel(
                interfaceProvider: StubInterfaceProvider(interfaces: [interface]),
                helperClient: helper,
                conflictChecker: StubPoolConflictChecker(conflicts: []),
                settingsStore: InMemoryAppSettingsStore()
            )
        }

        try await viewModel.refreshInterfaces()
        try await viewModel.startService()

        try await MainActor.run {
            try expectEqual(viewModel.gatewayText, "")
            try expectEqual(viewModel.dnsText, "")
            try expectEqual(helper.startedConfig?.routerAddress, nil)
            try expectEqual(helper.startedConfig?.dnsServers, [])
            try expectEqual(viewModel.status, .running)
        }
    },
    TestCase(name: "AppViewModelTests.clearsSavedGatewayAndDNSWhenCurrentInterfaceHasNone") {
        let interface = NetworkInterface(
            id: "en7@10.10.10.100",
            systemInterfaceId: "en7",
            displayName: "AX88179A",
            ipv4Address: try IPv4Address("10.10.10.100"),
            subnetMask: try IPv4Address("255.255.255.0"),
            gatewayAddress: nil,
            dnsServers: [],
            isWired: true,
            isActive: true
        )
        let store = InMemoryAppSettingsStore(settings: DHCPToolAppSettings(
            selectedInterfaceId: "en7@10.10.10.100",
            startIPText: "10.10.10.101",
            endIPText: "10.10.10.254",
            subnetMaskText: "255.255.255.0",
            gatewayText: "10.10.10.100",
            dnsText: "192.168.1.1"
        ))
        let helper = MockHelperClient()
        let viewModel = await MainActor.run {
            AppViewModel(
                interfaceProvider: StubInterfaceProvider(interfaces: [interface]),
                helperClient: helper,
                conflictChecker: StubPoolConflictChecker(conflicts: []),
                settingsStore: store
            )
        }

        try await viewModel.refreshInterfaces()
        try await viewModel.startService()

        try await MainActor.run {
            try expectEqual(viewModel.gatewayText, "")
            try expectEqual(viewModel.dnsText, "")
            try expectEqual(helper.startedConfig?.routerAddress, nil)
            try expectEqual(helper.startedConfig?.dnsServers, [])
            try expectEqual(viewModel.status, .running)
        }
    },
    TestCase(name: "AppViewModelTests.ignoresBlankSavedStartIPAndUsesInterfaceDefault") {
        let interface = NetworkInterface(
            id: "en7@10.10.10.100",
            systemInterfaceId: "en7",
            displayName: "AX88179A",
            ipv4Address: try IPv4Address("10.10.10.100"),
            subnetMask: try IPv4Address("255.255.255.0"),
            gatewayAddress: nil,
            dnsServers: [],
            isWired: true,
            isActive: true
        )
        let store = InMemoryAppSettingsStore(settings: DHCPToolAppSettings(
            selectedInterfaceId: "en7@10.10.10.100",
            startIPText: "",
            endIPText: "10.10.10.254",
            subnetMaskText: "255.255.255.0"
        ))
        let helper = MockHelperClient()
        let viewModel = await MainActor.run {
            AppViewModel(
                interfaceProvider: StubInterfaceProvider(interfaces: [interface]),
                helperClient: helper,
                conflictChecker: StubPoolConflictChecker(conflicts: [try! IPv4Address("10.10.10.11")]),
                settingsStore: store
            )
        }

        try await viewModel.refreshInterfaces()
        await viewModel.handlePrimaryButton()

        try await MainActor.run {
            try expectEqual(viewModel.startIPText, "10.10.10.101")
            try expectEqual(viewModel.endIPText, "10.10.10.254")
            try expectEqual(viewModel.gatewayText, "")
            try expectEqual(viewModel.dnsText, "")
            try expectEqual(helper.startedConfig?.poolStart.description, "10.10.10.101")
            try expectEqual(viewModel.status, .running)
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
                conflictChecker: StubPoolConflictChecker(conflicts: []),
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
            try expectEqual(helper.startedConfig?.leaseDurationSeconds, 3600)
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
        let helper = LocalDevelopmentHelperClient(
            transportFactory: { transport },
            interfaceAddressConfigurator: NoopDHCPInterfaceAddressConfigurator()
        )
        let viewModel = await MainActor.run {
            AppViewModel(
                interfaceProvider: StubInterfaceProvider(interfaces: [interface]),
                helperClient: helper,
                conflictChecker: StubPoolConflictChecker(conflicts: []),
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
                conflictChecker: StubPoolConflictChecker(conflicts: []),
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
    TestCase(name: "AppViewModelTests.preflightBlocksAddressConflict") {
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
            try expect(
                viewModel.logs.contains { $0 == "已阻止 DHCP 启动：地址池已有设备响应：10.10.10.120" },
                "Address conflicts should be logged as a startup blocker"
            )
            try expectEqual(conflictChecker.checkedConfig?.poolStart.description, "10.10.10.101")
            try expectEqual(conflictChecker.checkedConfig?.poolEnd.description, "10.10.10.130")
        }
    },
    TestCase(name: "AppViewModelTests.autoStartRunsWhenNewInterfaceAppearsAfterInitialRefresh") {
        let interface = NetworkInterface(
            id: "en7@10.10.10.100",
            systemInterfaceId: "en7",
            displayName: "AX88179A",
            ipv4Address: try IPv4Address("10.10.10.100"),
            subnetMask: try IPv4Address("255.255.255.0"),
            isWired: true,
            isActive: true
        )
        let provider = MutableInterfaceProvider(interfaces: [])
        let helper = MockHelperClient()
        let viewModel = await MainActor.run {
            AppViewModel(
                interfaceProvider: provider,
                helperClient: helper,
                conflictChecker: StubPoolConflictChecker(conflicts: []),
                settingsStore: InMemoryAppSettingsStore()
            )
        }

        try await viewModel.refreshInterfaces()
        await MainActor.run {
            provider.interfaces = [interface]
        }
        try await viewModel.refreshInterfaces()

        try await MainActor.run {
            try expectEqual(viewModel.status, .running)
            try expectEqual(helper.startCallCount, 1)
            try expectEqual(helper.startedConfig?.interfaceId, "en7")
            try expectEqual(helper.startedConfig?.leaseDurationSeconds, 3600)
            try expect(
                viewModel.logs.contains { $0.contains("检测到新有线网卡 AX88179A，已自动启用 DHCP") },
                "Auto-start should leave a clear Chinese log"
            )
        }
    },
    TestCase(name: "AppViewModelTests.preflightProbeFailurePreventsHelperStart") {
        let interface = NetworkInterface(
            id: "en5",
            displayName: "USB LAN",
            ipv4Address: try IPv4Address("10.10.10.100"),
            subnetMask: try IPv4Address("255.255.255.0"),
            isWired: true,
            isActive: true
        )
        let helper = MockHelperClient()
        let conflictChecker = StubPoolConflictChecker(
            conflicts: [],
            failure: ActiveIPProbeRunnerError.interfaceUnavailable("en5")
        )
        let viewModel = await MainActor.run {
            AppViewModel(
                interfaceProvider: StubInterfaceProvider(interfaces: [interface]),
                helperClient: helper,
                conflictChecker: conflictChecker,
                settingsStore: InMemoryAppSettingsStore()
            )
        }

        try await viewModel.refreshInterfaces()
        await viewModel.handlePrimaryButton()

        try await MainActor.run {
            try expectEqual(viewModel.status, .stopped)
            try expectEqual(helper.startedConfig, nil)
            try expectEqual(viewModel.preflightStatusText, "启动前检查失败：无法在冲突探测前解析网卡 en5")
        }
    },
    TestCase(name: "AppViewModelTests.autoStartCanBeDisabledByPreference") {
        let interface = NetworkInterface(
            id: "en7@10.10.10.100",
            systemInterfaceId: "en7",
            displayName: "AX88179A",
            ipv4Address: try IPv4Address("10.10.10.100"),
            subnetMask: try IPv4Address("255.255.255.0"),
            isWired: true,
            isActive: true
        )
        let provider = MutableInterfaceProvider(interfaces: [])
        let helper = MockHelperClient()
        let store = InMemoryAppSettingsStore(settings: DHCPToolAppSettings(autoStartOnInterfaceAttach: false))
        let viewModel = await MainActor.run {
            AppViewModel(
                interfaceProvider: provider,
                helperClient: helper,
                settingsStore: store
            )
        }

        try await viewModel.refreshInterfaces()
        await MainActor.run {
            provider.interfaces = [interface]
        }
        try await viewModel.refreshInterfaces()

        try await MainActor.run {
            try expectEqual(viewModel.status, .stopped)
            try expectEqual(helper.startCallCount, 0)
            try expectEqual(viewModel.autoStartOnInterfaceAttach, false)
        }
    },
    TestCase(name: "AppViewModelTests.missingRunningInterfaceWaitsForReconnectWithoutStopping") {
        let interface = NetworkInterface(
            id: "en7@10.10.10.100",
            systemInterfaceId: "en7",
            displayName: "AX88179A",
            ipv4Address: try IPv4Address("10.10.10.100"),
            subnetMask: try IPv4Address("255.255.255.0"),
            isWired: true,
            isActive: true
        )
        let provider = MutableInterfaceProvider(interfaces: [interface])
        let helper = MockHelperClient()
        let viewModel = await MainActor.run {
            AppViewModel(
                interfaceProvider: provider,
                helperClient: helper,
                conflictChecker: StubPoolConflictChecker(conflicts: []),
                settingsStore: InMemoryAppSettingsStore(settings: DHCPToolAppSettings(reconnectGraceSeconds: 1)),
                reconnectGraceSeconds: 1
            )
        }

        try await viewModel.refreshInterfaces()
        try await viewModel.startService()
        await MainActor.run {
            viewModel.handle(event: .leaseAssigned(DHCPLease(
                clientMacAddress: "3C:EC:EF:12:34:56",
                assignedAddress: try! IPv4Address("10.10.10.101"),
                assignedAt: Date(),
                expiresAt: Date().addingTimeInterval(600),
                state: .acknowledged
            )))
            provider.interfaces = []
        }
        try await viewModel.refreshInterfaces()

        try await MainActor.run {
            try expect(viewModel.isWaitingForReconnect, "Running service should enter reconnect grace instead of stopping")
            try expectEqual(helper.stopCallCount, 0)
            try expectEqual(viewModel.leases.count, 1)
            try expect(
                viewModel.logs.contains { $0.contains("DHCP 服务和未到期租约会继续保留") },
                "Disconnected state should explain that DHCP and leases remain active"
            )
        }
    },
    TestCase(name: "AppViewModelTests.reconnectedInterfaceKeepsServiceAndLeases") {
        let interface = NetworkInterface(
            id: "en7@10.10.10.100",
            systemInterfaceId: "en7",
            displayName: "AX88179A",
            ipv4Address: try IPv4Address("10.10.10.100"),
            subnetMask: try IPv4Address("255.255.255.0"),
            isWired: true,
            isActive: true
        )
        let provider = MutableInterfaceProvider(interfaces: [interface])
        let helper = MockHelperClient()
        let viewModel = await MainActor.run {
            AppViewModel(
                interfaceProvider: provider,
                helperClient: helper,
                conflictChecker: StubPoolConflictChecker(conflicts: []),
                settingsStore: InMemoryAppSettingsStore(settings: DHCPToolAppSettings(reconnectGraceSeconds: 1)),
                reconnectGraceSeconds: 1
            )
        }

        try await viewModel.refreshInterfaces()
        try await viewModel.startService()
        await MainActor.run {
            viewModel.handle(event: .leaseAssigned(DHCPLease(
                clientMacAddress: "3C:EC:EF:12:34:56",
                assignedAddress: try! IPv4Address("10.10.10.101"),
                assignedAt: Date(),
                expiresAt: Date().addingTimeInterval(600),
                state: .acknowledged
            )))
            provider.interfaces = []
        }
        try await viewModel.refreshInterfaces()
        await MainActor.run {
            provider.interfaces = [interface]
        }
        try await viewModel.refreshInterfaces()

        try await MainActor.run {
            try expectEqual(viewModel.status, .running)
            try expectEqual(helper.stopCallCount, 0)
            try expectEqual(helper.startCallCount, 1)
            try expectEqual(viewModel.leases.count, 1)
            try expect(
                viewModel.logs.contains { $0.contains("所选网卡 AX88179A 已恢复，原 DHCP 服务和租约继续使用") },
                "Reconnect should log that the existing service and leases continue"
            )
        }
    },
    TestCase(name: "AppViewModelTests.reconnectReminderKeepsServiceAndUnexpiredLeases") {
        let interface = NetworkInterface(
            id: "en7@10.10.10.100",
            systemInterfaceId: "en7",
            displayName: "AX88179A",
            ipv4Address: try IPv4Address("10.10.10.100"),
            subnetMask: try IPv4Address("255.255.255.0"),
            isWired: true,
            isActive: true
        )
        let provider = MutableInterfaceProvider(interfaces: [interface])
        let helper = MockHelperClient()
        let viewModel = await MainActor.run {
            AppViewModel(
                interfaceProvider: provider,
                helperClient: helper,
                conflictChecker: StubPoolConflictChecker(conflicts: []),
                settingsStore: InMemoryAppSettingsStore(settings: DHCPToolAppSettings(reconnectGraceSeconds: 0.05)),
                reconnectGraceSeconds: 0.05
            )
        }

        try await viewModel.refreshInterfaces()
        try await viewModel.startService()
        await MainActor.run {
            viewModel.handle(event: .leaseAssigned(DHCPLease(
                clientMacAddress: "3C:EC:EF:12:34:56",
                assignedAddress: try! IPv4Address("10.10.10.101"),
                assignedAt: Date(),
                expiresAt: Date().addingTimeInterval(600),
                state: .acknowledged
            )))
            provider.interfaces = []
        }
        try await viewModel.refreshInterfaces()
        try await Task.sleep(nanoseconds: 200_000_000)

        try await MainActor.run {
            try expectEqual(viewModel.status, .running)
            try expectEqual(helper.stopCallCount, 0)
            try expect(viewModel.isWaitingForReconnect, "The app should keep waiting after showing the reminder")
            try expectEqual(viewModel.leases.count, 1)
            try expect(
                viewModel.logs.contains { $0.contains("仍未恢复，DHCP 服务继续运行") },
                "Reminder should explain that DHCP continues running"
            )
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
    TestCase(name: "AppViewModelTests.startTimeoutStopsHelperThatStartsAfterCancellation") {
        let interface = NetworkInterface(
            id: "en5",
            displayName: "USB LAN",
            ipv4Address: try IPv4Address("10.10.10.100"),
            subnetMask: try IPv4Address("255.255.255.0"),
            isWired: true,
            isActive: true
        )
        let helper = LateStartingHelperClient(startDelay: 0.15)
        let viewModel = await MainActor.run {
            AppViewModel(
                interfaceProvider: StubInterfaceProvider(interfaces: [interface]),
                helperClient: helper,
                conflictChecker: StubPoolConflictChecker(conflicts: []),
                settingsStore: InMemoryAppSettingsStore(),
                startTimeoutSeconds: 0.05
            )
        }

        try await viewModel.refreshInterfaces()
        await viewModel.handlePrimaryButton()
        try await Task.sleep(nanoseconds: 350_000_000)

        try expect(!helper.isRunning, "A helper that starts after the timeout must receive a compensating stop")
        try expect(helper.stopCallCount >= 1, "Timeout recovery must issue at least one stop request")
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
    TestCase(name: "AppViewModelTests.onlyAcknowledgedLeasesAreDisplayed") {
        let viewModel = await MainActor.run {
            AppViewModel(helperClient: MockHelperClient(), settingsStore: InMemoryAppSettingsStore())
        }
        let offered = DHCPLease(
            clientMacAddress: "3C:EC:EF:12:34:56",
            assignedAddress: try IPv4Address("10.10.10.101"),
            assignedAt: Date(),
            expiresAt: Date().addingTimeInterval(60),
            state: .offered
        )
        let acknowledged = DHCPLease(
            clientMacAddress: "3C:EC:EF:12:34:57",
            assignedAddress: try IPv4Address("10.10.10.102"),
            assignedAt: Date(),
            expiresAt: Date().addingTimeInterval(60),
            state: .acknowledged
        )

        await MainActor.run {
            viewModel.handle(event: .leaseAssigned(offered))
            viewModel.handle(event: .leaseAssigned(acknowledged))
        }

        try await MainActor.run {
            try expectEqual(viewModel.leases, [acknowledged])
        }
    },
    TestCase(name: "AppViewModelTests.startServiceRetainsUnexpiredAcknowledgedLeases") {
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
                conflictChecker: StubPoolConflictChecker(conflicts: []),
                settingsStore: InMemoryAppSettingsStore()
            )
        }

        try await viewModel.refreshInterfaces()
        await MainActor.run {
            viewModel.handle(event: .leaseAssigned(DHCPLease(
                clientMacAddress: "3C:EC:EF:12:34:56",
                assignedAddress: try! IPv4Address("10.10.10.101"),
                assignedAt: Date(),
                expiresAt: Date().addingTimeInterval(60),
                state: .acknowledged
            )))
        }

        try await viewModel.startService()

        try await MainActor.run {
            try expectEqual(viewModel.leases.count, 1)
            try expectEqual(viewModel.leases.first?.assignedAddress.description, "10.10.10.101")
            try expectEqual(helper.startRequestRetainedLeases.map(\.assignedAddress.description), ["10.10.10.101"])
        }
    },
    TestCase(name: "AppViewModelTests.releasedAddressIsSeededOnlyForItsNewOwnerOnRestart") {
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
                conflictChecker: StubPoolConflictChecker(conflicts: []),
                settingsStore: InMemoryAppSettingsStore()
            )
        }
        let address = try IPv4Address("10.10.10.101")
        let firstLease = DHCPLease(
            clientMacAddress: "3C:EC:EF:12:34:56",
            assignedAddress: address,
            assignedAt: Date(),
            expiresAt: Date().addingTimeInterval(60),
            state: .acknowledged
        )
        let secondLease = DHCPLease(
            clientMacAddress: "3C:EC:EF:12:34:57",
            assignedAddress: address,
            assignedAt: Date(),
            expiresAt: Date().addingTimeInterval(60),
            state: .acknowledged
        )

        try await viewModel.refreshInterfaces()
        await MainActor.run {
            viewModel.handle(event: .leaseAssigned(firstLease))
            viewModel.handle(event: .leaseReleased(firstLease))
            viewModel.handle(event: .leaseAssigned(secondLease))
        }

        try await viewModel.startService()

        try await MainActor.run {
            try expectEqual(viewModel.leases, [secondLease])
            try expectEqual(helper.startRequestRetainedLeases, [secondLease])
        }
    },
    TestCase(name: "AppViewModelTests.stopRetainsLeasesUntilTheyExpire") {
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
                conflictChecker: StubPoolConflictChecker(conflicts: []),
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
            try expectEqual(viewModel.leases.count, 1)
            try expect(
                viewModel.logs.contains { $0.contains("已保留未到期租约") },
                "Stop should tell the user unexpired leases are retained until app exit or expiry"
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

private final class MutableInterfaceProvider: NetworkInterfaceProviding, @unchecked Sendable {
    var interfaces: [NetworkInterface]

    init(interfaces: [NetworkInterface]) {
        self.interfaces = interfaces
    }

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
    var startRequestRetainedLeases: [DHCPLease] = []
    var startCallCount = 0
    var stopCallCount = 0
    var repairCalled = false
    var uninstallCalled = false
    var registrationWork: (() async -> Void)?

    func start(config: DHCPConfig, retainedLeases: [DHCPLease]) async throws {
        startCallCount += 1
        startedConfig = config
        startRequestRetainedLeases = retainedLeases
    }

    func prepareForStart() async throws {}

    func repairHelperRegistration() async throws {
        repairCalled = true
        await registrationWork?()
    }

    func uninstallHelperRegistration() async throws {
        uninstallCalled = true
        await registrationWork?()
    }

    func stop() async throws {
        stopCallCount += 1
    }
}

private final class StubPoolConflictChecker: PoolConflictChecking {
    let conflicts: [IPv4Address]
    let failure: Error?
    var checkedConfig: DHCPConfig?

    init(conflicts: [IPv4Address], failure: Error? = nil) {
        self.conflicts = conflicts
        self.failure = failure
    }

    func usedAddresses(in config: DHCPConfig) async throws -> [IPv4Address] {
        checkedConfig = config
        if let failure {
            throw failure
        }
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

    func send(_ packet: [UInt8], to destination: IPv4Address) throws {}

    func close() {}
}

private final class FailingHelperClient: HelperClientProtocol {
    var onEvent: ((HelperEvent) -> Void)?

    func start(config: DHCPConfig, retainedLeases: [DHCPLease]) async throws {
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

    func start(config: DHCPConfig, retainedLeases: [DHCPLease]) async throws {
        startCalled = true
    }

    func repairHelperRegistration() async throws {}

    func uninstallHelperRegistration() async throws {}

    func stop() async throws {}
}

private final class SlowStartingHelperClient: HelperClientProtocol {
    var onEvent: ((HelperEvent) -> Void)?

    func prepareForStart() async throws {}

    func start(config: DHCPConfig, retainedLeases: [DHCPLease]) async throws {
        try await Task.sleep(nanoseconds: 5_000_000_000)
    }

    func repairHelperRegistration() async throws {}

    func uninstallHelperRegistration() async throws {}

    func stop() async throws {}
}

private final class NeverReplyingHelperClient: HelperClientProtocol {
    var onEvent: ((HelperEvent) -> Void)?

    func prepareForStart() async throws {}

    func start(config: DHCPConfig, retainedLeases: [DHCPLease]) async throws {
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

private final class LateStartingHelperClient: HelperClientProtocol, @unchecked Sendable {
    var onEvent: ((HelperEvent) -> Void)?
    private let lock = NSLock()
    private let startDelay: TimeInterval
    private var running = false
    private var binding = false
    var didStartBinding: Bool { lock.withLock { binding } }
    private var stops = 0

    init(startDelay: TimeInterval) {
        self.startDelay = startDelay
    }

    func prepareForStart() async throws {}

    func start(config: DHCPConfig, retainedLeases: [DHCPLease]) async throws {
        lock.withLock { binding = true }
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + startDelay) {
                self.lock.lock()
                self.running = true
                self.lock.unlock()
                continuation.resume()
            }
        }
    }

    func repairHelperRegistration() async throws {}

    func uninstallHelperRegistration() async throws {}

    func stop() async throws {
        markStopped()
    }

    private func markStopped() {
        lock.lock()
        running = false
        stops += 1
        lock.unlock()
    }

    var isRunning: Bool {
        lock.lock()
        defer { lock.unlock() }
        return running
    }

    var stopCallCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return stops
    }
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

private func leaseTestSecondaryAddress(_ id: String) throws -> NetworkInterface {
    NetworkInterface(id: "\(id)@192.168.9.1", systemInterfaceId: id, displayName: id,
                     ipv4Address: try IPv4Address("192.168.9.1"), subnetMask: IPv4Address(rawValue: 0xffffff00),
                     isWired: true, isActive: true)
}

private func leaseTestInterface(_ id: String) -> NetworkInterface {
    NetworkInterface(id: id, displayName: id, ipv4Address: IPv4Address(rawValue: 0xc0a80801),
                     subnetMask: IPv4Address(rawValue: 0xffffff00), isWired: true, isActive: true)
}

private func leaseTestBinding(mac: String = "3C:EC:EF:12:34:56", duration: TimeInterval = 300) -> DHCPLease {
    DHCPLease(clientMacAddress: mac, assignedAddress: IPv4Address(rawValue: 0xc0a80832), assignedAt: Date(),
              expiresAt: Date().addingTimeInterval(duration), state: .acknowledged)
}

private final class BlockingBindTransport: DHCPTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var opening = false
    private var interface = ""
    var boundInterface: String { lock.withLock { interface } }
    let allowOpen = DispatchSemaphore(value: 0)
    private let fails: Bool
    var isOpening: Bool { lock.withLock { opening } }
    init(fails: Bool) { self.fails = fails }
    func open(interfaceId: String) throws {
        lock.withLock { opening = true; interface = interfaceId }
        guard allowOpen.wait(timeout: .now() + 2) == .success, !fails else { throw DHCPUdpTransportError.bindFailed }
    }
    func receive() async throws -> [UInt8]? { nil }
    func send(_ packet: [UInt8], to destination: IPv4Address) throws {}
    func close() {}
}

private final class DelayedPreflight: PoolConflictChecking, @unchecked Sendable {
    private let lock = NSLock()
    private var stored: CheckedContinuation<[IPv4Address], Never>?
    var waiting: Bool { lock.withLock { stored != nil } }
    func resume() {
        lock.withLock {
            stored?.resume(returning: [])
            stored = nil
        }
    }
    func usedAddresses(in config: DHCPConfig) async throws -> [IPv4Address] {
        await withCheckedContinuation { continuation in lock.withLock { stored = continuation } }
    }
}

private func leaseSessionModel(_ provider: MutableInterfaceProvider, _ helper: MockHelperClient) async -> AppViewModel {
    await MainActor.run {
        AppViewModel(interfaceProvider: provider, helperClient: helper,
                     conflictChecker: StubPoolConflictChecker(conflicts: []),
                     settingsStore: InMemoryAppSettingsStore(settings: DHCPToolAppSettings(leaseDurationMinutes: 5)))
    }
}

private func verifySavedAdapter(late: Bool, anotherFirst: Bool = false) async throws {
    let adapter = InterfaceCandidate(id: "en5", displayName: "USB Ethernet", ipv4: "192.168.8.1",
                                     subnetMask: "255.255.255.0", type: .ethernet, isActive: false)
    guard let first = try NetworkInterfaceProvider.filterCandidates([adapter]).first else {
        throw TestFailure.failed("Expected configured adapter without carrier")
    }
    let provider = MutableInterfaceProvider(interfaces: late ? [] : [first])
    let helper = MockHelperClient()
    let settings = DHCPToolAppSettings(selectedInterfaceId: first.id, startIPText: "192.168.8.50", endIPText: "192.168.8.59",
                                       subnetMaskText: "255.255.255.0", autoStartOnInterfaceAttach: true, leaseDurationMinutes: 5)
    let store = InMemoryAppSettingsStore(settings: settings)
    let model = await MainActor.run {
        AppViewModel(interfaceProvider: provider, helperClient: helper,
                     conflictChecker: StubPoolConflictChecker(conflicts: []), settingsStore: store)
    }
    try await model.refreshInterfaces()
    if late {
        let other = InterfaceCandidate(id: "en5", displayName: "USB Ethernet", ipv4: "192.168.9.1",
                                       subnetMask: "255.255.255.0", type: .ethernet, isActive: false)
        provider.interfaces = try NetworkInterfaceProvider.filterCandidates(anotherFirst ? [other, adapter] : [adapter])
        try await model.refreshInterfaces()
    } else { try await model.startService() }
    guard let config = helper.startedConfig else { throw TestFailure.failed("Missing start") }
    try await model.stopService()
    try expectEqual(config.serverAddress, first.ipv4Address)
    try expectEqual([config.poolStart.description, config.poolEnd.description, store.settings.startIPText, store.settings.endIPText],
                    [settings.startIPText, settings.endIPText, settings.startIPText, settings.endIPText])
}

private func verifyCustomPoolMaskChange(end: Int) async throws {
    let first = leaseTestInterface("en5")
    let provider = MutableInterfaceProvider(interfaces: [first])
    let helper = MockHelperClient()
    let model = await leaseSessionModel(provider, helper)
    try await model.refreshInterfaces()
    await MainActor.run {
        model.startIPText = "192.168.8.50"
        model.endIPText = "192.168.8.\(end)"
        model.recalculatePool()
    }
    provider.interfaces = [NetworkInterface(id: first.id, displayName: first.displayName, ipv4Address: first.ipv4Address,
                                             subnetMask: try IPv4Address("255.255.254.0"), isWired: true, isActive: true)]
    try await model.refreshInterfaces()
    try await model.startService()
    guard let config = helper.startedConfig else { throw TestFailure.failed("Missing start") }
    try await model.stopService()
    try expectEqual([config.poolStart.description, config.poolEnd.description], ["192.168.8.50", "192.168.8.\(end)"])
}

private func verifyInvalidSavedPool(legacy: Bool) async throws {
    let first = leaseTestInterface("en5")
    let narrow = NetworkInterface(id: first.id, displayName: first.displayName, ipv4Address: first.ipv4Address,
                                  subnetMask: try IPv4Address("255.255.255.240"), isWired: true, isActive: true)
    let provider = MutableInterfaceProvider(interfaces: [narrow])
    let helper = MockHelperClient()
    let settings = DHCPToolAppSettings(selectedInterfaceId: first.id, startIPText: "192.168.8.50", endIPText: "192.168.8.59",
                                       subnetMaskText: "255.255.255.0", interfaceSubnetMaskText: legacy ? nil : "255.255.255.0",
                                       leaseDurationMinutes: 5)
    let store = InMemoryAppSettingsStore(settings: settings)
    let model = await MainActor.run {
        AppViewModel(interfaceProvider: provider, helperClient: helper,
                     conflictChecker: StubPoolConflictChecker(conflicts: []), settingsStore: store)
    }
    try await model.refreshInterfaces()
    do {
        try await model.startService()
        try await model.stopService()
        throw TestFailure.failed("Unexpected start with a pool beyond the current subnet")
    } catch PoolValidationError.startAddressOutsideSubnet {
        try expectEqual(helper.startCallCount, 0)
    }
}

private final class SessionEventHelper: HelperClientProtocol {
    let receiver = HelperEventReceiver()
    var onEvent: ((HelperEvent) -> Void)?
    var currentID: UUID?
    var nextStopFails = false
    var failureDuringStart: String?
    var retained: [DHCPLease] = []
    var adapter = ""
    func setEventHandler(for requestID: UUID?, _ handler: @escaping (HelperEvent) -> Void) {
        currentID = requestID
        receiver.bind(requestID, handler)
    }
    func prepareForStart() async throws {}
    func start(config: DHCPConfig, retainedLeases: [DHCPLease]) async throws {
        retained = retainedLeases
        adapter = config.interfaceId
        if let message = failureDuringStart, let requestID = currentID {
            let event = HelperServiceEvent(requestID: requestID, event: .statusChanged(.error(message)))
            receiver.receive(try XPCPayloadCodec.encode(event))
            for _ in 0..<100 {
                if await MainActor.run(body: { self.currentID == nil }) { return }
                try await Task.sleep(nanoseconds: 5_000_000)
            }
            throw TestFailure.failed("Startup error was never delivered")
        }
    }
    func stop() async throws {
        if nextStopFails {
            nextStopFails = false
            throw HelperClientError.proxyUnavailable
        }
    }
    func repairHelperRegistration() async throws {}
    func uninstallHelperRegistration() async throws {}
}

private func verifyOldLeaseDelivery(legacy: Bool, failedStop: Bool) async throws {
    let first = leaseTestInterface("en5")
    let next = leaseTestInterface("en6")
    let provider = MutableInterfaceProvider(interfaces: [first, next])
    let helper = SessionEventHelper()
    let model = await MainActor.run {
        AppViewModel(interfaceProvider: provider, helperClient: helper,
                     conflictChecker: StubPoolConflictChecker(conflicts: []),
                     settingsStore: InMemoryAppSettingsStore(settings: DHCPToolAppSettings(leaseDurationMinutes: 5)))
    }
    try await model.refreshInterfaces()
    try await model.startService()
    guard let originalID = helper.currentID else { throw TestFailure.failed("Missing service ID") }
    let late = HelperEvent.leaseAssigned(leaseTestBinding())
    let bytes = legacy ? try XPCPayloadCodec.encode(late)
        : try XPCPayloadCodec.encode(HelperServiceEvent(requestID: originalID, event: late))
    helper.nextStopFails = failedStop
    do { try await model.stopService() } catch HelperClientError.proxyUnavailable where failedStop {}
    try await MainActor.run {
        try expect(model.canEditConfiguration, "Adapter picker should be editable")
        model.selectedInterface = next
    }
    if !failedStop { try await model.startService() }
    helper.receiver.receive(bytes)
    helper.receiver.receive(try XPCPayloadCodec.encode(HelperEvent.logEvent("delivery completed")))
    for _ in 0..<100 {
        if await model.logs.contains("delivery completed") { break }
        try await Task.sleep(nanoseconds: 5_000_000)
    }
    let delivered = await model.logs.contains("delivery completed")
    try expect(delivered, "Event delivery did not complete")
    let rows = await model.leases.map(\.assignedAddress)
    if !failedStop { try await model.stopService() }
    try await model.startService()
    try await model.stopService()
    try expectEqual(helper.adapter, "en6")
    try expect(rows.isEmpty && helper.retained.isEmpty,
               "Lease from en5 in en6 UI \(rows); retained on en6 restart \(helper.retained.map(\.assignedAddress))")
}
