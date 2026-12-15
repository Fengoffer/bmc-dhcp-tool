import Darwin
import Foundation
import DHCPToolShared

public enum DHCPUdpTransportError: Error, LocalizedError {
    case socketCreationFailed
    case bindFailed
    case interfaceIndexMissing(String)
    case interfaceBindingFailed(String)
    case interfaceReceiveFilterFailed(String)
    case receiveFailed(String)
    case sendFailed(String)

    public var errorDescription: String? {
        switch self {
        case .socketCreationFailed:
            return "无法创建 DHCP socket"
        case .bindFailed:
            return "无法绑定 DHCP 端口，请确认管理员权限"
        case .interfaceIndexMissing(let interfaceId):
            return "无法找到网卡索引：\(interfaceId)"
        case .interfaceBindingFailed(let interfaceId):
            return "无法将 DHCP socket 绑定到网卡：\(interfaceId)"
        case .interfaceReceiveFilterFailed(let interfaceId):
            return "无法启用网卡接收过滤：\(interfaceId)"
        case .receiveFailed(let message):
            return "接收 DHCP 数据失败：\(message)"
        case .sendFailed(let message):
            return "发送 DHCP 响应失败：\(message)"
        }
    }
}

public final class DHCPUdpTransport: DHCPTransport {
    private var socketFileDescriptor: Int32 = -1
    /// Index of the interface the service is bound to. Inbound packets that
    /// arrived on any other interface are dropped (see `receive`).
    private var boundInterfaceIndex: UInt32 = 0
    private var boundInterfaceId = ""
    private let recvIfDebugEnabled = ProcessInfo.processInfo.environment["DHCP_TOOL_RECVIF_DEBUG"] == "1"

    // `IP_RECVIF` is defined in <netinet/in.h> but not surfaced by the Swift
    // Darwin overlay; the value is part of the stable Darwin ABI.
    private static let ipRecvIfOption: Int32 = 20

    public init() {}

    deinit {
        close()
    }

    public func open(interfaceId: String) throws {
        close()
        socketFileDescriptor = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard socketFileDescriptor >= 0 else { throw DHCPUdpTransportError.socketCreationFailed }

        do {
            try configureOpenSocket(interfaceId: interfaceId)
        } catch {
            close()
            throw error
        }
    }

