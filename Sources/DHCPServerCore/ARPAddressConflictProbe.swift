import Darwin
import DHCPToolShared
import Foundation

public enum DHCPAddressStatus: Equatable, Sendable {
    case available
    case respondingClient
    case occupied
    /// A stale match alone never proves that a previous client is online.
    case cachedClient
    case unverifiedNeighbor
}

public protocol DHCPAddressConflictProbing: Sendable {
    func isAddressInUse(_ address: IPv4Address, on interfaceId: String) async throws -> Bool
    func status(of address: IPv4Address, on interfaceId: String, clientMAC: String) async throws -> DHCPAddressStatus
}

public extension DHCPAddressConflictProbing {
    func status(of address: IPv4Address, on interfaceId: String, clientMAC: String) async throws -> DHCPAddressStatus {
        try await isAddressInUse(address, on: interfaceId) ? .occupied : .available
    }
}

extension DHCPAddressConflictProbing {
    /// A system lookup can outlive cancellation. Deliver just one result and
    /// let the receive loop move on even if the underlying lookup is stuck.
    func checkedStatus(of address: IPv4Address, on interfaceId: String, clientMAC: String) async throws -> DHCPAddressStatus {
        try Task.checkCancellation()
        let (stream, result) = AsyncThrowingStream<DHCPAddressStatus, Error>.makeStream()
        let lookup = Task {
            do {
                try Task.checkCancellation()
                let value = try await status(of: address, on: interfaceId, clientMAC: clientMAC)
                result.yield(value)
                result.finish()
            } catch { result.finish(throwing: error) }
        }
        let timeout = Task {
            try await Task.sleep(nanoseconds: 2_000_000_000)
            result.finish(throwing: DHCPAddressConflictProbeError.timedOut)
        }
        defer {
            lookup.cancel()
            timeout.cancel()
            result.finish()
        }
        var iterator = stream.makeAsyncIterator()
        guard let status = try await iterator.next() else { throw CancellationError() }
        try Task.checkCancellation()
        return status
    }
}

public enum DHCPAddressConflictProbeError: Error, Equatable, LocalizedError, Sendable {
    case timedOut
    case missingInterface
    case interfaceUnavailable(String)
    case socketCreationFailed(Int32)
    case interfaceBindingFailed(String, Int32)
    case probeSendFailed(Int32)
    case neighborTableCommandFailed(Int32)
    case neighborEntryRemovalFailed(String, String, Int32)

    // A cable can be up before the interface route and ARP table settle.
    var canRetryAfterLinkChange: Bool {
        switch self {
        case .timedOut, .neighborTableCommandFailed:
            return true
        case .probeSendFailed(let code):
            return [ENETDOWN, ENETUNREACH, EHOSTUNREACH, EADDRNOTAVAIL, EAGAIN, ENOBUFS, EINTR, ETIMEDOUT].contains(code)
        default:
            return false
        }
    }

    public var errorDescription: String? {
        switch self {
        case .timedOut:
            return "ARP 探测超时，未确认地址是否可用"
        case .missingInterface:
            return "冲突探测缺少网卡标识"
        case .interfaceUnavailable(let interfaceId):
            return "冲突探测无法解析网卡 \(interfaceId)"
        case .socketCreationFailed(let code):
            return "冲突探测无法创建 UDP socket（errno \(code)）"
        case .interfaceBindingFailed(let interfaceId, let code):
            return "冲突探测无法绑定网卡 \(interfaceId)（errno \(code)）"
        case .probeSendFailed(let code):
            return "冲突探测发包失败（errno \(code)）"
        case .neighborTableCommandFailed(let status):
            return "冲突探测读取 ARP 表失败（退出码 \(status)）"
        case .neighborEntryRemovalFailed(let address, let interfaceId, let status):
            return "冲突探测无法刷新网卡 \(interfaceId) 上 \(address) 的 ARP 缓存（退出码 \(status)）"
        }
    }
}

public struct NoopDHCPAddressConflictProbe: DHCPAddressConflictProbing {
    public init() {}

    public func isAddressInUse(_ address: IPv4Address, on interfaceId: String) async throws -> Bool {
        false
    }
}

