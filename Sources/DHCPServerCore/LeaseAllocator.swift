import Foundation
import DHCPToolShared

public enum DHCPServerCorePackage {
    public static let isLinked = true
}

public enum LeaseAllocatorError: Error, Equatable, LocalizedError, Sendable {
    case addressPoolExhausted
    case requestedAddressUnavailable

    public var errorDescription: String? {
        switch self {
        case .addressPoolExhausted:
            return "地址池已用尽"
        case .requestedAddressUnavailable:
            return "客户端请求的地址不可用"
        }
    }
}

public struct LeaseAllocator: Sendable {
    private let config: DHCPConfig
    private let offerHoldDurationSeconds: TimeInterval
    private let declineQuarantineDurationSeconds: TimeInterval
    private let now: @Sendable () -> Date
    private var leasesByIdentity: [String: DHCPLease] = [:]
    private var verificationDeadlines: [String: Date] = [:]
    private var quarantineUntilByAddress: [UInt32: Date] = [:]

    public init(
        config: DHCPConfig,
        retainedLeases: [DHCPLease] = [],
        offerHoldDurationSeconds: TimeInterval = 15,
        declineQuarantineDurationSeconds: TimeInterval = 600,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.config = config
        self.offerHoldDurationSeconds = max(1, offerHoldDurationSeconds)
        self.declineQuarantineDurationSeconds = max(1, declineQuarantineDurationSeconds)
        self.now = now
        let currentTime = now()
        for lease in retainedLeases where lease.expiresAt > currentTime {
            let normalizedMac = lease.clientMacAddress.uppercased()
            let normalizedClientIdentifier = Self.normalizedClientIdentifier(lease.clientIdentifier)
            guard lease.assignedAddress >= config.poolStart,
                  lease.assignedAddress <= config.poolEnd,
                  lease.assignedAddress != config.serverAddress else {
                continue
            }
            let identityKey = Self.identityKey(
                macAddress: normalizedMac,
                clientIdentifier: normalizedClientIdentifier
            )
            leasesByIdentity[identityKey] = DHCPLease(
                clientMacAddress: normalizedMac,
                assignedAddress: lease.assignedAddress,
                assignedAt: lease.assignedAt,
                expiresAt: lease.expiresAt,
                state: lease.state,
                hostName: lease.hostName,
                vendorClassIdentifier: lease.vendorClassIdentifier,
                clientIdentifier: normalizedClientIdentifier,
                bmcHint: lease.bmcHint,
                acknowledgedByMAC: lease.acknowledgedByMAC
            )
        }
    }

