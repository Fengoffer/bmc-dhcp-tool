import DHCPToolShared
import Foundation
import Network
import Security

public enum ActiveIPProbeRunnerError: Error, Equatable, LocalizedError, Sendable {
    case interfaceUnavailable(String)

    public var errorDescription: String? {
        switch self {
        case .interfaceUnavailable(let interfaceName):
            return "无法在冲突探测前解析网卡 \(interfaceName)"
        }
    }
}

public final class ActiveIPProbeRunner: @unchecked Sendable {
    public typealias Connector = @Sendable (DHCPToolShared.IPv4Address, Int) async -> ActiveProbeResponse
    public typealias RMCPConnector = @Sendable (DHCPToolShared.IPv4Address, Data) async -> Data?
    public typealias InterfaceResolver = @Sendable (String) -> NWInterface?
    public typealias ReadinessCheck = @Sendable () throws -> Void

    private let ports: [Int]
    private let maxConcurrentTargets: Int
    private let connector: Connector
    private let rmcpConnector: RMCPConnector?
    private let readinessCheck: ReadinessCheck

    public init(
        ports: [Int] = [80, 443],
        maxConcurrentTargets: Int = 64,
        connector: @escaping Connector = ActiveIPProbeRunner.defaultConnector,
        rmcpConnector: RMCPConnector? = nil,
        readinessCheck: @escaping ReadinessCheck = {}
    ) {
        // RMCP is a UDP protocol. Silently dropping TCP 623 here prevents an
        // accepting TCP socket from being misreported as a verified BMC.
        self.ports = ports.filter { $0 != 623 }
        self.maxConcurrentTargets = max(1, maxConcurrentTargets)
        self.connector = connector
        self.rmcpConnector = rmcpConnector
        self.readinessCheck = readinessCheck
    }

    /// Convenience initializer that binds every probe connection to a specific
    /// network interface (e.g. the selected wired NIC). Without this, probes
    /// follow the system default route and end up scanning the Wi-Fi subnet.
    public convenience init(
        ports: [Int] = [80, 443],
        maxConcurrentTargets: Int = 64,
        boundInterfaceName: String?
    ) {
        self.init(
            ports: ports,
            maxConcurrentTargets: maxConcurrentTargets,
            boundInterfaceName: boundInterfaceName,
            interfaceResolver: { NWInterface.lookup(name: $0) }
        )
    }

    public convenience init(
        ports: [Int] = [80, 443],
        maxConcurrentTargets: Int = 64,
        boundInterfaceName: String?,
        interfaceResolver: @escaping InterfaceResolver
    ) {
        guard let requestedInterfaceName = boundInterfaceName.flatMap({ $0.isEmpty ? nil : $0 }) else {
            self.init(ports: ports, maxConcurrentTargets: maxConcurrentTargets)
            return
        }

        // TCP and UDP probes share the same lazy resolver. This keeps interface
        // lookup off the UI thread and guarantees that a missing selected NIC
        // fails both transports closed without a default-route fallback.
        let cachedInterface = CachedInterfaceResolver(
            name: requestedInterfaceName,
            resolver: interfaceResolver
        )
        self.init(
            ports: ports,
            maxConcurrentTargets: maxConcurrentTargets,
            connector: ActiveIPProbeRunner.makeConnector(
                requestedInterfaceName: requestedInterfaceName,
                cachedInterface: cachedInterface
            ),
            rmcpConnector: ActiveIPProbeRunner.makeRMCPConnector(
                cachedInterface: cachedInterface
            ),
            readinessCheck: {
                guard cachedInterface.resolve() != nil else {
                    throw ActiveIPProbeRunnerError.interfaceUnavailable(requestedInterfaceName)
                }
            }
        )
    }

    public func scan(
        targets: [DiscoveryTarget],
        progress: @escaping @Sendable (String) -> Void
    ) async -> [DiscoveryResult] {
        await scan(targets: targets, progress: progress, result: { _ in })
    }

    public func scanRequiringAvailableInterface(
        targets: [DiscoveryTarget],
        progress: @escaping @Sendable (String) -> Void
    ) async throws -> [DiscoveryResult] {
        try readinessCheck()
        return await scan(targets: targets, progress: progress)
    }

