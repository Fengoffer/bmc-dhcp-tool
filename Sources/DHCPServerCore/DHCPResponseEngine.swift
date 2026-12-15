import Foundation
import DHCPToolShared

public struct DHCPResponse: Equatable, Sendable {
    public let messageType: DHCPMessageType
    public let response: DHCPPacket
    public let lease: DHCPLease?
}

/// The outcome of handling a single inbound packet.
public enum DHCPHandlingResult: Sendable {
    /// A packet must be sent back to the client.
    case reply(DHCPResponse)
    /// A lease was removed from the active list (released or quarantined); no
    /// packet is sent.
    case released(DHCPLease)
    /// The packet was understood but needs no response (e.g. INFORM with no lease).
    case ignored

    /// The response payload, if this result produces a reply.
    public var response: DHCPResponse? {
        if case .reply(let response) = self { return response }
        return nil
    }

    /// The outbound message type, if this result produces a reply.
    public var messageType: DHCPMessageType? {
        response?.messageType
    }

    /// The lease produced (reply) or removed (release), if any.
    public var lease: DHCPLease? {
        switch self {
        case .reply(let response): return response.lease
        case .released(let lease): return lease
        case .ignored: return nil
        }
    }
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

    /// Handles a packet without ever throwing for protocol-level reasons. A
    /// malformed, unsupported, or otherwise unexpected packet results in
    /// `.ignored` rather than tearing down the serve loop. Address-pool
    /// exhaustion is surfaced as a `NAK` so the client can recover instead of
    /// hanging.
    public mutating func handle(_ packet: DHCPPacket, receivedAt: Date? = nil) -> DHCPHandlingResult {
        switch packet.messageType {
        case .discover:
            return makeResponseOrNak(to: packet, responseType: .offer, leaseState: .offered, receivedAt: receivedAt)
        case .request:
            if let serverIdentifier = packet.serverIdentifier,
               serverIdentifier != config.serverAddress {
                return .ignored
            }
            guard isValidRequestState(packet) else {
                return .ignored
            }
            guard let requestedAddress = requestAddress(for: packet) else {
                return .ignored
            }
            if shouldReject(requestedAddress: requestedAddress) {
                return .reply(makeNak(to: packet))
            }
            return makeResponseOrNak(
                to: packet,
                responseType: .ack,
                leaseState: .acknowledged,
                requestedAddress: requestedAddress,
                receivedAt: receivedAt
            )
        case .release:
            if let server = packet.serverIdentifier, server != config.serverAddress { return .ignored }
            if let released = allocator.release(
                macAddress: packet.clientMacAddress,
                clientIdentifier: packet.clientIdentifier,
                address: packet.clientIPAddress.rawValue == 0 ? packet.requestedIPAddress : packet.clientIPAddress
            ) {
                return .released(released)
            }
            return .ignored
        case .decline:
            if let serverIdentifier = packet.serverIdentifier,
               serverIdentifier != config.serverAddress {
                return .ignored
            }
            if let declined = allocator.decline(
                macAddress: packet.clientMacAddress,
                address: packet.requestedIPAddress,
                clientIdentifier: packet.clientIdentifier
            ) {
                return .released(declined)
            }
            return .ignored
        case .offer, .ack, .nak, .inform, .none:
            // Server-origin messages, informational requests, and malformed
            // packets are intentionally dropped — they must never stop serving.
            return .ignored
        }
    }

    public var leases: [DHCPLease] {
        allocator.leases
    }

    public func activeLease(for macAddress: String) -> DHCPLease? {
        allocator.activeLease(for: macAddress)
    }

    public func activeLease(for macAddress: String, clientIdentifier: String?, at time: Date? = nil) -> DHCPLease? {
        allocator.activeLease(for: macAddress, clientIdentifier: clientIdentifier, at: time)
    }

    @discardableResult
    public mutating func quarantineConflictingAddress(_ address: IPv4Address, duration: TimeInterval? = nil) -> DHCPLease? {
        allocator.quarantine(address: address, duration: duration)
    }