/// Performs a low-latency duplicate-address check without raw-packet injection.
/// A small UDP datagram pinned with IP_BOUND_IF makes the kernel issue ARP; the
/// selected interface's neighbor entry is then checked before DHCP replies.
public final class ARPAddressConflictProbe: DHCPAddressConflictProbing, @unchecked Sendable {
    public typealias NeighborTableReader = @Sendable (IPv4Address) async throws -> String
    public typealias NeighborEntryRemover = @Sendable (IPv4Address, String) async throws -> Void
    public typealias ProbeTrigger = @Sendable (IPv4Address, String) async throws -> Void
    public typealias Sleeper = @Sendable (UInt64) async throws -> Void

    private let attempts: Int
    private let settleDelayNanoseconds: UInt64
    private let neighborTableReader: NeighborTableReader
    private let neighborEntryRemover: NeighborEntryRemover
    private let probeTrigger: ProbeTrigger
    private let sleeper: Sleeper

    public init(
        attempts: Int = 2,
        settleDelayNanoseconds: UInt64 = 120_000_000,
        neighborTableReader: @escaping NeighborTableReader = ARPAddressConflictProbe.defaultNeighborTableReader,
        probeTrigger: @escaping ProbeTrigger = ARPAddressConflictProbe.defaultProbeTrigger,
        sleeper: @escaping Sleeper = ARPAddressConflictProbe.defaultSleeper,
        neighborEntryRemover: @escaping NeighborEntryRemover = ARPAddressConflictProbe.defaultNeighborEntryRemover
    ) {
        self.attempts = max(1, attempts)
        self.settleDelayNanoseconds = settleDelayNanoseconds
        self.neighborTableReader = neighborTableReader
        self.neighborEntryRemover = neighborEntryRemover
        self.probeTrigger = probeTrigger
        self.sleeper = sleeper
    }

    public func isAddressInUse(_ address: IPv4Address, on interfaceId: String) async throws -> Bool {
        try await status(of: address, on: interfaceId, clientMAC: "") != .available
    }

    public func status(of address: IPv4Address, on interfaceId: String, clientMAC: String) async throws -> DHCPAddressStatus {
        guard !interfaceId.isEmpty else { throw DHCPAddressConflictProbeError.missingInterface }
        try Task.checkCancellation()
        let initial = try await neighborTableReader(address)
        try Task.checkCancellation()
        if let entry = Self.neighbor(in: initial, address: address, interfaceId: interfaceId) {
            // Administrative/static entries must never be deleted or used as proof of life.
            guard !entry.isPermanent else { return .occupied }
            do {
                try await neighborEntryRemover(address, interfaceId)
            } catch {
                try Task.checkCancellation()
                let remaining = try await neighborTableReader(address)
                if let cached = Self.neighbor(in: remaining, address: address, interfaceId: interfaceId) {
                    guard !cached.isPermanent else { return .occupied }
                    // The session can correlate a matching cache entry with a live
                    // DHCP packet from the acknowledged owner, never with ARP alone.
                    return cached.mac == Self.normalizedMAC(clientMAC) ? .cachedClient : .unverifiedNeighbor
                }
            }
        }

        for _ in 0..<attempts {
            try Task.checkCancellation()
            try await probeTrigger(address, interfaceId)
            try await sleeper(settleDelayNanoseconds)
            let snapshot = try await neighborTableReader(address)
            if let peer = Self.neighbor(in: snapshot, address: address, interfaceId: interfaceId) {
                guard !peer.isPermanent, peer.mac == Self.normalizedMAC(clientMAC) else { return .occupied }
                return .respondingClient
            }
        }
        return .available
    }

    public static func hasReachableNeighbor(_ output: String, address: IPv4Address, interfaceId: String) -> Bool {
        neighbor(in: output, address: address, interfaceId: interfaceId) != nil
    }

    private struct Neighbor {
        let mac: String
        let isPermanent: Bool
    }

    // Darwin arp can omit leading zeroes in MAC octets.
    private static func normalizedMAC(_ value: String) -> String? {
        let parts = value.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 6, parts.allSatisfy({ (1...2).contains($0.count) && $0.allSatisfy(\.isHexDigit) }) else {
            return nil
        }
        return parts.map { $0.count == 1 ? "0" + $0.uppercased() : $0.uppercased() }.joined(separator: ":")
    }

    private static func neighbor(in output: String, address: IPv4Address, interfaceId: String) -> Neighbor? {
        let target = "(\(address.description))"
        for line in output.split(whereSeparator: \.isNewline) where line.contains(target) {
            let fields = line.split(whereSeparator: \.isWhitespace)
            guard let i = fields.firstIndex(of: Substring(target)), fields.count > i + 4,
                  fields[i + 1] == "at", fields[i + 3] == "on", fields[i + 4] == interfaceId,
                  let mac = normalizedMAC(String(fields[i + 2])),
                  mac != "00:00:00:00:00:00", mac != "FF:FF:FF:FF:FF:FF" else { continue }
            let permanent = fields.contains { ["permanent", "static", "published", "proxy"].contains($0.lowercased()) }
            return Neighbor(mac: mac, isPermanent: permanent)
        }
        return nil
    }

