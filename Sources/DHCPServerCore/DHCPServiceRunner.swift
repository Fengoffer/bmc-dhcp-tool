import Foundation
import DHCPToolShared

public protocol DHCPTransport: AnyObject {
    func open(interfaceId: String) throws
    func receive() async throws -> [UInt8]?
    func send(_ packet: [UInt8]) throws
    func close()
}

public final class DHCPServiceRunner {
    private let config: DHCPConfig
    private let transport: DHCPTransport
    private var isRunning = false

    public init(config: DHCPConfig, transport: DHCPTransport) {
        self.config = config
        self.transport = transport
    }

    public func start(eventHandler: @escaping (HelperEvent) -> Void) async {
        do {
            try transport.open(interfaceId: config.interfaceId)
            isRunning = true
            eventHandler(.statusChanged(.running))
            var engine = DHCPResponseEngine(config: config, allocator: LeaseAllocator(config: config))

            while isRunning {
                guard let bytes = try await transport.receive() else { break }
                let packet = try DHCPPacket.decode(bytes)
                if packet.messageType == .discover {
                    let identity = [packet.hostName, packet.vendorClassIdentifier]
                        .compactMap { $0 }
                        .joined(separator: " · ")
                    let suffix = identity.isEmpty ? "" : "（\(identity)）"
                    eventHandler(.logEvent("收到 Discover：\(packet.clientMacAddress)\(suffix)"))
                }
                let response = try engine.handle(packet)
                try transport.send(response.response.encode())
                if let lease = response.lease {
                    eventHandler(.leaseAssigned(lease))
                    switch response.messageType {
                    case .offer:
                        eventHandler(.logEvent("已发送 Offer：\(packet.clientMacAddress) -> \(lease.assignedAddress.description)"))
                    case .ack:
                        eventHandler(.logEvent("已发送 ACK：\(packet.clientMacAddress) -> \(lease.assignedAddress.description)"))
                    default:
                        break
                    }
                } else if response.messageType == .nak {
                    let requestedAddress = packet.requestedIPAddress?.description ?? "未知"
                    eventHandler(.logEvent("已发送 NAK：\(packet.clientMacAddress)，请求地址 \(requestedAddress) 不在地址池内"))
                }
            }
        } catch {
            eventHandler(.statusChanged(.error(error.localizedDescription)))
        }
    }

    public func stop() async {
        isRunning = false
        transport.close()
    }
}