    mutating func disconnect() {
        allocator.disconnect()
    }

    func reservedLease(for packet: DHCPPacket, at time: Date) -> DHCPLease? {
        allocator.reservedLease(for: packet.clientMacAddress, clientIdentifier: packet.clientIdentifier, at: time)
    }

    mutating func cancelVerification(for id: String) {
        allocator.cancelVerification(for: id)
    }

    mutating func holdForVerification(_ lease: DHCPLease, until deadline: Date) {
        allocator.holdForVerification(lease, until: deadline)
    }

    mutating func delivered(_ lease: DHCPLease, at time: Date, requestHadIdentifier: Bool) -> DHCPLease? {
        allocator.delivered(lease, at: time, requestHadIdentifier: requestHadIdentifier)
    }

    mutating func extendReservation(matching lease: DHCPLease, observedAt time: Date) -> DHCPLease? {
        allocator.extendReservation(matching: lease, observedAt: time)
    }

    private mutating func makeResponseOrNak(
        to packet: DHCPPacket,
        responseType: DHCPMessageType,
        leaseState: DHCPLease.State,
        requestedAddress: IPv4Address? = nil,
        receivedAt: Date?
    ) -> DHCPHandlingResult {
        let bmcHint = BMCFingerprint.identify(texts: [
            packet.hostName,
            packet.vendorClassIdentifier,
            packet.clientIdentifier
        ])
        do {
            let lease = try allocator.lease(
                for: packet.clientMacAddress,
                requestedAddress: requestedAddress,
                state: leaseState,
                hostName: packet.hostName,
                vendorClassIdentifier: packet.vendorClassIdentifier,
                clientIdentifier: packet.clientIdentifier,
                bmcHint: bmcHint,
                receivedAt: receivedAt
            )
            let response = DHCPPacket.reply(
                transactionId: packet.transactionId,
                clientHardwareAddress: packet.clientHardwareAddress,
                yourIPAddress: lease.assignedAddress,
                serverIPAddress: config.serverAddress,
                subnetMask: config.subnetMask,
                leaseSeconds: UInt32(config.leaseDurationSeconds),
                messageType: responseType,
                flags: packet.flags,
                router: config.routerAddress,
                dnsServers: config.dnsServers,
                clientIdentifier: packet.options[DHCPOptionCode.clientIdentifier.rawValue]
            )
            return .reply(DHCPResponse(messageType: responseType, response: response, lease: lease))
        } catch {
            // Pool exhausted (or any allocation failure): answer with a NAK for
            // REQUESTs so the client retries; stay silent for DISCOVERs.
            if responseType == .ack {
                return .reply(makeNak(to: packet))
            }
            return .ignored
        }
    }

    private func requestAddress(for packet: DHCPPacket) -> IPv4Address? {
        if let requestedIPAddress = packet.requestedIPAddress {
            return requestedIPAddress
        }
        if packet.clientIPAddress.rawValue != 0 {
            return packet.clientIPAddress
        }
        return nil
    }

    private func isValidRequestState(_ packet: DHCPPacket) -> Bool {
        if packet.serverIdentifier != nil {
            return packet.requestedIPAddress != nil && packet.clientIPAddress.rawValue == 0
        }
        if packet.requestedIPAddress != nil {
            return packet.clientIPAddress.rawValue == 0
        }
        return packet.clientIPAddress.rawValue != 0
    }

    private func shouldReject(requestedAddress: IPv4Address) -> Bool {
        requestedAddress < config.poolStart || requestedAddress > config.poolEnd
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
            flags: packet.flags,
            router: config.routerAddress,
            dnsServers: config.dnsServers,
            clientIdentifier: packet.options[DHCPOptionCode.clientIdentifier.rawValue]
        )
        return DHCPResponse(messageType: .nak, response: response, lease: nil)
    }
}
