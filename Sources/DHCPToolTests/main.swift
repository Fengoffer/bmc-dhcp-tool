import Foundation

let filters = CommandLine.arguments.dropFirst().drop { $0 != "--filter" }.dropFirst()
let filter = filters.first
let allTests = packageSmokeTests + sharedCoreTests + leaseAllocatorTests + dhcpPacketTests + dhcpResponseEngineTests + xpcPayloadTests + networkInterfaceProviderTests + helperRegistrationTests + poolConflictCheckerTests + fieldGuideTests + diagnosticsExporterTests + vendorLookupTests + statusPresentationTests + appViewModelTests + dhcpServiceRunnerTests + helperEventHandlingTests + discoveryModelTests + discoveryTargetGeneratorTests + discoveryResultStoreTests + activeIPProbeRunnerTests + passiveARPWatcherTests + passivePacketParserTests + discoveryViewModelTests + discoveryAliasManagerTests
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

dispatchMain()
