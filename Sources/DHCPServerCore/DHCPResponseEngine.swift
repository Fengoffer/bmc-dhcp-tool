import Foundation
import DHCPToolShared

public struct DHCPResponse: Equatable, Sendable {
    public let messageType: DHCPMessageType
    public let response: DHCPPacket
    public let lease: DHCPLease?
}

public enum DHCPResponseEngineError: Error, Equatable, LocalizedError, Sendable {
    case unsupportedMessageType

    public var errorDescription: String? {
        switch self {
        case .unsupportedMessageType:
            return "不支持的 DHCP 消息类型"
        }
    }
}

public struct DHCPResponseEngine: Sendable {
    private let config: DHCPConfig
    private var allocator: LeaseAllocator

    public init(config: DHCPConfig, allocator: LeaseAllocator) {
        self.config = config
        self.allocator = allocator
    }

    public mutating func handle(_ packet: DHCPPacket) throws -> DHCPResponse {
        switch packet.messageType {
        case .discover:
            return try makeResponse(to: packet, responseType: .offer, leaseState: .offered)
        case .request:
            if shouldReject(request: packet) {
                return makeNak(to: packet)
            }
            return try makeResponse(to: packet, responseType: .ack, leaseState: .acknowledged)
        default:
            throw DHCPResponseEngineError.unsupportedMessageType
        }
    }

    public var leases: [DHCPLease] {
        allocator.leases
    }

    private mutating func makeResponse(to packet: DHCPPacket, responseType: DHCPMessageType, leaseState: DHCPLease.State) throws -> DHCPResponse {
        let bmcHint = BMCFingerprint.identify(texts: [
            packet.hostName,
            packet.vendorClassIdentifier,
            packet.clientIdentifier
        ])
        let lease = try allocator.lease(
            for: packet.clientMacAddress,
            state: leaseState,
            hostName: packet.hostName,
            vendorClassIdentifier: packet.vendorClassIdentifier,
            clientIdentifier: packet.clientIdentifier,
            bmcHint: bmcHint
        )
        let response = DHCPPacket.reply(
            transactionId: packet.transactionId,
            clientHardwareAddress: packet.clientHardwareAddress,
            yourIPAddress: lease.assignedAddress,
            serverIPAddress: config.serverAddress,
            subnetMask: config.subnetMask,
            leaseSeconds: UInt32(config.leaseDurationSeconds),
            messageType: responseType,
            router: config.routerAddress,
            dnsServers: config.dnsServers
        )
        return DHCPResponse(messageType: responseType, response: response, lease: lease)
    }

    private func shouldReject(request packet: DHCPPacket) -> Bool {
        guard let requestedIPAddress = packet.requestedIPAddress else { return false }
        return requestedIPAddress < config.poolStart || requestedIPAddress > config.poolEnd
    }

    private func makeNak(to packet: DHCPPacket) -> DHCPResponse {
        let response = DHCPPacket.reply(
            transactionId: packet.transactionId,
            clientHardwareAddress: packet.clientHardwareAddress,
            yourIPAddress: IPv4Address(rawValue: 0),
            serverIPAddress: config.serverAddress,
            subnetMask: config.subnetMask,
            leaseSeconds: 0,
            messageType: .nak,
            router: config.routerAddress,
            dnsServers: config.dnsServers
        )
        return DHCPResponse(messageType: .nak, response: response, lease: nil)
    }
}
