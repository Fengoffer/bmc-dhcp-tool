import DHCPToolShared
import Foundation

public final class PassivePacketWatcher: @unchecked Sendable {
    public typealias PacketLineStream = @Sendable (String) -> AsyncStream<String>

    private let lineStream: PacketLineStream
    private let parser: PassivePacketParser

    public init(
        lineStream: @escaping PacketLineStream = PassivePacketWatcher.defaultLineStream,
        parser: PassivePacketParser = PassivePacketParser()
    ) {
        self.lineStream = lineStream
        self.parser = parser
    }

    public func stream(interfaceId: String, localAddress: IPv4Address?) -> AsyncStream<DiscoveryResult> {
        AsyncStream { continuation in
            let task = Task {
                for await line in lineStream(interfaceId) {
                    if Task.isCancelled { break }
                    if let result = parser.parse(line: line, interfaceId: interfaceId, localAddress: localAddress) {
                        continuation.yield(result)
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    public static let defaultLineStream: PacketLineStream = { interfaceId in
        AsyncStream { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/sbin/tcpdump")
            process.arguments = ["-l", "-n", "-i", interfaceId, "arp or ip"]

            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = Pipe()

            do {
                try process.run()
            } catch {
                continuation.finish()
                return
            }

            let readabilityHandler: @Sendable (FileHandle) -> Void = { handle in
                let data = handle.availableData
                guard !data.isEmpty else {
                    continuation.finish()
                    return
                }
                let text = String(data: data, encoding: .utf8) ?? ""
                for line in text.split(whereSeparator: \.isNewline) {
                    continuation.yield(String(line))
                }
            }

            pipe.fileHandleForReading.readabilityHandler = readabilityHandler
            continuation.onTermination = { _ in
                pipe.fileHandleForReading.readabilityHandler = nil
                if process.isRunning {
                    process.terminate()
                }
            }
        }
    }
}
