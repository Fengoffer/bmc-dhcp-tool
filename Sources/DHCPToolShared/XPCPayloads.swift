import Foundation

public struct HelperStartRequest: Codable, Equatable, Sendable {
    public let config: DHCPConfig
    public let retainedLeases: [DHCPLease]
    public let requestID: UUID
    // Missing on older clients that expect unwrapped events.
    public let supportsScopedEvents: Bool?

    public init(
        config: DHCPConfig,
        retainedLeases: [DHCPLease] = [],
        requestID: UUID = UUID(),
        supportsScopedEvents: Bool = true
    ) {
        self.config = config
        self.retainedLeases = retainedLeases
        self.supportsScopedEvents = supportsScopedEvents
        self.requestID = requestID
    }
}

public struct HelperStopRequest: Codable, Equatable, Sendable {
    public let requestID: UUID?

    public init(requestID: UUID? = nil) {
        self.requestID = requestID
    }
}

public struct HelperCommandResponse: Codable, Equatable, Sendable {
    public let accepted: Bool
    public let message: String

    public init(accepted: Bool, message: String) {
        self.accepted = accepted
        self.message = message
    }
}

public enum HelperEvent: Codable, Equatable, Sendable {
    case statusChanged(ServiceStatus)
    case leaseAssigned(DHCPLease)
    case leaseReleased(DHCPLease)
    case leasesClearedOnDisconnect
    case logEvent(String)
}

public struct HelperServiceEvent: Codable, Equatable, Sendable {
    public let requestID: UUID
    public let event: HelperEvent

    public init(requestID: UUID, event: HelperEvent) {
        self.requestID = requestID
        self.event = event
    }
}

public enum XPCPayloadCodec {
    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    public static func encode<T: Encodable>(_ value: T) throws -> Data {
        try encoder.encode(value)
    }

    public static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        try decoder.decode(type, from: data)
    }
}