    public func scan(
        targets: [DiscoveryTarget],
        progress: @escaping @Sendable (String) -> Void,
        result resultHandler: @escaping @Sendable (DiscoveryResult) -> Void
    ) async -> [DiscoveryResult] {
        await withTaskGroup(of: DiscoveryResult?.self, returning: [DiscoveryResult].self) { group in
            var nextIndex = 0
            var inFlightCount = 0
            var results: [DiscoveryResult] = []

            func enqueueNextTarget() {
                guard nextIndex < targets.count, !Task.isCancelled else {
                    return
                }

                let target = targets[nextIndex]
                nextIndex += 1
                inFlightCount += 1
                group.addTask { [ports, connector, rmcpConnector] in
                    await ActiveIPProbeRunner.probe(
                        target: target,
                        ports: ports,
                        connector: connector,
                        rmcpConnector: rmcpConnector,
                        progress: progress
                    )
                }
            }

            while inFlightCount < maxConcurrentTargets && nextIndex < targets.count {
                enqueueNextTarget()
            }

            while let result = await group.next() {
                inFlightCount -= 1
                if let result {
                    results.append(result)
                    resultHandler(result)
                }
                if Task.isCancelled {
                    group.cancelAll()
                    continue
                }
                enqueueNextTarget()
            }

            return results.sorted { $0.ipAddress < $1.ipAddress }
        }
    }

    private static func probe(
        target: DiscoveryTarget,
        ports: [Int],
        connector: @escaping Connector,
        rmcpConnector: RMCPConnector?,
        progress: @escaping @Sendable (String) -> Void
    ) async -> DiscoveryResult? {
        guard !Task.isCancelled else {
            return nil
        }

        progress(target.label)
        let selectedResponse = await withTaskGroup(
            of: ActiveProbeCandidate?.self,
            returning: ActiveProbeCandidate?.self
        ) { group in
            for (index, port) in ports.enumerated() {
                group.addTask {
                    .tcp(index: index, response: await connector(target.address, port))
                }
            }

            if let rmcpConnector {
                group.addTask {
                    guard let response = await rmcpConnector(target.address, asfPresencePing),
                          ActiveIPProbeRunner.isValidASFPresencePong(response) else {
                        return nil
                    }
                    return .rmcp
                }
            }

            var rmcpResponse: ActiveProbeCandidate?
            var tcpResponses: [(index: Int, response: ActiveProbeResponse)] = []
            for await candidate in group {
                switch candidate {
                case .rmcp:
                    rmcpResponse = candidate
                case let .tcp(index, response):
                    if response.isOpen {
                        tcpResponses.append((index, response))
                    }
                case nil:
                    break
                }
            }
            return rmcpResponse ?? tcpResponses
                .min { $0.index < $1.index }
                .map { .tcp(index: $0.index, response: $0.response) }
        }

        guard !Task.isCancelled, let selectedResponse else {
            return nil
        }

        if case .rmcp = selectedResponse {
            return DiscoveryResult(
                ipAddress: target.address,
                macAddress: nil,
                source: .udpPort(623),
                confidence: .high,
                lastSeenAt: Date(),
                notes: "IPMI RMCP 响应：\(target.label) · ASF Presence Pong",
                serviceHint: "IPMI RMCP"
            )
        }

        guard case let .tcp(_, probeResponse) = selectedResponse else {
            return nil
        }
        let port = probeResponse.port
        let serviceHint = probeResponse.serviceHint ?? BMCFingerprint.identify(texts: [
            DiscoverySource.tcpPort(port).displayName,
            probeResponse.evidence
        ])
        let notes = [
            "\(DiscoverySource.tcpPort(port).displayName)：\(target.label)",
            serviceHint.map { "识别：\($0)" },
            probeResponse.evidence
        ].compactMap { $0 }.joined(separator: " · ")
        return DiscoveryResult(
            ipAddress: target.address,
            macAddress: nil,
            source: .tcpPort(port),
            confidence: serviceHint == nil ? .medium : .high,
            lastSeenAt: Date(),
            notes: notes,
            serviceHint: serviceHint
        )
    }

    public static let defaultConnector: Connector = ActiveIPProbeRunner.makeConnector(boundInterfaceName: nil)

    /// Builds a connector that probes a TCP port. When `boundInterfaceName` is
    /// provided, every connection is pinned to that interface via
    /// `NWParameters.requiredInterface`, so probes leave the chosen wired NIC
    /// instead of the system default route (Wi-Fi).
    public static func makeConnector(boundInterfaceName: String?) -> Connector {
        makeConnector(
            boundInterfaceName: boundInterfaceName,
            interfaceResolver: { NWInterface.lookup(name: $0) }
        )
    }

