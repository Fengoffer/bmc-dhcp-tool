import Foundation

public struct HelperStartRequest: Codable, Equatable, Sendable {
    public let config: DHCPConfig

    public init(config: DHCPConfig) {
        self.config = config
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
    case logEvent(String)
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
