import Foundation
import DHCPServerCore
import DHCPToolShared

public protocol HelperClientProtocol: AnyObject {
    var onEvent: ((HelperEvent) -> Void)? { get set }
    func prepareForStart() async throws
    func start(config: DHCPConfig) async throws
    func repairHelperRegistration() async throws
    func uninstallHelperRegistration() async throws
    func stop() async throws
}

public final class LocalDevelopmentHelperClient: HelperClientProtocol {
    public var onEvent: ((HelperEvent) -> Void)?
    private let transportFactory: () -> DHCPTransport
    private var runner: DHCPServiceRunner?
    private var runnerTask: Task<Void, Never>?

    public init(transportFactory: @escaping () -> DHCPTransport = { DHCPUdpTransport() }) {
        self.transportFactory = transportFactory
    }

    public func prepareForStart() async throws {}

    public func start(config: DHCPConfig) async throws {
        runnerTask?.cancel()
        runnerTask = nil
        await runner?.stop()
        runner = nil

        let serviceRunner = DHCPServiceRunner(config: config, transport: transportFactory())
        runner = serviceRunner
        onEvent?(.logEvent("开发模式：DHCP 服务在当前 App 进程中运行"))
        runnerTask = Task { [weak self, serviceRunner] in
            await serviceRunner.start { event in
                self?.onEvent?(event)
            }
        }
    }

    public func repairHelperRegistration() async throws {
        onEvent?(.logEvent("开发模式：无需修复后台 Helper"))
    }

    public func uninstallHelperRegistration() async throws {
        onEvent?(.logEvent("开发模式：无需卸载后台 Helper"))
    }

    public func stop() async throws {
        runnerTask?.cancel()
        runnerTask = nil
        await runner?.stop()
        runner = nil
        onEvent?(.statusChanged(.stopped))
    }
}

public final class XPCHelperClient: NSObject, HelperClientProtocol, DHCPHelperClientXPC {
    public var onEvent: ((HelperEvent) -> Void)?
    private var connection: NSXPCConnection
    private var registrationError: Error?

    public override init() {
        do {
            try HelperRegistration().ensureRegistered()
            registrationError = nil
        } catch {
            registrationError = error
        }
        self.connection = Self.makeConnection()
        super.init()
        configureConnection()
    }

    public func prepareForStart() async throws {
        if let registrationError {
            throw registrationError
        }
    }

    public func repairHelperRegistration() async throws {
        try HelperRegistration().repair()
        registrationError = nil
        connection.invalidate()
        connection = Self.makeConnection()
        configureConnection()
    }

    public func uninstallHelperRegistration() async throws {
        try HelperRegistration().uninstall()
        registrationError = HelperClientError.helperUnavailable
        connection.invalidate()
        connection = Self.makeConnection()
        configureConnection()
    }

    private static func makeConnection() -> NSXPCConnection {
        NSXPCConnection(machServiceName: "com.dhcp-tool.helper", options: .privileged)
    }

    private func configureConnection() {
        connection.remoteObjectInterface = NSXPCInterface(with: DHCPHelperXPC.self)
        connection.exportedInterface = NSXPCInterface(with: DHCPHelperClientXPC.self)
        connection.exportedObject = self
        connection.resume()
    }

    public func start(config: DHCPConfig) async throws {
        if let registrationError {
            throw registrationError
        }
        let requestData = try XPCPayloadCodec.encode(HelperStartRequest(config: config))
        let responseData: Data = try await withCheckedThrowingContinuation { continuation in
            let proxy = connection.remoteObjectProxyWithErrorHandler { error in
                continuation.resume(throwing: error)
            } as? DHCPHelperXPC
            guard let proxy else {
                continuation.resume(throwing: HelperClientError.proxyUnavailable)
                return
            }
            proxy.start(requestData) { data in
                continuation.resume(returning: data)
            }
        }
        let response = try XPCPayloadCodec.decode(HelperCommandResponse.self, from: responseData)
        if !response.accepted {
            throw HelperClientError.commandRejected(response.message)
        }
    }

    public func stop() async throws {
        let responseData: Data = try await withCheckedThrowingContinuation { continuation in
            let proxy = connection.remoteObjectProxyWithErrorHandler { error in
                continuation.resume(throwing: error)
            } as? DHCPHelperXPC
            guard let proxy else {
                continuation.resume(throwing: HelperClientError.proxyUnavailable)
                return
            }
            proxy.stop { data in
                continuation.resume(returning: data)
            }
        }
        let response = try XPCPayloadCodec.decode(HelperCommandResponse.self, from: responseData)
        if !response.accepted {
            throw HelperClientError.commandRejected(response.message)
        }
    }

    public func helperEvent(_ eventData: Data) {
        guard let event = try? XPCPayloadCodec.decode(HelperEvent.self, from: eventData) else { return }
        onEvent?(event)
    }
}

public enum HelperClientError: Error, LocalizedError {
    case helperUnavailable
    case proxyUnavailable
    case commandRejected(String)

    public var errorDescription: String? {
        switch self {
        case .helperUnavailable:
            return "DHCP Helper 未安装或未授权，无法启动 DHCP 服务"
        case .proxyUnavailable:
            return "无法连接 DHCP Helper"
        case .commandRejected(let message):
            return message
        }
    }
}
