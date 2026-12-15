import DHCPToolShared
import Foundation

public final class PassiveARPWatcher: @unchecked Sendable {
    public typealias SnapshotReader = @Sendable (String) async -> String

    private let snapshotReader: SnapshotReader

    public init(snapshotReader: @escaping SnapshotReader = PassiveARPWatcher.defaultSnapshotReader) {
        self.snapshotReader = snapshotReader
    }

    public func snapshot(interfaceId: String) async -> [DiscoveryResult] {
        let output = await snapshotReader(interfaceId)
        return output
            .split(whereSeparator: \.isNewline)
            .compactMap { parse(line: String($0), interfaceId: interfaceId) }
            .sorted { $0.ipAddress < $1.ipAddress }
    }

    private func parse(line: String, interfaceId: String) -> DiscoveryResult? {
        guard line.contains(" on \(interfaceId) "),
              !line.contains("(incomplete)") else {
            return nil
        }

        let escapedInterfaceId = NSRegularExpression.escapedPattern(for: interfaceId)
        let pattern = #"^\? \(([0-9.]+)\) at ([0-9a-fA-F]{1,2}(?::[0-9a-fA-F]{1,2}){5}) on \#(escapedInterfaceId) ifscope"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
              match.numberOfRanges == 3,
              let ipRange = Range(match.range(at: 1), in: line),
              let macRange = Range(match.range(at: 2), in: line),
              let address = try? IPv4Address(String(line[ipRange])) else {
            return nil
        }

        let macAddress = String(line[macRange])
            .split(separator: ":")
            .map { part in
                part.count == 1 ? "0\(part.uppercased())" : part.uppercased()
            }
            .joined(separator: ":")

        return DiscoveryResult(
            ipAddress: address,
            macAddress: macAddress,
            source: .passiveARP,
            confidence: .high,
            lastSeenAt: Date(),
            notes: "ARP 缓存：\(interfaceId)"
        )
    }

    public static let defaultSnapshotReader: SnapshotReader = { _ in
        await Task.detached(priority: .utility) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/sbin/arp")
            process.arguments = ["-an"]

            let pipe = Pipe()
            let errorPipe = Pipe()
            process.standardOutput = pipe
            process.standardError = errorPipe

            do {
                try process.run()
                // Read the pipe to completion BEFORE waiting for exit. On a
                // large/flat network `arp -an` can emit more than the ~64KB pipe
                // buffer; calling waitUntilExit() first would deadlock because
                // arp blocks writing while we block waiting. Draining stderr too
                // for the same reason.
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                _ = errorPipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                return String(data: data, encoding: .utf8) ?? ""
            } catch {
                return ""
            }
        }.value
    }
}