    public mutating func lease(
        for macAddress: String,
        requestedAddress: IPv4Address? = nil,
        state: DHCPLease.State,
        hostName: String? = nil,
        vendorClassIdentifier: String? = nil,
        clientIdentifier: String? = nil,
        bmcHint: String? = nil,
        receivedAt: Date? = nil
    ) throws -> DHCPLease {
        let normalizedMac = macAddress.uppercased()
        let currentTime = now()
        // FIFO packets can wait for carrier or a probe. Keep bindings that were
        // valid on arrival. A successful send still starts a full new term.
        let arrival = receivedAt ?? currentTime
        if leasesByIdentity.values.contains(where: { $0.expiresAt <= arrival }) {
            leasesByIdentity = leasesByIdentity.filter { isReserved($0.value, at: arrival) }
            verificationDeadlines = verificationDeadlines.filter { leasesByIdentity[$0.key] != nil }
        }
        let normalizedClientIdentifier = assignmentIdentifier(
            mac: normalizedMac, clientIdentifier: clientIdentifier, at: arrival
        )
        let identityKey = Self.identityKey(
            macAddress: normalizedMac,
            clientIdentifier: normalizedClientIdentifier
        )
        let legacyMacKey = Self.identityKey(macAddress: normalizedMac, clientIdentifier: nil)

        // Upgrade an existing MAC-only binding the first time the same client
        // supplies Option 61. This preserves its address across app upgrades.
        if identityKey != legacyMacKey,
           leasesByIdentity[identityKey] == nil,
           let legacyLease = leasesByIdentity[legacyMacKey],
           legacyLease.clientIdentifier == nil, legacyLease.expiresAt > arrival,
           let normalizedClientIdentifier {
            if let requestedAddress, requestedAddress != legacyLease.assignedAddress {
                throw LeaseAllocatorError.requestedAddressUnavailable
            }
            // DISCOVER preserves the acknowledged record. Its id must follow
            // the new dictionary key even if no subsequent REQUEST arrives.
            leasesByIdentity.removeValue(forKey: legacyMacKey)
            verificationDeadlines[legacyMacKey] = nil
            leasesByIdentity[identityKey] = legacyLease.updating(
                clientIdentifier: normalizedClientIdentifier,
                acknowledgedByMAC: legacyLease.state == .acknowledged ? true : nil
            )
        }

        if let existing = leasesByIdentity[identityKey] {
            // A verification hold only excludes other allocations. It cannot
            // turn a late DISCOVER into an acknowledged renewal.
            guard existing.expiresAt > arrival else { throw LeaseAllocatorError.requestedAddressUnavailable }
            if let requestedAddress, requestedAddress != existing.assignedAddress {
                throw LeaseAllocatorError.requestedAddressUnavailable
            }
            if state == .offered, existing.state == .acknowledged {
                return DHCPLease(
                    clientMacAddress: normalizedMac,
                    assignedAddress: existing.assignedAddress,
                    assignedAt: currentTime,
                    expiresAt: expirationDate(for: .offered, at: currentTime),
                    state: .offered,
                    hostName: hostName ?? existing.hostName,
                    vendorClassIdentifier: vendorClassIdentifier ?? existing.vendorClassIdentifier,
                    clientIdentifier: normalizedClientIdentifier ?? existing.clientIdentifier,
                    bmcHint: bmcHint ?? existing.bmcHint
                )
            }
            let refreshed = DHCPLease(
                clientMacAddress: normalizedMac,
                assignedAddress: existing.assignedAddress,
                assignedAt: currentTime,
                expiresAt: expirationDate(for: state, at: currentTime),
                state: state,
                hostName: hostName ?? existing.hostName,
                vendorClassIdentifier: vendorClassIdentifier ?? existing.vendorClassIdentifier,
                clientIdentifier: normalizedClientIdentifier ?? existing.clientIdentifier,
                bmcHint: bmcHint ?? existing.bmcHint
            )
            leasesByIdentity[identityKey] = refreshed
            return refreshed
        }

        let freeAddress: IPv4Address
        if let requestedAddress {
            guard isAvailable(requestedAddress, at: arrival) else {
                throw LeaseAllocatorError.requestedAddressUnavailable
            }
            freeAddress = requestedAddress
        } else {
            guard let nextAddress = nextAvailableAddress(at: arrival) else {
                throw LeaseAllocatorError.addressPoolExhausted
            }
            freeAddress = nextAddress
        }

        let lease = DHCPLease(
            clientMacAddress: normalizedMac,
            assignedAddress: freeAddress,
            assignedAt: currentTime,
            expiresAt: expirationDate(for: state, at: currentTime),
            state: state,
            hostName: hostName,
            vendorClassIdentifier: vendorClassIdentifier,
            clientIdentifier: normalizedClientIdentifier,
            bmcHint: bmcHint
        )
        leasesByIdentity[identityKey] = lease
        return lease
    }

    /// Releases the lease held by the given MAC so its address returns to the pool.
    /// Returns the released lease if one existed.
    @discardableResult
    public mutating func release(macAddress: String) -> DHCPLease? {
        release(macAddress: macAddress, clientIdentifier: nil)
    }

