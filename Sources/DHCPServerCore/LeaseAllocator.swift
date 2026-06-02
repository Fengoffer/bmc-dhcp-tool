import Foundation
import DHCPToolShared

public enum DHCPServerCorePackage {
    public static let isLinked = true
}

public enum LeaseAllocatorError: Error, Equatable, LocalizedError, Sendable {
    case addressPoolExhausted

    public var errorDescription: String? {
        switch self {
        case .addressPoolExhausted:
            return "地址池已用尽"
        }
    }
}

public struct LeaseAllocator: Sendable {
    private let config: DHCPConfig
    private let now: @Sendable () -> Date
    private var leasesByMac: [String: DHCPLease] = [:]
    private var nextAddress: IPv4Address

    public init(config: DHCPConfig, now: @escaping @Sendable () -> Date = { Date() }) {
        self.config = config
        self.now = now
        self.nextAddress = config.poolStart
    }

    public mutating func lease(
        for macAddress: String,
        state: DHCPLease.State,
        hostName: String? = nil,
        vendorClassIdentifier: String? = nil,
        clientIdentifier: String? = nil,
        bmcHint: String? = nil
    ) throws -> DHCPLease {
        let normalizedMac = macAddress.uppercased()
        let currentTime = now()

        if let existing = leasesByMac[normalizedMac] {
            let refreshed = DHCPLease(
                clientMacAddress: normalizedMac,
                assignedAddress: existing.assignedAddress,
                assignedAt: currentTime,
                expiresAt: currentTime.addingTimeInterval(config.leaseDurationSeconds),
                state: state,
                hostName: hostName ?? existing.hostName,
                vendorClassIdentifier: vendorClassIdentifier ?? existing.vendorClassIdentifier,
                clientIdentifier: clientIdentifier ?? existing.clientIdentifier,
                bmcHint: bmcHint ?? existing.bmcHint
            )
            leasesByMac[normalizedMac] = refreshed
            return refreshed
        }

        guard nextAddress <= config.poolEnd else {
            throw LeaseAllocatorError.addressPoolExhausted
        }

        let lease = DHCPLease(
            clientMacAddress: normalizedMac,
            assignedAddress: nextAddress,
            assignedAt: currentTime,
            expiresAt: currentTime.addingTimeInterval(config.leaseDurationSeconds),
            state: state,
            hostName: hostName,
            vendorClassIdentifier: vendorClassIdentifier,
            clientIdentifier: clientIdentifier,
            bmcHint: bmcHint
        )
        leasesByMac[normalizedMac] = lease
        nextAddress = nextAddress.advanced(by: 1)
        return lease
    }

    public var leases: [DHCPLease] {
        leasesByMac.values.sorted { $0.assignedAddress < $1.assignedAddress }
    }
}