    public static func makeConnector(
        boundInterfaceName: String?,
        interfaceResolver: @escaping InterfaceResolver
    ) -> Connector {
        let requestedInterfaceName = boundInterfaceName.flatMap { $0.isEmpty ? nil : $0 }
        let cachedInterface = requestedInterfaceName.map {
            CachedInterfaceResolver(name: $0, resolver: interfaceResolver)
        }

        return makeConnector(
            requestedInterfaceName: requestedInterfaceName,
            cachedInterface: cachedInterface
        )
    }

    private static func makeConnector(
        requestedInterfaceName: String?,
        cachedInterface: CachedInterfaceResolver?
    ) -> Connector {
        return { address, port in
            await withCheckedContinuation { continuation in
                guard let nwPort = NWEndpoint.Port(rawValue: UInt16(port)) else {
                    continuation.resume(returning: .closed(address: address, port: port))
                    return
                }

                let requiredInterface = cachedInterface?.resolve()

                // The caller explicitly selected an interface. If it cannot be
                // resolved, fail closed instead of silently sending probes over
                // Wi-Fi, VPN, or another default route.
                if requestedInterfaceName != nil, requiredInterface == nil {
                    continuation.resume(returning: .closed(address: address, port: port))
                    return
                }

                let parameters = NWParameters.tcp
                if let requiredInterface {
                    parameters.requiredInterface = requiredInterface
                }

                let completion = ProbeCompletion()
                let connection = NWConnection(
                    host: NWEndpoint.Host(address.description),
                    port: nwPort,
                    using: parameters
                )

                connection.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        // Claim the result the instant the TCP connection is
                        // established — the port is open regardless of how long
                        // the HTTP fingerprint takes. Doing this *before* the
                        // async fingerprint prevents the connect-timeout below
                        // from racing in and mislabelling an open port as closed.
                        guard completion.finish() else { return }
                        Task {
                            let evidence: String?
                            if let requiredInterface {
                                evidence = await ActiveServiceIdentifier.probeHTTP(
                                    address: address,
                                    port: port,
                                    exchange: ActiveServiceIdentifier.makeHTTPExchange(
                                        requiredInterface: requiredInterface
                                    )
                                )
                            } else {
                                evidence = await ActiveServiceIdentifier.probeHTTP(address: address, port: port)
                            }
                            connection.cancel()
                            continuation.resume(returning: ActiveProbeResponse(
                                address: address,
                                port: port,
                                isOpen: true,
                                serviceHint: BMCFingerprint.identify(texts: [evidence]),
                                evidence: evidence
                            ))
                        }
                    case .failed, .cancelled:
                        if completion.finish() {
                            connection.cancel()
                            continuation.resume(returning: .closed(address: address, port: port))
                        }
                    default:
                        break
                    }
                }

                connection.start(queue: .global(qos: .utility))
                // Connect timeout: only fires if the connection never reached
                // `.ready`. Slightly longer than the original 0.25s to tolerate
                // marginally slower BMC management interfaces.
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + connectTimeoutSeconds) {
                    if completion.finish() {
                        connection.cancel()
                        continuation.resume(returning: .closed(address: address, port: port))
                    }
                }
            }
        }
    }

    private static func makeRMCPConnector(
        cachedInterface: CachedInterfaceResolver
    ) -> RMCPConnector {
        return { address, request in
            await withCheckedContinuation { (continuation: CheckedContinuation<Data?, Never>) in
                guard let requiredInterface = cachedInterface.resolve() else {
                    // A selected interface is mandatory for RMCP. Never let a
                    // missing NIC leak probes onto Wi-Fi, VPN, or another route.
                    continuation.resume(returning: nil)
                    return
                }

                let parameters = NWParameters.udp
                parameters.requiredInterface = requiredInterface

                let completion = ProbeCompletion()
                let connection = NWConnection(
                    host: NWEndpoint.Host(address.description),
                    port: NWEndpoint.Port(rawValue: 623)!,
                    using: parameters
                )

                connection.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        connection.receiveMessage { content, _, _, _ in
                            if completion.finish() {
                                connection.cancel()
                                continuation.resume(returning: content)
                            }
                        }
                        connection.send(content: request, completion: .contentProcessed { error in
                            if error != nil, completion.finish() {
                                connection.cancel()
                                continuation.resume(returning: nil)
                            }
                        })
                    case .failed, .cancelled:
                        if completion.finish() {
                            connection.cancel()
                            continuation.resume(returning: nil)
                        }
                    default:
                        break
                    }
                }

                connection.start(queue: .global(qos: .utility))
                DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + rmcpTimeoutSeconds) {
                    if completion.finish() {
                        connection.cancel()
                        continuation.resume(returning: nil)
                    }
                }
            }
        }
    }

    private static func isValidASFPresencePong(_ data: Data) -> Bool {
        let bytes = [UInt8](data)
        guard bytes.count >= 28,
              bytes[0] == 0x06,
              bytes[1] == 0x00,
              bytes[2] == 0xFF,
              bytes[3] & 0x7F == 0x06,
              Array(bytes[4...7]) == [0x00, 0x00, 0x11, 0xBE],
              bytes[8] == 0x40,
              bytes[9] == 0x00,
              bytes[10] == 0x00 else {
            return false
        }

        let payloadLength = Int(bytes[11])
        return payloadLength >= 16 && bytes.count >= 12 + payloadLength
    }

    /// TCP connect timeout for the default connector.
    private static let connectTimeoutSeconds: TimeInterval = 0.6

    /// ASF Presence Ping response timeout. Targets run concurrently, so this
    /// bounded wait adds protocol evidence without serially slowing a subnet.
    private static let rmcpTimeoutSeconds: TimeInterval = 0.8
}