    @discardableResult
    public mutating func release(macAddress: String, clientIdentifier: String?, address: IPv4Address? = nil) -> DHCPLease? {
        guard let lease = controlLease(macAddress: macAddress, clientIdentifier: clientIdentifier, address: address)
        else { return nil }
        verificationDeadlines[lease.id] = nil
        return leasesByIdentity.removeValue(forKey: lease.id)
    }

    /// Removes a client-reported conflicting address from circulation. Unlike
    /// RELEASE, DECLINE must not make the address immediately reusable.
    @discardableResult
    public mutating func decline(macAddress: String, address: IPv4Address? = nil) -> DHCPLease? {
        decline(macAddress: macAddress, address: address, clientIdentifier: nil)
    }

    @discardableResult
    public mutating func decline(
        macAddress: String,
        address: IPv4Address? = nil,
        clientIdentifier: String?
    ) -> DHCPLease? {
        guard let lease = controlLease(macAddress: macAddress, clientIdentifier: clientIdentifier, address: address)
        else { return nil }
        return quarantine(address: lease.assignedAddress)
    }

    private func controlLease(macAddress: String, clientIdentifier: String?, address: IPv4Address?) -> DHCPLease? {
        let identifier = Self.normalizedClientIdentifier(clientIdentifier)
        let instant = now()
        let mac = macAddress.uppercased()
        let key = assignmentIdentifier(mac: mac, clientIdentifier: identifier, at: instant)
        guard let lease = leaseEntry(macAddress: mac, clientIdentifier: key)?.lease,
              isReserved(lease, at: instant),
              address == nil || address == lease.assignedAddress else { return nil }
        if identifier == lease.clientIdentifier { return lease }
        // assignmentIdentifier infers a missing ID only for a unique live
        // match. A MAC alone must never invalidate another logical client.
        guard identifier == nil, address != nil, lease.acknowledgedByMAC == true else { return nil }
        return lease
    }

    /// Quarantines a server-detected duplicate address and removes any
    /// provisional lease that selected it, so allocation can immediately try
    /// the next pool address without making the conflict reusable.
    @discardableResult
    public mutating func quarantine(address: IPv4Address, duration: TimeInterval? = nil) -> DHCPLease? {
        guard address >= config.poolStart,
              address <= config.poolEnd,
              address != config.serverAddress else {
            return nil
        }
        let matchingLease = leasesByIdentity.first { $0.value.assignedAddress == address }
        if let key = matchingLease?.key {
            leasesByIdentity.removeValue(forKey: key)
            verificationDeadlines[key] = nil
        }
        quarantineUntilByAddress[address.rawValue] = now().addingTimeInterval(duration ?? declineQuarantineDurationSeconds)
        return matchingLease?.value
    }

    mutating func disconnect() {
        let time = now()
        verificationDeadlines.removeAll()
        leasesByIdentity = leasesByIdentity.filter {
            !config.releaseOnDisconnect && $0.value.state == .acknowledged && $0.value.expiresAt > time
        }
    }

    // This short allocation hold is separate from the advertised lease. It
    // can never establish ownership or be renewed by an unverified retry.
    mutating func holdForVerification(_ lease: DHCPLease, until deadline: Date) {
        guard lease.expiresAt < deadline, leasesByIdentity[lease.id] == lease else { return }
        verificationDeadlines[lease.id] = deadline
    }

    mutating func cancelVerification(for id: String) {
        verificationDeadlines[id] = nil
    }

    private func isReserved(_ lease: DHCPLease, at time: Date) -> Bool {
        lease.expiresAt > time || (verificationDeadlines[lease.id] ?? .distantPast) > time
    }

