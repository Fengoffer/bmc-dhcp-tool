import Foundation

public struct DiscoveryResultStore: Sendable {
    private var resultsByIP: [String: DiscoveryResult] = [:]

    public init() {}

    public mutating func upsert(_ result: DiscoveryResult) {
        let key = result.ipAddress.description
        guard let existing = resultsByIP[key] else {
            resultsByIP[key] = result
            return
        }

        if let existingMac = existing.macAddress,
           let incomingMac = result.macAddress,
           existingMac.caseInsensitiveCompare(incomingMac) != .orderedSame {
            if result.lastSeenAt >= existing.lastSeenAt {
                resultsByIP[key] = result
            }
            return
        }

        // Decide which record's source/confidence/notes wins, then union the
        // complementary fields so a higher-confidence TCP result (which carries
        // a serviceHint but no MAC) and an ARP result (which carries a MAC but
        // no serviceHint) don't clobber each other for the same IP.
        let incomingWins = result.confidence > existing.confidence
            || (result.confidence == existing.confidence && result.lastSeenAt >= existing.lastSeenAt)
        let primary = incomingWins ? result : existing
        let secondary = incomingWins ? existing : result

        resultsByIP[key] = DiscoveryResult(
            ipAddress: primary.ipAddress,
            macAddress: primary.macAddress ?? secondary.macAddress,
            source: primary.source,
            confidence: primary.confidence,
            lastSeenAt: max(primary.lastSeenAt, secondary.lastSeenAt),
            notes: primary.notes,
            serviceHint: primary.serviceHint ?? secondary.serviceHint
        )
    }

    public var results: [DiscoveryResult] {
        resultsByIP.values.sorted {
            if $0.confidence != $1.confidence {
                return $0.confidence > $1.confidence
            }
            return $0.ipAddress < $1.ipAddress
        }
    }
}
