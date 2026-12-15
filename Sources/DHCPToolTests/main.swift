import Foundation

let filters = CommandLine.arguments.dropFirst().drop { $0 != "--filter" }.dropFirst()
let filter = filters.first
let allTests = packageSmokeTests + sharedCoreTests + leaseAllocatorTests + dhcpPacketTests + dhcpResponseEngineTests + arpAddressConflictProbeTests + xpcPayloadTests + networkInterfaceProviderTests + networkInterfaceRefreshCoordinatorTests + helperRegistrationTests + poolConflictCheckerTests + fieldGuideTests + diagnosticsExporterTests + vendorLookupTests + statusPresentationTests + appViewModelTests + dhcpServiceRunnerTests + cableSwitchTests + helperEventHandlingTests + discoveryModelTests + discoveryTargetGeneratorTests + discoveryResultStoreTests + activeIPProbeRunnerTests + passiveARPWatcherTests + passivePacketParserTests + discoveryViewModelTests + discoveryAliasManagerTests
let selectedTests = allTests.filter { test in
    guard let filter else { return true }
    return test.name.contains(filter)
}

guard !selectedTests.isEmpty else {
    print("No tests matched filter")
    Foundation.exit(1)
}

Task {
    var failures: [(String, Error)] = []
    for test in selectedTests {
        do {
            try await test.run()
            print("PASS \(test.name)")
        } catch {
            failures.append((test.name, error))
            print("FAIL \(test.name): \(error)")
        }
    }

    if failures.isEmpty {
        print("Executed \(selectedTests.count) tests, 0 failures")
        Foundation.exit(0)
    } else {
        print("Executed \(selectedTests.count) tests, \(failures.count) failures")
        Foundation.exit(1)
    }
}

// Keep MainActor work on the main thread as in the macOS app. dispatchMain()
// can move the main queue between worker threads in this command-line runner.
RunLoop.main.run()
// The test task exits explicitly. An unexpectedly stopped loop is a failure.
Foundation.exit(1)
