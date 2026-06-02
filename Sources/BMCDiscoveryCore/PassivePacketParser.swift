import DHCPToolShared
import Foundation

public struct PassivePacketParser: Sendable {
    public init() {}

    public func parse(line: String, interfaceId: String, localAddress: IPv4Address? = nil) -> DiscoveryResult? {
        if let arpAddress = parseARP(line: line), shouldAccept(arpAddress, localAddress: localAddress) {
            return DiscoveryResult(
                ipAddress: arpAddress,
                macAddress: nil,
                source: .passiveARP,
                confidence: .high,
                lastSeenAt: Date(),
                notes: "底层监听 ARP：\(interfaceId)"
            )
        }

        if let sourceAddress = parseIPSource(line: line), shouldAccept(sourceAddress, localAddress: localAddress) {
            return DiscoveryResult(
                ipAddress: sourceAddress,
                macAddress: nil,
                source: .passiveTraffic,
                confidence: .medium,
                lastSeenAt: Date(),
                notes: "底层监听 IPv4：\(interfaceId)"
            )
        }

        return nil
    }

    private func parseARP(line: String) -> IPv4Address? {
        guard line.contains("ARP,") else { return nil }
        let pattern = #" tell ([0-9]+(?:\.[0-9]+){3})"#
        return firstAddress(matching: pattern, in: line)
    }

    private func parseIPSource(line: String) -> IPv4Address? {
        guard line.contains(" IP ") else { return nil }
        let pattern = #" IP ([0-9]+(?:\.[0-9]+){3})(?:\.[0-9]+)? >"#
        return firstAddress(matching: pattern, in: line)
    }

    private func firstAddress(matching pattern: String, in line: String) -> IPv4Address? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
              match.numberOfRanges >= 2,
              let range = Range(match.range(at: 1), in: line) else {
            return nil
        }
        return try? IPv4Address(String(line[range]))
    }

    private func shouldAccept(_ address: IPv4Address, localAddress: IPv4Address?) -> Bool {
        guard address.rawValue != 0,
              address.description != "255.255.255.255",
              address != localAddress else {
            return false
        }
        return true
    }
}
