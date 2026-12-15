import Foundation
import DHCPToolShared

public enum DHCPMessageType: UInt8, Codable, Sendable {
    case discover = 1
    case offer = 2
    case request = 3
    case decline = 4
    case ack = 5
    case nak = 6
    case release = 7
    case inform = 8
}

public enum DHCPOptionCode: UInt8, Sendable {
    case subnetMask = 1
    case router = 3
    case domainNameServer = 6
    case hostName = 12
    case requestedIPAddress = 50
    case leaseTime = 51
    case messageType = 53
    case serverIdentifier = 54
    case parameterRequestList = 55
    case renewalTime = 58
    case rebindingTime = 59
    case vendorClassIdentifier = 60
    case clientIdentifier = 61
    case end = 255
}

public enum DHCPPacketError: Error, Equatable, Sendable {
    case packetTooShort
    case missingMagicCookie
    case missingMessageType
    case invalidOperation
    case unsupportedHardwareType
    case invalidHardwareLength
}

public struct DHCPPacket: Equatable, Sendable {
    public let op: UInt8
    public let transactionId: UInt32
    public let flags: UInt16
    public let clientHardwareAddress: [UInt8]
    public let clientIPAddress: IPv4Address
    public let yourIPAddress: IPv4Address
    public let serverIPAddress: IPv4Address
    public let options: [UInt8: [UInt8]]

    public init(
        op: UInt8,
        transactionId: UInt32,
        flags: UInt16 = 0,
        clientHardwareAddress: [UInt8],
        clientIPAddress: IPv4Address = IPv4Address(rawValue: 0),
        yourIPAddress: IPv4Address,
        serverIPAddress: IPv4Address,
        options: [UInt8: [UInt8]]
    ) {
        self.op = op
        self.transactionId = transactionId
        self.flags = flags
        self.clientHardwareAddress = clientHardwareAddress
        self.clientIPAddress = clientIPAddress
        self.yourIPAddress = yourIPAddress
        self.serverIPAddress = serverIPAddress
        self.options = options
    }

    public var clientMacAddress: String {
        clientHardwareAddress.prefix(6).map { String(format: "%02X", $0) }.joined(separator: ":")
    }

    public var messageType: DHCPMessageType? {
        guard let value = options[DHCPOptionCode.messageType.rawValue]?.first else { return nil }
        return DHCPMessageType(rawValue: value)
    }

    public var requestsBroadcastReply: Bool {
        flags & 0x8000 != 0
    }

    public var requestedIPAddress: IPv4Address? {
        guard let value = options[DHCPOptionCode.requestedIPAddress.rawValue],
              value.count == 4 else {
            return nil
        }
        let rawValue = UInt32(value[0]) << 24 | UInt32(value[1]) << 16 | UInt32(value[2]) << 8 | UInt32(value[3])
        return IPv4Address(rawValue: rawValue)
    }

    public var serverIdentifier: IPv4Address? {
        guard let value = options[DHCPOptionCode.serverIdentifier.rawValue],
              value.count == 4 else {
            return nil
        }
        let rawValue = UInt32(value[0]) << 24 | UInt32(value[1]) << 16 | UInt32(value[2]) << 8 | UInt32(value[3])
        return IPv4Address(rawValue: rawValue)
    }

    public var hostName: String? {
        asciiOption(DHCPOptionCode.hostName.rawValue)
    }

    public var vendorClassIdentifier: String? {
        asciiOption(DHCPOptionCode.vendorClassIdentifier.rawValue)
    }

    public var clientIdentifier: String? {
        guard let value = options[DHCPOptionCode.clientIdentifier.rawValue],
              !value.isEmpty else {
            return nil
        }
        return value.map { String(format: "%02X", $0) }.joined(separator: ":")
    }

    /// RFC 2131 identity: Option 61 is authoritative when present; chaddr is
    /// only the fallback. Prefixes prevent an identifier string from colliding
    /// with a textual MAC address.
    public var clientIdentityKey: String {
        if let clientIdentifier {
            return "CLIENT-ID:\(clientIdentifier.uppercased())"
        }
        return "MAC:\(clientMacAddress.uppercased())"
    }

    public static func decode(_ bytes: [UInt8]) throws -> DHCPPacket {
        guard bytes.count >= 240 else { throw DHCPPacketError.packetTooShort }
        guard Array(bytes[236...239]) == [99, 130, 83, 99] else { throw DHCPPacketError.missingMagicCookie }
        guard bytes[0] == 1 else { throw DHCPPacketError.invalidOperation }
        guard bytes[1] == 1 else { throw DHCPPacketError.unsupportedHardwareType }
        guard bytes[2] == 6 else { throw DHCPPacketError.invalidHardwareLength }

        let transactionId = UInt32(bytes[4]) << 24 | UInt32(bytes[5]) << 16 | UInt32(bytes[6]) << 8 | UInt32(bytes[7])
        let flags = UInt16(bytes[10]) << 8 | UInt16(bytes[11])
        let clientIPAddress = readIPv4(bytes, offset: 12)
        let yourIPAddress = readIPv4(bytes, offset: 16)
        let serverIPAddress = readIPv4(bytes, offset: 20)
        let clientHardwareAddress = Array(bytes[28..<34])
        var options: [UInt8: [UInt8]] = [:]

        var index = 240
        while index < bytes.count {
            let code = bytes[index]
            index += 1
            if code == DHCPOptionCode.end.rawValue { break }
            if code == 0 { continue }
            guard index < bytes.count else { break }
            let length = Int(bytes[index])
            index += 1
            guard index + length <= bytes.count else { break }
            options[code] = Array(bytes[index..<(index + length)])
            index += length
        }

        guard options[DHCPOptionCode.messageType.rawValue] != nil else {
            throw DHCPPacketError.missingMessageType
        }

        return DHCPPacket(
            op: bytes[0],
            transactionId: transactionId,
            flags: flags,
            clientHardwareAddress: clientHardwareAddress,
            clientIPAddress: clientIPAddress,
            yourIPAddress: yourIPAddress,
            serverIPAddress: serverIPAddress,
            options: options
        )
    }