private let asfPresencePing = Data([
    0x06, 0x00, 0xFF, 0x06,
    0x00, 0x00, 0x11, 0xBE,
    0x80, 0x00, 0x00, 0x00
])

private enum ActiveProbeCandidate: Sendable {
    case tcp(index: Int, response: ActiveProbeResponse)
    case rmcp
}

private extension NWInterface {
    /// Finds an active `NWInterface` by BSD name (e.g. "en7"). Returns nil if
    /// the interface isn't currently available, in which case the connection
    /// falls back to default routing.
    static func lookup(name: String) -> NWInterface? {
        let monitor = NWPathMonitor()
        let semaphore = DispatchSemaphore(value: 0)
        var found: NWInterface?
        monitor.pathUpdateHandler = { path in
            found = path.availableInterfaces.first { $0.name == name }
            semaphore.signal()
        }
        let queue = DispatchQueue(label: "com.dhcp-tool.nwinterface.lookup")
        monitor.start(queue: queue)
        _ = semaphore.wait(timeout: .now() + 1.0)
        monitor.cancel()
        return found
    }
}

public struct ActiveProbeResponse: Equatable, Sendable {
    public let address: DHCPToolShared.IPv4Address
    public let port: Int
    public let isOpen: Bool
    public let serviceHint: String?
    public let evidence: String?

    public init(
        address: DHCPToolShared.IPv4Address,
        port: Int,
        isOpen: Bool,
        serviceHint: String? = nil,
        evidence: String? = nil
    ) {
        self.address = address
        self.port = port
        self.isOpen = isOpen
        self.serviceHint = serviceHint
        self.evidence = evidence
    }

    public static var closed: ActiveProbeResponse {
        ActiveProbeResponse(address: DHCPToolShared.IPv4Address(rawValue: 0), port: 0, isOpen: false)
    }

    public static func closed(address: DHCPToolShared.IPv4Address, port: Int) -> ActiveProbeResponse {
        ActiveProbeResponse(address: address, port: port, isOpen: false)
    }
}

public struct ActiveHTTPResponse: Equatable, Sendable {
    public let headers: [String: String]
    public let body: Data

    public init(headers: [String: String], body: Data) {
        self.headers = Dictionary(uniqueKeysWithValues: headers.map {
            ($0.key.lowercased(), $0.value)
        })
        self.body = body
    }
}

public enum ActiveServiceIdentifier {
    public typealias HTTPExchange = @Sendable (
        DHCPToolShared.IPv4Address,
        Int,
        String
    ) async -> ActiveHTTPResponse?

    public static func probeHTTP(address: DHCPToolShared.IPv4Address, port: Int) async -> String? {
        await probeHTTP(
            address: address,
            port: port,
            exchange: makeHTTPExchange(requiredInterface: nil)
        )
    }

