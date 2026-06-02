import DHCPToolShared
import Foundation
import Network

public final class ActiveIPProbeRunner: @unchecked Sendable {
    public typealias Connector = @Sendable (DHCPToolShared.IPv4Address, Int) async -> ActiveProbeResponse

    private let ports: [Int]
    private let maxConcurrentTargets: Int
    private let connector: Connector

    public init(
        ports: [Int] = [80, 443, 623],
        maxConcurrentTargets: Int = 64,
        connector: @escaping Connector = ActiveIPProbeRunner.defaultConnector
    ) {
        self.ports = ports
        self.maxConcurrentTargets = max(1, maxConcurrentTargets)
        self.connector = connector
    }

    public func scan(
        targets: [DiscoveryTarget],
        progress: @escaping @Sendable (String) -> Void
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
                group.addTask { [ports, connector] in
                    await ActiveIPProbeRunner.probe(
                        target: target,
                        ports: ports,
                        connector: connector,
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
        connector: Connector,
        progress: @escaping @Sendable (String) -> Void
    ) async -> DiscoveryResult? {
        guard !Task.isCancelled else {
            return nil
        }

        progress(target.label)
        for port in ports {
            if Task.isCancelled {
                return nil
            }
            let probeResponse = await connector(target.address, port)
            if probeResponse.isOpen {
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
        }
        return nil
    }

    public static let defaultConnector: Connector = { address, port in
        await withCheckedContinuation { continuation in
            guard let nwPort = NWEndpoint.Port(rawValue: UInt16(port)) else {
                continuation.resume(returning: .closed(address: address, port: port))
                return
            }

            let completion = ProbeCompletion()
            let connection = NWConnection(
                host: NWEndpoint.Host(address.description),
                port: nwPort,
                using: .tcp
            )

            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    Task {
                        let evidence = await ActiveServiceIdentifier.probeHTTP(address: address, port: port)
                        if completion.finish() {
                            connection.cancel()
                            continuation.resume(returning: ActiveProbeResponse(
                                address: address,
                                port: port,
                                isOpen: true,
                                serviceHint: BMCFingerprint.identify(texts: [evidence]),
                                evidence: evidence
                            ))
                        }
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
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.25) {
                if completion.finish() {
                    connection.cancel()
                    continuation.resume(returning: .closed(address: address, port: port))
                }
            }
        }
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

public enum ActiveServiceIdentifier {
    public static func probeHTTP(address: DHCPToolShared.IPv4Address, port: Int) async -> String? {
        guard port == 80 || port == 443 else {
            return port == 623 ? "IPMI RMCP 端口开放" : nil
        }

        let scheme = port == 443 ? "https" : "http"
        guard let url = URL(string: "\(scheme)://\(address.description)/") else {
            return nil
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 0.6
        request.setValue("DHCP-BMC-Probe/1.0", forHTTPHeaderField: "User-Agent")

        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            let server = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Server")
            let title = htmlTitle(from: data)
            let redfishData = try? await URLSession.shared.data(for: redfishRequest(for: address, port: port)).0
            let redfish = redfishData.flatMap { redfishEvidence(from: $0) }
            return [
                server.map { "Server：\($0)" },
                title.map { "HTTP 标题：\($0)" },
                redfish
            ]
                .compactMap { $0 }
                .joined(separator: " · ")
        } catch {
            return nil
        }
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

    private static func redfishRequest(for address: DHCPToolShared.IPv4Address, port: Int) -> URLRequest {
        let scheme = port == 443 ? "https" : "http"
        let url = URL(string: "\(scheme)://\(address.description)/redfish/v1")!
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 0.6
        request.setValue("DHCP-BMC-Probe/1.0", forHTTPHeaderField: "User-Agent")
        return request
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