    public static let defaultNeighborTableReader: NeighborTableReader = { _ in
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/arp")
        process.arguments = ["-an"]
        let result = try await runNeighborCommand(process)
        guard result.status == 0 else {
            throw DHCPAddressConflictProbeError.neighborTableCommandFailed(result.status)
        }
        return String(decoding: result.output, as: UTF8.self)
    }

    public static let defaultNeighborEntryRemover: NeighborEntryRemover = { address, interfaceId in
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/arp")
        process.arguments = ["-d", address.description, "ifscope", interfaceId]
        let result = try await runNeighborCommand(process)
        guard result.status == 0 else {
            throw DHCPAddressConflictProbeError.neighborEntryRemovalFailed(address.description, interfaceId, result.status)
        }
    }

    // The two-second deadline must also cancel the child process. Otherwise a
    // slow lookup can outlive its cable and keep a cooperative worker blocked.
    package static func runNeighborCommand(_ process: Process) async throws -> (output: Data, status: Int32) {
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        let launchLock = NSLock()
        let finished = DispatchGroup()
        return try await withTaskCancellationHandler {
            try launchLock.withLock {
                try Task.checkCancellation()
                finished.enter()
                process.terminationHandler = { _ in finished.leave() }
                do {
                    try process.run()
                } catch {
                    process.terminationHandler = nil
                    finished.leave()
                    throw error
                }
            }
            // Drain large tables while the child runs. Waiting on a different
            // thread's run loop can miss a rapid exit during cancellation.
            let output: Data = await withCheckedContinuation { continuation in
                let reader = DispatchQueue.global(qos: .utility)
                reader.async {
                    let data = pipe.fileHandleForReading.readDataToEndOfFile()
                    finished.notify(queue: reader) { continuation.resume(returning: data) }
                }
            }
            try Task.checkCancellation()
            return (output, process.terminationStatus)
        } onCancel: {
            launchLock.withLock {
                if process.isRunning { process.terminate() }
            }
        }
    }

    public static let defaultProbeTrigger: ProbeTrigger = { address, interfaceId in
        try await Task.detached(priority: .utility) {
            let interfaceIndex = if_nametoindex(interfaceId)
            guard interfaceIndex != 0 else {
                throw DHCPAddressConflictProbeError.interfaceUnavailable(interfaceId)
            }

            let socketFileDescriptor = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
            guard socketFileDescriptor >= 0 else {
                throw DHCPAddressConflictProbeError.socketCreationFailed(errno)
            }
            defer { Darwin.close(socketFileDescriptor) }

            var boundInterface = Int32(interfaceIndex)
            guard setsockopt(
                socketFileDescriptor,
                IPPROTO_IP,
                IP_BOUND_IF,
                &boundInterface,
                socklen_t(MemoryLayout<Int32>.size)
            ) == 0 else {
                throw DHCPAddressConflictProbeError.interfaceBindingFailed(interfaceId, errno)
            }

            var destination = sockaddr_in()
            destination.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            destination.sin_family = sa_family_t(AF_INET)
            destination.sin_port = in_port_t(623).bigEndian
            destination.sin_addr = in_addr(s_addr: address.rawValue.bigEndian)
            let asfPresencePing: [UInt8] = [
                0x06, 0x00, 0xFF, 0x06,
                0x00, 0x00, 0x11, 0xBE,
                0x80, 0x00, 0x00, 0x00
            ]

            let sentByteCount = withUnsafePointer(to: &destination) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                    asfPresencePing.withUnsafeBytes { bytes in
                        sendto(
                            socketFileDescriptor,
                            bytes.baseAddress,
                            bytes.count,
                            0,
                            sockaddrPointer,
                            socklen_t(MemoryLayout<sockaddr_in>.size)
                        )
                    }
                }
            }
            guard sentByteCount == asfPresencePing.count else {
                throw DHCPAddressConflictProbeError.probeSendFailed(errno)
            }
        }.value
    }

    public static let defaultSleeper: Sleeper = { nanoseconds in
        guard nanoseconds > 0 else { return }
        try await Task.sleep(nanoseconds: nanoseconds)
    }
}