    /// Called on the checked candidate immediately after a successful send.
    /// A slow probe must not consume the offer hold or the advertised lease.
    /// Only a binding that was live when this packet was handled is carried
    /// forward as acknowledged by a DISCOVER.
    mutating func delivered(_ reply: DHCPLease, at time: Date, requestHadIdentifier: Bool) -> DHCPLease? {
        guard let stored = leasesByIdentity[reply.id], stored.assignedAddress == reply.assignedAddress else { return nil }
        let updated: DHCPLease
        if reply.state == .offered, stored.state == .acknowledged {
            let returningOwner = !config.releaseOnDisconnect && stored.clientMacAddress == reply.clientMacAddress
            let deadline = expirationDate(for: returningOwner ? .acknowledged : .offered, at: time)
            updated = stored.updating(expiresAt: max(stored.expiresAt, deadline))
        } else {
            // A fresh ACK candidate starts without a MAC-only exception. Set it
            // only after send succeeds. An explicit ACK restores strict matching.
            updated = stored.updating(
                assignedAt: time, expiresAt: expirationDate(for: stored.state, at: time),
                acknowledgedByMAC: stored.state == .acknowledged && stored.clientIdentifier != nil && !requestHadIdentifier ? true : nil
            )
        }
        verificationDeadlines[updated.id] = nil
        leasesByIdentity[updated.id] = updated
        return updated
    }

    /// The session starts a probe only for an active binding. The reply may
    /// arrive just after expiry. Never recreate a removed or reassigned lease.
    mutating func extendReservation(matching lease: DHCPLease, observedAt time: Date) -> DHCPLease? {
        guard !config.releaseOnDisconnect, lease.state == .acknowledged,
              leasesByIdentity[lease.id] == lease else { return nil }
        let expiresAt = expirationDate(for: .acknowledged, at: time)
        guard expiresAt > lease.expiresAt, expiresAt > now() else { return nil }
        let extended = lease.updating(expiresAt: expiresAt)
        verificationDeadlines[lease.id] = nil
        leasesByIdentity[lease.id] = extended
        return extended
    }

    public func activeLease(for macAddress: String) -> DHCPLease? {
        activeLease(for: macAddress, clientIdentifier: nil)
    }

    public func activeLease(for macAddress: String, clientIdentifier: String?, at time: Date? = nil) -> DHCPLease? {
        let instant = time ?? now()
        guard let lease = reservedLease(for: macAddress, clientIdentifier: clientIdentifier, at: instant),
              lease.expiresAt > instant else { return nil }
        return lease
    }

    /// Also includes a short verification hold, solely for routing pending transactions.
    func reservedLease(for macAddress: String, clientIdentifier: String?, at time: Date) -> DHCPLease? {
        let mac = macAddress.uppercased()
        let identifier = assignmentIdentifier(mac: mac, clientIdentifier: clientIdentifier, at: time)
        guard let entry = leaseEntry(macAddress: mac, clientIdentifier: identifier),
              isReserved(entry.lease, at: time) else { return nil }
        return entry.lease
    }

    // Some BMCs omit Option 61 on a later DISCOVER or REQUEST. Only infer a
    // missing identifier for one unambiguous binding on the same hardware.
    // RELEASE and DECLINE must also pass controlLease's ownership checks.
    private func assignmentIdentifier(mac: String, clientIdentifier: String?, at time: Date) -> String? {
        if let explicit = Self.normalizedClientIdentifier(clientIdentifier) { return explicit }
        let macKey = Self.identityKey(macAddress: mac, clientIdentifier: nil)
        if let direct = leasesByIdentity[macKey], isReserved(direct, at: time) { return nil }
        var match: String?
        for lease in leasesByIdentity.values where lease.clientMacAddress == mac && isReserved(lease, at: time) {
            guard match == nil, let identifier = lease.clientIdentifier else { return nil }
            match = identifier
        }
        return match
    }