    public static func reply(
        transactionId: UInt32,
        clientHardwareAddress: [UInt8],
        yourIPAddress: IPv4Address,
        serverIPAddress: IPv4Address,
        subnetMask: IPv4Address,
        leaseSeconds: UInt32,
        messageType: DHCPMessageType,
        flags: UInt16 = 0,
        router: IPv4Address? = nil,
        dnsServers: [IPv4Address] = [],
        clientIdentifier: [UInt8]? = nil
    ) -> DHCPPacket {
        var options: [UInt8: [UInt8]] = [:]
        options[DHCPOptionCode.messageType.rawValue] = [messageType.rawValue]
        options[DHCPOptionCode.subnetMask.rawValue] = subnetMask.bytes
        options[DHCPOptionCode.serverIdentifier.rawValue] = serverIPAddress.bytes
        options[DHCPOptionCode.leaseTime.rawValue] = leaseSeconds.bigEndianBytes
        if leaseSeconds > 0 {
            options[DHCPOptionCode.renewalTime.rawValue] = max(1, leaseSeconds / 2).bigEndianBytes
            options[DHCPOptionCode.rebindingTime.rawValue] = max(1, leaseSeconds * 7 / 8).bigEndianBytes
        }
        if let router {
            options[DHCPOptionCode.router.rawValue] = router.bytes
        }
        if !dnsServers.isEmpty {
            options[DHCPOptionCode.domainNameServer.rawValue] = dnsServers.flatMap(\.bytes)
        }
        if let clientIdentifier, !clientIdentifier.isEmpty {
            options[DHCPOptionCode.clientIdentifier.rawValue] = clientIdentifier
        }
        return DHCPPacket(
            op: 2,
            transactionId: transactionId,
            flags: flags,
            clientHardwareAddress: clientHardwareAddress,
            yourIPAddress: yourIPAddress,
            serverIPAddress: serverIPAddress,
            options: options
        )
    }

    public func encode() -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 240)
        bytes[0] = op
        bytes[1] = 1
        // Hardware address length: reflect the actual address (Ethernet = 6),
        // clamped to the BOOTP chaddr field width.
        bytes[2] = UInt8(min(clientHardwareAddress.count, 16))
        bytes[4] = UInt8((transactionId >> 24) & 0xff)
        bytes[5] = UInt8((transactionId >> 16) & 0xff)
        bytes[6] = UInt8((transactionId >> 8) & 0xff)
        bytes[7] = UInt8(transactionId & 0xff)
        bytes[10] = UInt8((flags >> 8) & 0xff)
        bytes[11] = UInt8(flags & 0xff)
        writeIPv4(clientIPAddress, into: &bytes, offset: 12)
        writeIPv4(yourIPAddress, into: &bytes, offset: 16)
        writeIPv4(serverIPAddress, into: &bytes, offset: 20)
        for (offset, byte) in clientHardwareAddress.prefix(16).enumerated() {
            bytes[28 + offset] = byte
        }
        bytes[236] = 99
        bytes[237] = 130
        bytes[238] = 83
        bytes[239] = 99

        for code in options.keys.sorted() {
            guard let value = options[code] else { continue }
            bytes.append(code)
            bytes.append(UInt8(value.count))
            bytes.append(contentsOf: value)
        }
        bytes.append(DHCPOptionCode.end.rawValue)

        // Many DHCP/BOOTP clients reject datagrams shorter than the legacy
        // 300-byte minimum (236-byte BOOTP header + 64-byte options area). Pad
        // with zero bytes after the End option so real clients accept the reply.
        if bytes.count < 300 {
            bytes.append(contentsOf: [UInt8](repeating: 0, count: 300 - bytes.count))
        }
        return bytes
    }

    private static func readIPv4(_ bytes: [UInt8], offset: Int) -> IPv4Address {
        let rawValue = UInt32(bytes[offset]) << 24
            | UInt32(bytes[offset + 1]) << 16
            | UInt32(bytes[offset + 2]) << 8
            | UInt32(bytes[offset + 3])
        return IPv4Address(rawValue: rawValue)
    }

    private func writeIPv4(_ address: IPv4Address, into bytes: inout [UInt8], offset: Int) {
        bytes[offset] = UInt8((address.rawValue >> 24) & 0xff)
        bytes[offset + 1] = UInt8((address.rawValue >> 16) & 0xff)
        bytes[offset + 2] = UInt8((address.rawValue >> 8) & 0xff)
        bytes[offset + 3] = UInt8(address.rawValue & 0xff)
    }

    private func asciiOption(_ code: UInt8) -> String? {
        guard let value = options[code], !value.isEmpty else {
            return nil
        }
        let decoded = String(decoding: value, as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return decoded.isEmpty ? nil : decoded
    }
}

extension IPv4Address {
    fileprivate var bytes: [UInt8] {
        [
            UInt8((rawValue >> 24) & 0xff),
            UInt8((rawValue >> 16) & 0xff),
            UInt8((rawValue >> 8) & 0xff),
            UInt8(rawValue & 0xff)
        ]
    }
}

extension UInt32 {
    fileprivate var bigEndianBytes: [UInt8] {
        [
            UInt8((self >> 24) & 0xff),
            UInt8((self >> 16) & 0xff),
            UInt8((self >> 8) & 0xff),
            UInt8(self & 0xff)
        ]
    }
}
