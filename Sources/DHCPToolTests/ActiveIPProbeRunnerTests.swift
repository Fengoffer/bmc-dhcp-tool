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
    TestCase(name: "ActiveIPProbeRunnerTests.sendsASFPresencePingAndPrefersValidPong") {
        let target = DiscoveryTarget(
            address: try IPv4Address("192.168.1.121"),
            label: "192.168.1.0/24"
        )
        let tcpPorts = TCPPortRecorder()
        let rmcp = RMCPProbeRecorder(response: validASFPresencePong)
        let runner = ActiveIPProbeRunner(
            ports: [80, 443, 623],
            connector: { address, port in
                tcpPorts.record(port)
                return ActiveProbeResponse(
                    address: address,
                    port: port,
                    isOpen: port == 443,
                    serviceHint: port == 443 ? "Dell iDRAC" : nil
                )
            },
            rmcpConnector: { address, request in
                rmcp.respond(to: address, request: request)
            }
        )

        let results = await runner.scan(targets: [target]) { _ in }

        try expectEqual(tcpPorts.values.sorted(), [80, 443], "TCP 623 must not be used for RMCP discovery")
        try expectEqual(rmcp.requestCount, 1)
        try expectEqual(rmcp.lastAddress, target.address)
        try expectEqual(rmcp.lastRequest, asfPresencePing)
        try expectEqual(results.count, 1)
        try expectEqual(results[0].source, .udpPort(623))
        try expectEqual(results[0].confidence, .high)
        try expectEqual(results[0].serviceHint, "IPMI RMCP")
    },
    TestCase(name: "ActiveIPProbeRunnerTests.rejectsMalformedRMCPResponse") {
        let target = DiscoveryTarget(
            address: try IPv4Address("192.168.1.122"),
            label: "192.168.1.0/24"
        )
        let runner = ActiveIPProbeRunner(
            ports: [],
            connector: { address, port in
                ActiveProbeResponse.closed(address: address, port: port)
            },
            rmcpConnector: { _, _ in Data([0x06, 0x00, 0xFF, 0x06]) }
        )

        let results = await runner.scan(targets: [target]) { _ in }

        try expectEqual(results.count, 0, "A random UDP packet must not be accepted as an ASF Presence Pong")
    },
    TestCase(name: "ActiveIPProbeRunnerTests.neverTreatsTCP623AsIPMI") {
        let target = DiscoveryTarget(
            address: try IPv4Address("192.168.1.123"),
            label: "192.168.1.0/24"
        )
        let tcpPorts = TCPPortRecorder()
        let runner = ActiveIPProbeRunner(
            ports: [623],
            connector: { address, port in
                tcpPorts.record(port)
                return ActiveProbeResponse(address: address, port: port, isOpen: true)
            }
        )

        let results = await runner.scan(targets: [target]) { _ in }

        try expectEqual(tcpPorts.values, [])
        try expectEqual(results.count, 0)
    },
    TestCase(name: "ActiveServiceIdentifierTests.identifiesRedfishPayload") {
        let evidence = ActiveServiceIdentifier.redfishEvidence(from: Data("""
        {"@odata.type":"#ServiceRoot.v1_14_0.ServiceRoot","Name":"HPE iLO Redfish"}
        """.utf8))

        try expectEqual(evidence, "Redfish：HPE iLO Redfish")
        try expectEqual(BMCFingerprint.identify(texts: [evidence]), "HPE iLO")
    },
    TestCase(name: "ActiveServiceIdentifierTests.usesInjectedExchangeForRootAndRedfish") {
        let exchange = HTTPExchangeRecorder()

        let evidence = await ActiveServiceIdentifier.probeHTTP(
            address: try IPv4Address("192.168.1.120"),
            port: 443,
            exchange: { _, _, path in exchange.response(for: path) }
        )

        try expectEqual(exchange.paths.sorted(), ["/", "/redfish/v1"])
        try expect(evidence?.contains("Server：iDRAC") == true, "Expected server header evidence")
        try expect(evidence?.contains("HTTP 标题：Integrated Dell Remote Access Controller") == true, "Expected HTML title evidence")
        try expect(evidence?.contains("Redfish：Dell iDRAC") == true, "Expected Redfish evidence")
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
    },
    TestCase(name: "ActiveIPProbeRunnerTests.probesPortsForEachTargetConcurrently") {
        let targets = [
            DiscoveryTarget(address: try IPv4Address("192.168.1.20"), label: "192.168.1.0/24")
        ]
        let tracker = ProbeConcurrencyTracker()
        let runner = ActiveIPProbeRunner(
            ports: [80, 443, 623],
            connector: { address, port in
                await tracker.started()
                try? await Task.sleep(nanoseconds: 20_000_000)
                await tracker.finished()
                return ActiveProbeResponse.closed(address: address, port: port)
            },
            rmcpConnector: { _, _ in
                await tracker.started()
                try? await Task.sleep(nanoseconds: 20_000_000)
                await tracker.finished()
                return nil
            }
        )

        _ = await runner.scan(targets: targets) { _ in }

        let maxConcurrent = await tracker.maxConcurrent()
        try expectEqual(maxConcurrent, 3)
    },
    TestCase(name: "ActiveIPProbeRunnerTests.resolvesBoundInterfaceOnlyOnceAndFailsClosed") {
        let lookupCounter = InterfaceLookupCounter()
        let connector = ActiveIPProbeRunner.makeConnector(
            boundInterfaceName: "missing-en99",
            interfaceResolver: { _ in
                lookupCounter.increment()
                return nil
            }
        )
        let address = try IPv4Address("192.168.1.20")

        try expectEqual(lookupCounter.value, 0, "Building a runner must not block the caller while resolving the interface")

        let first = await connector(address, 80)
        let second = await connector(address, 443)

        try expectEqual(lookupCounter.value, 1)
        try expect(!first.isOpen && !second.isOpen, "A missing selected interface must not fall back to the default route")
    },
    TestCase(name: "ActiveIPProbeRunnerTests.boundTCPAndRMCPShareOneFailClosedInterfaceLookup") {
        let lookupCounter = InterfaceLookupCounter()
        let runner = ActiveIPProbeRunner(
            ports: [80, 443],
            maxConcurrentTargets: 1,
            boundInterfaceName: "missing-en99",
            interfaceResolver: { _ in
                lookupCounter.increment()
                return nil
            }
        )
        let target = DiscoveryTarget(
            address: try IPv4Address("192.168.1.20"),
            label: "192.168.1.0/24"
        )

        let results = await runner.scan(targets: [target]) { _ in }

        try expectEqual(lookupCounter.value, 1)
        try expectEqual(results.count, 0, "Missing selected interface must disable both TCP and RMCP probes")
    },
    TestCase(name: "ActiveIPProbeRunnerTests.publishesCandidateBeforeWholeScanCompletes") {
        let targets = [
            DiscoveryTarget(address: try IPv4Address("192.168.1.20"), label: "fast"),
            DiscoveryTarget(address: try IPv4Address("192.168.1.21"), label: "slow")
        ]
        let timing = IncrementalResultTiming()
        let runner = ActiveIPProbeRunner(
            ports: [443],
            connector: { address, port in
                if address.description == "192.168.1.20" {
                    try? await Task.sleep(nanoseconds: 5_000_000)
                    return ActiveProbeResponse(address: address, port: port, isOpen: true)
                }
                try? await Task.sleep(nanoseconds: 80_000_000)
                timing.markSlowProbeFinished()
                return ActiveProbeResponse.closed(address: address, port: port)
            }
        )

        _ = await runner.scan(
            targets: targets,
            progress: { _ in },
            result: { _ in timing.recordPublishedResult() }
        )

        try expect(timing.publishedBeforeSlowProbeFinished, "The first candidate should be published while the remaining scan is still running")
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

private final class InterfaceLookupCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0

    func increment() {
        lock.lock()
        count += 1
        lock.unlock()
    }

    var value: Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
}