    private func configureOpenSocket(interfaceId: String) throws {

        var yes: Int32 = 1
        setsockopt(socketFileDescriptor, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(socketFileDescriptor, SOL_SOCKET, SO_BROADCAST, &yes, socklen_t(MemoryLayout<Int32>.size))

        let interfaceIndex = if_nametoindex(interfaceId)
        guard interfaceIndex != 0 else { throw DHCPUdpTransportError.interfaceIndexMissing(interfaceId) }
        boundInterfaceIndex = interfaceIndex
        boundInterfaceId = interfaceId
        var boundInterface = Int32(interfaceIndex)
        guard setsockopt(socketFileDescriptor, IPPROTO_IP, IP_BOUND_IF, &boundInterface, socklen_t(MemoryLayout<Int32>.size)) == 0 else {
            throw DHCPUdpTransportError.interfaceBindingFailed(interfaceId)
        }

        // Ask the kernel to attach the receiving interface to each datagram so
        // we can drop DHCP broadcasts that arrived on other interfaces (e.g.
        // Wi-Fi). Binding to 0.0.0.0 is required to receive broadcasts, so
        // IP_BOUND_IF alone does not isolate inbound traffic.
        var recvIf: Int32 = 1
        guard setsockopt(socketFileDescriptor, IPPROTO_IP, Self.ipRecvIfOption, &recvIf, socklen_t(MemoryLayout<Int32>.size)) == 0 else {
            throw DHCPUdpTransportError.interfaceReceiveFilterFailed(interfaceId)
        }

        // The receiver also handles adapters that do not supply timestamps.
        setsockopt(socketFileDescriptor, SOL_SOCKET, SO_TIMESTAMP, &yes, socklen_t(MemoryLayout<Int32>.size))

        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(67).bigEndian
        address.sin_addr = in_addr(s_addr: INADDR_ANY.bigEndian)

        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                bind(socketFileDescriptor, sockaddrPointer, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard result == 0 else { throw DHCPUdpTransportError.bindFailed }
    }

    public func receive() async throws -> [UInt8]? {
        try await receiveDatagram()?.bytes
    }

    public func receiveDatagram() async throws -> (bytes: [UInt8], receivedAt: Date?)? {
        try await Task.detached { [socketFileDescriptor, boundInterfaceIndex, boundInterfaceId, recvIfDebugEnabled] in
            while true {
                var buffer = [UInt8](repeating: 0, count: 1500)
                // Space for both IP_RECVIF and SCM_TIMESTAMP.
                var controlBuffer = [UInt8](repeating: 0, count: 256)
                var sourceAddress = sockaddr_in()

                let received: (count: Int, arrivalInterface: UInt32?, receivedAt: Date?, errorNumber: Int32) = buffer.withUnsafeMutableBytes { rawBuffer in
                    controlBuffer.withUnsafeMutableBytes { rawControl in
                        withUnsafeMutablePointer(to: &sourceAddress) { srcPointer in
                            var iov = iovec(
                                iov_base: rawBuffer.baseAddress,
                                iov_len: rawBuffer.count
                            )
                            return withUnsafeMutablePointer(to: &iov) { iovPointer in
                                var message = msghdr()
                                message.msg_name = UnsafeMutableRawPointer(srcPointer)
                                message.msg_namelen = socklen_t(MemoryLayout<sockaddr_in>.size)
                                message.msg_iov = iovPointer
                                message.msg_iovlen = 1
                                message.msg_control = rawControl.baseAddress
                                message.msg_controllen = socklen_t(rawControl.count)
                                message.msg_flags = 0

                                let count = recvmsg(socketFileDescriptor, &message, 0)
                                guard count > 0 else { return (count, nil, nil, errno) }
                                let metadata = Self.metadata(from: message)
                                return (count, metadata.interface, metadata.receivedAt, 0)
                            }
                        }
                    }
                }

                if received.count < 0 {
                    throw DHCPUdpTransportError.receiveFailed(String(cString: strerror(received.errorNumber)))
                }
                // A zero-length UDP datagram is valid input. Ignore it and keep
                // listening instead of treating it as a closed transport.
                guard received.count > 0 else { continue }
                if recvIfDebugEnabled {
                    let mac = Self.clientMacAddress(in: buffer, count: received.count) ?? "未知"
                    let arrival = received.arrivalInterface.map(String.init) ?? "nil"
                    fputs(
                        "DHCP_RECVIF_DEBUG mac=\(mac) arrival=\(arrival) bound=\(boundInterfaceIndex)(\(boundInterfaceId)) bytes=\(received.count)\n",
                        stderr
                    )
                }

                // Drop datagrams that arrived on a different interface than the
                // one selected for DHCP (e.g. a phone's request over Wi-Fi).
                // If the kernel didn't report an interface, fail closed and
                // skip the packet rather than risk serving the wrong network.
                if boundInterfaceIndex != 0 {
                    guard let arrival = received.arrivalInterface, arrival == boundInterfaceIndex else {
                        continue
                    }
                }
                return (Array(buffer.prefix(received.count)), received.receivedAt)
            }
        }.value
    }

    /// Darwin aligns cmsg records to four bytes. The receive interface can
    /// appear before or after the optional kernel arrival timestamp.
    package static func metadata(from message: msghdr) -> (interface: UInt32?, receivedAt: Date?) {
        guard let base = message.msg_control else { return (nil, nil) }
        let length = Int(message.msg_controllen)
        let headerSize = (MemoryLayout<cmsghdr>.size + 3) & ~3
        var offset = 0
        var index: UInt32?
        var receivedAt: Date?
        while offset + headerSize <= length {
            let header = base.loadUnaligned(fromByteOffset: offset, as: cmsghdr.self)
            let size = Int(header.cmsg_len)
            guard size >= headerSize, offset + size <= length else { break }
            let data = base.advanced(by: offset + headerSize)
            let dataSize = size - headerSize
            if header.cmsg_level == IPPROTO_IP, header.cmsg_type == ipRecvIfOption, dataSize >= 4 {
                // sockaddr_dl.sdl_index is a UInt16 after length and family.
                index = UInt32(data.loadUnaligned(fromByteOffset: 2, as: UInt16.self))
            } else if header.cmsg_level == SOL_SOCKET, header.cmsg_type == SCM_TIMESTAMP,
                      dataSize >= MemoryLayout<timeval>.size {
                let stamp = data.loadUnaligned(as: timeval.self)
                receivedAt = Date(timeIntervalSince1970: Double(stamp.tv_sec) + Double(stamp.tv_usec) / 1_000_000)
            }
            offset += (size + 3) & ~3
        }
        return (index, receivedAt)
    }

    private static func clientMacAddress(in bytes: [UInt8], count: Int) -> String? {
        guard count >= 44 else { return nil }
        let hardwareLength = Int(bytes[2])
        guard hardwareLength > 0 else { return nil }
        let macLength = min(hardwareLength, 6)
        return bytes[28..<(28 + macLength)]
            .map { String(format: "%02X", $0) }
            .joined(separator: ":")
    }

    public func send(_ packet: [UInt8], to destination: IPv4Address) throws {
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(68).bigEndian
        // The destination is chosen from the inbound packet state; IP_BOUND_IF
        // keeps limited broadcasts and unicasts on the selected wired interface.
        address.sin_addr = in_addr(s_addr: destination.rawValue.bigEndian)

        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                packet.withUnsafeBytes { bytes in
                    sendto(socketFileDescriptor, bytes.baseAddress, packet.count, 0, sockaddrPointer, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
        guard result >= 0 else {
            let errorNumber = errno
            throw DHCPUdpTransportError.sendFailed(String(cString: strerror(errorNumber)))
        }
    }

    public func close() {
        if socketFileDescriptor >= 0 {
            Darwin.close(socketFileDescriptor)
            socketFileDescriptor = -1
        }
        boundInterfaceIndex = 0
        boundInterfaceId = ""
    }
}
