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

        if result.confidence > existing.confidence {
            resultsByIP[key] = result
            return
        }

        if result.confidence == existing.confidence, result.lastSeenAt >= existing.lastSeenAt {
            resultsByIP[key] = result
        }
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
