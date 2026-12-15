import DHCPToolShared
import Foundation

public struct PassivePacketParser: Sendable {
    public init() {}

    public func parse(line: String, interfaceId: String, localAddress: IPv4Address? = nil) -> DiscoveryResult? {
        if let arp = parseARP(line: line), shouldAccept(arp.address, localAddress: localAddress) {
            return DiscoveryResult(
                ipAddress: arp.address,
                macAddress: arp.macAddress,
                source: .passiveARP,
                confidence: .high,
                lastSeenAt: Date(),
                notes: "底层监听 ARP：\(interfaceId)"
            )
        }

        if let ip = parseIPSource(line: line), shouldAccept(ip.address, localAddress: localAddress) {
            let isUnverifiedUDP623 = ip.sourcePort == 623 && line.contains("UDP")
            return DiscoveryResult(
                ipAddress: ip.address,
                macAddress: nil,
                source: .passiveTraffic,
                confidence: .medium,
                lastSeenAt: Date(),
                notes: isUnverifiedUDP623
                    ? "监听到 UDP 623 流量（未校验 RMCP 载荷）：\(interfaceId)"
                    : "底层监听 IPv4：\(interfaceId)",
                serviceHint: nil
            )
        }

        return nil
    }

    private func parseARP(line: String) -> ARPObservation? {
        guard line.contains("ARP") else { return nil }

        let replyPattern = #"Reply\s+([0-9]+(?:\.[0-9]+){3})\s+is-at\s+([0-9a-fA-F]{1,2}(?::[0-9a-fA-F]{1,2}){5})"#
        let replyCaptures = captures(matching: replyPattern, in: line)
        if replyCaptures.count == 2,
           let address = try? IPv4Address(replyCaptures[0]) {
            return ARPObservation(address: address, macAddress: normalizeMac(replyCaptures[1]))
        }

        let requestPattern = #"tell\s+([0-9]+(?:\.[0-9]+){3})"#
        guard let address = firstAddress(matching: requestPattern, in: line) else {
            return nil
        }
        let ethernetSourcePattern = #"(?:^|\s)([0-9a-fA-F]{1,2}(?::[0-9a-fA-F]{1,2}){5})\s+>"#
        let macAddress = captures(matching: ethernetSourcePattern, in: line)
            .first
            .map(normalizeMac)
        return ARPObservation(address: address, macAddress: macAddress)
    }

    private func parseIPSource(line: String) -> IPObservation? {
        guard line.contains(" IP ") || line.contains("ethertype IPv4") else { return nil }
        let pattern = #"(?:\sIP\s|ethertype IPv4[^:]*:\s+)([0-9]+(?:\.[0-9]+){3})(?:\.([0-9]+))?\s+>"#
        let values = captures(matching: pattern, in: line)
        guard let first = values.first,
              let address = try? IPv4Address(first) else {
            return nil
        }
        return IPObservation(address: address, sourcePort: values.dropFirst().first.flatMap(Int.init))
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

    private func captures(matching pattern: String, in line: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
              match.numberOfRanges > 1 else {
            return []
        }
        return (1..<match.numberOfRanges).compactMap { index in
            guard let range = Range(match.range(at: index), in: line) else { return nil }
            return String(line[range])
        }
    }

    private func normalizeMac(_ value: String) -> String {
        value
            .split(separator: ":")
            .map { component in
                component.count == 1 ? "0\(component.uppercased())" : component.uppercased()
            }
            .joined(separator: ":")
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

private struct ARPObservation {
    let address: IPv4Address
    let macAddress: String?
}

private struct IPObservation {
    let address: IPv4Address
    let sourcePort: Int?
}