    /// Scans the pool in order and returns the first address that is neither held
    /// by a currently-active lease nor reserved for the server itself. Expired
    /// leases are reclaimed so the pool can be reused over time.
    private func nextAvailableAddress(at currentTime: Date) -> IPv4Address? {
        let activeAddresses = Set(
            leasesByIdentity.values
                .filter { isReserved($0, at: currentTime) }
                .map(\.assignedAddress.rawValue)
        )

        var candidate = config.poolStart
        while candidate <= config.poolEnd {
            if candidate != config.serverAddress,
               !activeAddresses.contains(candidate.rawValue),
               !isQuarantined(candidate, at: currentTime) {
                return candidate
            }
            // Guard against wraparound at 255.255.255.255.
            guard candidate.rawValue < UInt32.max else { break }
            candidate = candidate.advanced(by: 1)
        }
        return nil
    }

    private func isAvailable(_ address: IPv4Address, at currentTime: Date) -> Bool {
        guard address >= config.poolStart,
              address <= config.poolEnd,
              address != config.serverAddress,
              !isQuarantined(address, at: currentTime) else {
            return false
        }
        return !leasesByIdentity.values.contains {
            $0.assignedAddress == address && isReserved($0, at: currentTime)
        }
    }

    private func expirationDate(for state: DHCPLease.State, at currentTime: Date) -> Date {
        let duration = state == .offered
            ? min(offerHoldDurationSeconds, config.leaseDurationSeconds)
            : config.leaseDurationSeconds
        return currentTime.addingTimeInterval(duration)
    }

    private func isQuarantined(_ address: IPv4Address, at currentTime: Date) -> Bool {
        guard let quarantineUntil = quarantineUntilByAddress[address.rawValue] else {
            return false
        }
        return quarantineUntil > currentTime
    }

    public var leases: [DHCPLease] {
        leasesByIdentity.values.sorted { $0.assignedAddress < $1.assignedAddress }
    }

    private func leaseEntry(
        macAddress: String,
        clientIdentifier: String?
    ) -> (key: String, lease: DHCPLease)? {
        let normalizedMac = macAddress.uppercased()
        let normalizedClientIdentifier = Self.normalizedClientIdentifier(clientIdentifier)
        let preferredKey = Self.identityKey(
            macAddress: normalizedMac,
            clientIdentifier: normalizedClientIdentifier
        )
        if let lease = leasesByIdentity[preferredKey] {
            return (preferredKey, lease)
        }

        // Only fall back to a legacy MAC-keyed entry. Client-ID-backed leases
        // never live under this key, so an incorrect Option 61 cannot release
        // or decline another logical client's lease.
        let legacyKey = Self.identityKey(macAddress: normalizedMac, clientIdentifier: nil)
        guard preferredKey != legacyKey,
              let legacyLease = leasesByIdentity[legacyKey],
              legacyLease.clientIdentifier == nil else {
            return nil
        }
        return (legacyKey, legacyLease)
    }

    private static func identityKey(macAddress: String, clientIdentifier: String?) -> String {
        if let clientIdentifier = normalizedClientIdentifier(clientIdentifier) {
            return "CLIENT-ID:\(clientIdentifier)"
        }
        return "MAC:\(macAddress.uppercased())"
    }

    private static func normalizedClientIdentifier(_ clientIdentifier: String?) -> String? {
        guard let value = clientIdentifier?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .uppercased(),
            !value.isEmpty else {
            return nil
        }
        return value
    }
}

private extension DHCPLease {
    func updating(assignedAt: Date? = nil, expiresAt: Date? = nil, clientIdentifier: String? = nil,
                  acknowledgedByMAC: Bool? = nil) -> DHCPLease {
        DHCPLease(
            clientMacAddress: clientMacAddress, assignedAddress: assignedAddress,
            assignedAt: assignedAt ?? self.assignedAt, expiresAt: expiresAt ?? self.expiresAt,
            state: state, hostName: hostName, vendorClassIdentifier: vendorClassIdentifier,
            clientIdentifier: clientIdentifier ?? self.clientIdentifier, bmcHint: bmcHint,
            acknowledgedByMAC: acknowledgedByMAC ?? self.acknowledgedByMAC
        )
    }
}
