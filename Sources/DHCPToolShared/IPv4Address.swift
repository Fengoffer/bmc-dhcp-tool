import Foundation

public struct IPv4Address: Hashable, Codable, Comparable, CustomStringConvertible, Sendable {
    public let rawValue: UInt32

    public init(rawValue: UInt32) {
        self.rawValue = rawValue
    }

    public init(_ dottedDecimal: String) throws {
        let parts = dottedDecimal.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else {
            throw IPv4AddressError.invalidFormat(dottedDecimal)
        }

        var value: UInt32 = 0
        for part in parts {
            guard let byte = UInt8(part) else {
                throw IPv4AddressError.invalidFormat(dottedDecimal)
            }
            value = (value << 8) | UInt32(byte)
        }
        self.rawValue = value
    }

    public var description: String {
        let first = (rawValue >> 24) & 0xff
        let second = (rawValue >> 16) & 0xff
        let third = (rawValue >> 8) & 0xff
        let fourth = rawValue & 0xff
        return "\(first).\(second).\(third).\(fourth)"
    }

    public func networkAddress(mask: IPv4Address) -> IPv4Address {
        IPv4Address(rawValue: rawValue & mask.rawValue)
    }

    public func broadcastAddress(mask: IPv4Address) -> IPv4Address {
        IPv4Address(rawValue: (rawValue & mask.rawValue) | ~mask.rawValue)
    }

    public func isInSameSubnet(as other: IPv4Address, mask: IPv4Address) -> Bool {
        networkAddress(mask: mask) == other.networkAddress(mask: mask)
    }

    public func advanced(by offset: UInt32) -> IPv4Address {
        IPv4Address(rawValue: rawValue &+ offset)
    }

    public static func < (lhs: IPv4Address, rhs: IPv4Address) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

public enum IPv4AddressError: Error, Equatable, LocalizedError, Sendable {
    case invalidFormat(String)

    public var errorDescription: String? {
        switch self {
        case .invalidFormat(let value):
            return "无效的 IPv4 地址：\(value)"
        }
    }
}

