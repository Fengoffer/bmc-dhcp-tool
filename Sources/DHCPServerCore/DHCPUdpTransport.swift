import Darwin
import Foundation

public enum DHCPUdpTransportError: Error, LocalizedError {
    case socketCreationFailed
    case bindFailed
    case interfaceIndexMissing(String)

    public var errorDescription: String? {
        switch self {
        case .socketCreationFailed:
            return "无法创建 DHCP socket"
        case .bindFailed:
            return "无法绑定 DHCP 端口，请确认管理员权限"
        case .interfaceIndexMissing(let interfaceId):
            return "无法找到网卡索引：\(interfaceId)"
        }
    }
}

public final class DHCPUdpTransport: DHCPTransport {
    private var socketFileDescriptor: Int32 = -1

    public init() {}

    public func open(interfaceId: String) throws {
        socketFileDescriptor = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard socketFileDescriptor >= 0 else { throw DHCPUdpTransportError.socketCreationFailed }

        var yes: Int32 = 1
        setsockopt(socketFileDescriptor, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        setsockopt(socketFileDescriptor, SOL_SOCKET, SO_BROADCAST, &yes, socklen_t(MemoryLayout<Int32>.size))

        let interfaceIndex = if_nametoindex(interfaceId)
        guard interfaceIndex != 0 else { throw DHCPUdpTransportError.interfaceIndexMissing(interfaceId) }
        var boundInterface = Int32(interfaceIndex)
        setsockopt(socketFileDescriptor, IPPROTO_IP, IP_BOUND_IF, &boundInterface, socklen_t(MemoryLayout<Int32>.size))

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
        await Task.detached { [socketFileDescriptor] in
            var buffer = [UInt8](repeating: 0, count: 1500)
            let count = buffer.withUnsafeMutableBytes { rawBuffer in
                recv(socketFileDescriptor, rawBuffer.baseAddress, rawBuffer.count, 0)
            }
            guard count > 0 else { return nil }
            return Array(buffer.prefix(count))
        }.value
    }

    public func send(_ packet: [UInt8]) throws {
        var destination = sockaddr_in()
        destination.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        destination.sin_family = sa_family_t(AF_INET)
        destination.sin_port = in_port_t(68).bigEndian
        destination.sin_addr = in_addr(s_addr: inet_addr("255.255.255.255"))

        _ = withUnsafePointer(to: &destination) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
                packet.withUnsafeBytes { bytes in
                    sendto(socketFileDescriptor, bytes.baseAddress, packet.count, 0, sockaddrPointer, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
        }
    }

    public func close() {
        if socketFileDescriptor >= 0 {
            Darwin.close(socketFileDescriptor)
            socketFileDescriptor = -1
        }
    }
}
