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
            process.arguments = PassivePacketWatcher.captureArguments(interfaceId: interfaceId)

            let pipe = Pipe()
            let errorPipe = Pipe()
            process.standardOutput = pipe
            process.standardError = errorPipe

            do {
                try process.run()
            } catch {
                continuation.finish()
                return
            }

            // Buffer partial output so a tcpdump line split across two reads is
            // reassembled instead of being dropped as two unparseable fragments.
            let buffer = LineBuffer()

            let readabilityHandler: @Sendable (FileHandle) -> Void = { handle in
                let data = handle.availableData
                guard !data.isEmpty else {
                    // EOF: flush any trailing complete line, then finish.
                    if let trimmed = buffer.flush() {
                        continuation.yield(trimmed)
                    }
                    continuation.finish()
                    return
                }
                let text = String(data: data, encoding: .utf8) ?? ""
                for line in buffer.append(text) {
                    continuation.yield(line)
                }
            }

            pipe.fileHandleForReading.readabilityHandler = readabilityHandler
            // Drain stderr so a full stderr buffer can't stall tcpdump's stdout.
            errorPipe.fileHandleForReading.readabilityHandler = { handle in
                _ = handle.availableData
            }
            continuation.onTermination = { _ in
                pipe.fileHandleForReading.readabilityHandler = nil
                errorPipe.fileHandleForReading.readabilityHandler = nil
                if process.isRunning {
                    process.terminate()
                }
            }
        }
    }

    public static func captureArguments(interfaceId: String) -> [String] {
        [
            "-l",
            "-n",
            "-e",
            "-i",
            interfaceId,
            "arp or udp port 623 or tcp port 80 or tcp port 443"
        ]
    }
}

/// Thread-safe accumulator that reassembles newline-delimited lines from
/// chunked reads, returning only complete lines and holding the trailing
/// partial line until more data arrives.
private final class LineBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var pending = ""

    /// Appends a chunk and returns any newly-completed, non-empty lines.
    func append(_ text: String) -> [String] {
        lock.lock()
        pending += text
        var segments = pending.components(separatedBy: "\n")
        pending = segments.removeLast()
        lock.unlock()
        return segments
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    /// Returns the trailing buffered line (if any) and clears the buffer.
    func flush() -> String? {
        lock.lock()
        let leftover = pending
        pending = ""
        lock.unlock()
        let trimmed = leftover.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