    public static func probeHTTP(
        address: DHCPToolShared.IPv4Address,
        port: Int,
        exchange: @escaping HTTPExchange
    ) async -> String? {
        guard port == 80 || port == 443 else {
            return nil
        }

        // The two public endpoints are independent, so probe them in parallel.
        // Bound exchanges still use the exact same selected interface.
        async let rootResponse = exchange(address, port, "/")
        async let redfishResponse = exchange(address, port, "/redfish/v1")
        let (root, redfishRoot) = await (rootResponse, redfishResponse)

        let evidence = [
            root?.headers["server"].map { "Server：\($0)" },
            root.flatMap { htmlTitle(from: $0.body) }.map { "HTTP 标题：\($0)" },
            redfishRoot.flatMap { redfishEvidence(from: $0.body) }
        ]
            .compactMap { $0 }
            .joined(separator: " · ")
        return evidence.isEmpty ? nil : evidence
    }

    public static func redfishEvidence(from data: Data) -> String? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        let name = object["Name"] as? String
        let product = object["Product"] as? String
        let serviceTag = object["ServiceTag"] as? String
        let value = [name, product, serviceTag]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
        return value.map { "Redfish：\($0)" }
    }

    static func makeHTTPExchange(requiredInterface: NWInterface?) -> HTTPExchange {
        { address, port, path in
            guard port == 80 || port == 443 else { return nil }

            let queue = DispatchQueue(
                label: "com.dhcp-tool.http-fingerprint.\(address.description).\(port)",
                qos: .utility
            )
            let tcpOptions = NWProtocolTCP.Options()
            let parameters: NWParameters
            if port == 443 {
                let tlsOptions = NWProtocolTLS.Options()
                // BMCs overwhelmingly use self-signed management certificates.
                // This probe sends no credentials and only reads public product
                // fingerprints, so trust acceptance is intentionally scoped to
                // this short-lived connection.
                sec_protocol_options_set_verify_block(
                    tlsOptions.securityProtocolOptions,
                    { _, _, complete in complete(true) },
                    queue
                )
                parameters = NWParameters(tls: tlsOptions, tcp: tcpOptions)
            } else {
                parameters = NWParameters(tls: nil, tcp: tcpOptions)
            }
            if let requiredInterface {
                parameters.requiredInterface = requiredInterface
            }

            guard let nwPort = NWEndpoint.Port(rawValue: UInt16(port)) else {
                return nil
            }
            let connection = NWConnection(
                host: NWEndpoint.Host(address.description),
                port: nwPort,
                using: parameters
            )
            let hostHeader = port == 80 || port == 443
                ? address.description
                : "\(address.description):\(port)"
            let request = Data((
                "GET \(path) HTTP/1.1\r\n" +
                "Host: \(hostHeader)\r\n" +
                "User-Agent: DHCP-BMC-Probe/1.0\r\n" +
                "Accept: application/json,text/html,*/*\r\n" +
                "Connection: close\r\n\r\n"
            ).utf8)

            return await withCheckedContinuation { continuation in
                let wireExchange = HTTPWireExchange(
                    connection: connection,
                    queue: queue,
                    timeoutSeconds: 0.8,
                    completion: { data in
                        continuation.resume(returning: data.flatMap(parseHTTPResponse))
                    }
                )
                wireExchange.start(request: request)
            }
        }
    }

    private static func parseHTTPResponse(_ data: Data) -> ActiveHTTPResponse? {
        let separator = Data("\r\n\r\n".utf8)
        guard let headerRange = data.range(of: separator),
              let headerText = String(data: data[..<headerRange.lowerBound], encoding: .isoLatin1) else {
            return nil
        }

        var headers: [String: String] = [:]
        for line in headerText.components(separatedBy: "\r\n").dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let value = line[line.index(after: colon)...]
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty {
                headers[name] = value
            }
        }

        var body = Data(data[headerRange.upperBound...])
        if headers["transfer-encoding"]?.lowercased().contains("chunked") == true,
           let decoded = decodeChunkedBody(body) {
            body = decoded
        }
        return ActiveHTTPResponse(headers: headers, body: body)
    }

    private static func decodeChunkedBody(_ body: Data) -> Data? {
        let newline = Data("\r\n".utf8)
        var cursor = body.startIndex
        var decoded = Data()

        while cursor < body.endIndex {
            guard let lineRange = body.range(of: newline, in: cursor..<body.endIndex),
                  let sizeLine = String(data: body[cursor..<lineRange.lowerBound], encoding: .ascii),
                  let sizeText = sizeLine.split(separator: ";", maxSplits: 1).first,
                  let size = Int(sizeText.trimmingCharacters(in: .whitespaces), radix: 16) else {
                return nil
            }
            if size == 0 { return decoded }

            let chunkStart = lineRange.upperBound
            let chunkEnd = chunkStart + size
            guard chunkEnd <= body.endIndex else { return nil }
            decoded.append(body[chunkStart..<chunkEnd])
            cursor = chunkEnd
            if cursor + newline.count <= body.endIndex,
               body[cursor..<(cursor + newline.count)] == newline {
                cursor += newline.count
            }
        }
        return nil
    }

    private static func htmlTitle(from data: Data) -> String? {
        guard let html = String(data: data.prefix(32_768), encoding: .utf8) else {
            return nil
        }
        guard let openRange = html.range(of: "<title", options: [.caseInsensitive]),
              let closeOpenRange = html[openRange.upperBound...].range(of: ">"),
              let closeRange = html[closeOpenRange.upperBound...].range(of: "</title>", options: [.caseInsensitive]) else {
            return nil
        }
        let title = html[closeOpenRange.upperBound..<closeRange.lowerBound]
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? nil : title
    }
}