private final class IncrementalResultTiming: @unchecked Sendable {
    private let lock = NSLock()
    private var slowProbeFinished = false
    private var didPublishBeforeSlowProbeFinished = false

    func markSlowProbeFinished() {
        lock.lock()
        slowProbeFinished = true
        lock.unlock()
    }

    func recordPublishedResult() {
        lock.lock()
        didPublishBeforeSlowProbeFinished = !slowProbeFinished
        lock.unlock()
    }

    var publishedBeforeSlowProbeFinished: Bool {
        lock.lock()
        defer { lock.unlock() }
        return didPublishBeforeSlowProbeFinished
    }
}

private final class TCPPortRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var ports: [Int] = []

    func record(_ port: Int) {
        lock.lock()
        ports.append(port)
        lock.unlock()
    }

    var values: [Int] {
        lock.lock()
        defer { lock.unlock() }
        return ports
    }
}

private final class RMCPProbeRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private let response: Data?
    private var requests: [(address: IPv4Address, data: Data)] = []

    init(response: Data?) {
        self.response = response
    }

    func respond(to address: IPv4Address, request: Data) -> Data? {
        lock.lock()
        requests.append((address, request))
        lock.unlock()
        return response
    }

    var requestCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return requests.count
    }

    var lastAddress: IPv4Address? {
        lock.lock()
        defer { lock.unlock() }
        return requests.last?.address
    }

    var lastRequest: Data? {
        lock.lock()
        defer { lock.unlock() }
        return requests.last?.data
    }
}

private final class HTTPExchangeRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var requestedPaths: [String] = []

    func response(for path: String) -> ActiveHTTPResponse? {
        lock.lock()
        requestedPaths.append(path)
        lock.unlock()

        if path == "/" {
            return ActiveHTTPResponse(
                headers: ["server": "iDRAC"],
                body: Data("<html><title>Integrated Dell Remote Access Controller</title></html>".utf8)
            )
        }
        if path == "/redfish/v1" {
            return ActiveHTTPResponse(
                headers: [:],
                body: Data("{\"Name\":\"Dell iDRAC\"}".utf8)
            )
        }
        return nil
    }

    var paths: [String] {
        lock.lock()
        defer { lock.unlock() }
        return requestedPaths
    }
}

private let asfPresencePing = Data([
    0x06, 0x00, 0xFF, 0x06,
    0x00, 0x00, 0x11, 0xBE,
    0x80, 0x00, 0x00, 0x00
])

private let validASFPresencePong = Data([
    0x06, 0x00, 0xFF, 0x06,
    0x00, 0x00, 0x11, 0xBE,
    0x40, 0x00, 0x00, 0x10,
    0x00, 0x00, 0x11, 0xBE,
    0x00, 0x00, 0x00, 0x00,
    0x81, 0x00, 0x00, 0x00,
    0x00, 0x00, 0x00, 0x00
])
