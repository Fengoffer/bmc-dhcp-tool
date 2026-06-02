import BMCDiscoveryCore
import DHCPToolShared
import Foundation

let activeIPProbeRunnerTests: [TestCase] = [
    TestCase(name: "ActiveIPProbeRunnerTests.emitsResultForOpenProbe") {
        let targets = [
            DiscoveryTarget(address: try IPv4Address("192.168.1.100"), label: "192.168.1.0/24")
        ]
        let runner = ActiveIPProbeRunner(
            ports: [443],
            connector: { address, port in
                ActiveProbeResponse(
                    address: address,
                    port: port,
                    isOpen: address.description == "192.168.1.100" && port == 443
                )
            }
        )

        let results = await runner.scan(targets: targets) { _ in }

        try expectEqual(results.count, 1)
        try expectEqual(results[0].ipAddress.description, "192.168.1.100")
        try expectEqual(results[0].source, .tcpPort(443))
        try expectEqual(results[0].confidence, .medium)
    },
    TestCase(name: "ActiveIPProbeRunnerTests.identifiesBMCFromHttpProbe") {
        let targets = [
            DiscoveryTarget(address: try IPv4Address("192.168.1.120"), label: "192.168.1.0/24")
        ]
        let runner = ActiveIPProbeRunner(
            ports: [443, 623],
            connector: { address, port in
                ActiveProbeResponse(
                    address: address,
                    port: port,
                    isOpen: port == 443,
                    serviceHint: port == 443 ? "Dell iDRAC" : nil,
                    evidence: port == 443 ? "HTTP 标题：Integrated Dell Remote Access Controller" : nil
                )
            }
        )

        let results = await runner.scan(targets: targets) { _ in }

        try expectEqual(results.count, 1)
        try expectEqual(results[0].serviceHint, "Dell iDRAC")
        try expectEqual(results[0].confidence, .high)
        try expect(results[0].notes.contains("Integrated Dell Remote Access Controller"), "Expected HTTP evidence in notes")
    },
    TestCase(name: "ActiveServiceIdentifierTests.identifiesRedfishPayload") {
        let evidence = ActiveServiceIdentifier.redfishEvidence(from: Data("""
        {"@odata.type":"#ServiceRoot.v1_14_0.ServiceRoot","Name":"HPE iLO Redfish"}
        """.utf8))

        try expectEqual(evidence, "Redfish：HPE iLO Redfish")
        try expectEqual(BMCFingerprint.identify(texts: [evidence]), "HPE iLO")
    },
    TestCase(name: "ActiveIPProbeRunnerTests.probesTargetsConcurrently") {
        let targets = try (1...8).map { host in
            DiscoveryTarget(address: try IPv4Address("192.168.1.\(host)"), label: "192.168.1.0/24")
        }
        let tracker = ProbeConcurrencyTracker()
        let runner = ActiveIPProbeRunner(
            ports: [80],
            maxConcurrentTargets: 4,
            connector: { _, _ in
                await tracker.started()
                try? await Task.sleep(nanoseconds: 20_000_000)
                await tracker.finished()
                return ActiveProbeResponse.closed
            }
        )

        _ = await runner.scan(targets: targets) { _ in }

        let maxConcurrent = await tracker.maxConcurrent()
        try expect(maxConcurrent > 1, "Expected active probing to run more than one target at a time")
    }
]

private actor ProbeConcurrencyTracker {
    private var currentCount = 0
    private var maxCount = 0

    func started() {
        currentCount += 1
        maxCount = max(maxCount, currentCount)
    }

    func finished() {
        currentCount -= 1
    }

    func maxConcurrent() -> Int {
        maxCount
    }
}