private final class HTTPWireExchange: @unchecked Sendable {
    private static let maximumResponseBytes = 128 * 1_024

    private let connection: NWConnection
    private let queue: DispatchQueue
    private let timeoutSeconds: TimeInterval
    private let completion: @Sendable (Data?) -> Void
    private let lock = NSLock()
    private var responseData = Data()
    private var isFinished = false
    private var didStartIO = false

    init(
        connection: NWConnection,
        queue: DispatchQueue,
        timeoutSeconds: TimeInterval,
        completion: @escaping @Sendable (Data?) -> Void
    ) {
        self.connection = connection
        self.queue = queue
        self.timeoutSeconds = timeoutSeconds
        self.completion = completion
    }

    func start(request: Data) {
        connection.stateUpdateHandler = { [self] state in
            switch state {
            case .ready:
                startIO(request: request)
            case .failed, .cancelled:
                finish()
            default:
                break
            }
        }
        connection.start(queue: queue)
        queue.asyncAfter(deadline: .now() + timeoutSeconds) { [self] in
            finish()
        }
    }

    private func startIO(request: Data) {
        lock.lock()
        guard !isFinished, !didStartIO else {
            lock.unlock()
            return
        }
        didStartIO = true
        lock.unlock()

        receiveNext()
        connection.send(content: request, completion: .contentProcessed { [self] error in
            if error != nil { finish() }
        })
    }

    private func receiveNext() {
        connection.receive(
            minimumIncompleteLength: 1,
            maximumLength: 16 * 1_024
        ) { [self] data, _, isComplete, error in
            let reachedLimit = append(data)
            if error != nil || isComplete || reachedLimit {
                finish()
            } else {
                receiveNext()
            }
        }
    }

    private func append(_ data: Data?) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !isFinished else { return true }
        if let data {
            responseData.append(data)
        }
        return responseData.count >= Self.maximumResponseBytes
    }

    private func finish() {
        lock.lock()
        guard !isFinished else {
            lock.unlock()
            return
        }
        isFinished = true
        let data = responseData.isEmpty ? nil : responseData
        lock.unlock()

        connection.stateUpdateHandler = nil
        connection.cancel()
        completion(data)
    }
}

private final class ProbeCompletion: @unchecked Sendable {
    private let lock = NSLock()
    private var isFinished = false

    func finish() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !isFinished else { return false }
        isFinished = true
        return true
    }
}

private final class CachedInterfaceResolver: @unchecked Sendable {
    private let name: String
    private let resolver: ActiveIPProbeRunner.InterfaceResolver
    private let lock = NSLock()
    private var hasResolved = false
    private var resolvedInterface: NWInterface?

    init(name: String, resolver: @escaping ActiveIPProbeRunner.InterfaceResolver) {
        self.name = name
        self.resolver = resolver
    }

    func resolve() -> NWInterface? {
        lock.lock()
        defer { lock.unlock() }
        if !hasResolved {
            resolvedInterface = resolver(name)
            hasResolved = true
        }
        return resolvedInterface
    }
}
