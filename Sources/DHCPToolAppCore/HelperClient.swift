import Foundation
import DHCPServerCore
import DHCPToolShared

public protocol HelperClientProtocol: AnyObject {
    var onEvent: ((HelperEvent) -> Void)? { get set }
    func setEventHandler(for requestID: UUID?, _ handler: @escaping (HelperEvent) -> Void)
    func prepareForStart() async throws
    func start(config: DHCPConfig, retainedLeases: [DHCPLease]) async throws
    func start(config: DHCPConfig, retainedLeases: [DHCPLease], requestID: UUID) async throws
    func repairHelperRegistration() async throws
    func uninstallHelperRegistration() async throws
    func stop() async throws
    func stop(requestID: UUID?) async throws
}

public extension HelperClientProtocol {
    func setEventHandler(for requestID: UUID?, _ handler: @escaping (HelperEvent) -> Void) {
        onEvent = handler
    }

    func start(config: DHCPConfig, retainedLeases: [DHCPLease], requestID: UUID) async throws {
        try await start(config: config, retainedLeases: retainedLeases)
    }

    func stop(requestID: UUID?) async throws {
        try await stop()
    }
}

public final class LocalDevelopmentHelperClient: HelperClientProtocol {
    private let receiver = HelperEventReceiver()
    public var onEvent: ((HelperEvent) -> Void)? {
        get { receiver.handler() }
        set { receiver.bind(nil, newValue) }
    }
    private let stateLock = NSLock()
    private let transportFactory: () -> DHCPTransport
    private let interfaceAddressConfigurator: DHCPInterfaceAddressConfiguring
    private var runner: DHCPServiceRunner?
    private var runnerTask: Task<Void, Never>?
    private var activeRequestID: UUID?
    private var cancelledStartRequestIDs: Set<UUID> = []

    public init(
        transportFactory: @escaping () -> DHCPTransport = { DHCPUdpTransport() },
        interfaceAddressConfigurator: DHCPInterfaceAddressConfiguring = DHCPInterfaceAddressConfigurator()
    ) {
        self.transportFactory = transportFactory
        self.interfaceAddressConfigurator = interfaceAddressConfigurator
    }

    public func prepareForStart() async throws {}

    public func start(config: DHCPConfig, retainedLeases: [DHCPLease]) async throws {
        try await start(config: config, retainedLeases: retainedLeases, requestID: UUID())
    }

    public func start(config: DHCPConfig, retainedLeases: [DHCPLease], requestID: UUID) async throws {
        try stateLock.withLock {
            guard cancelledStartRequestIDs.remove(requestID) == nil, !Task.isCancelled else {
                throw HelperClientError.commandRejected("启动请求已取消")
            }
            runnerTask?.cancel()
            runnerTask = nil
            runner?.stop()
            runner = nil
            activeRequestID = nil

            let serviceRunner = DHCPServiceRunner(
                config: config,
                transport: transportFactory(),
                interfaceAddressConfigurator: interfaceAddressConfigurator,
                retainedLeases: retainedLeases,
                addressConflictProbe: ARPAddressConflictProbe()
            )
            // Match the privileged helper. Returning success means the port is bound.
            try serviceRunner.open()
            guard !Task.isCancelled else {
                serviceRunner.stop()
                throw CancellationError()
            }
            runner = serviceRunner
            activeRequestID = requestID
            let handler = onEvent
            runnerTask = Task { [weak self, serviceRunner] in
                await serviceRunner.serve { [weak self] event in
                    guard let self, self.stateLock.withLock({ self.activeRequestID == requestID }) else { return }
                    handler?(event)
                }
            }
        }
        onEvent?(.logEvent("开发模式：DHCP 服务在当前 App 进程中运行"))
    }

    public func repairHelperRegistration() async throws {
        onEvent?(.logEvent("开发模式：无需修复后台 Helper"))
    }

    public func uninstallHelperRegistration() async throws {
        onEvent?(.logEvent("开发模式：无需卸载后台 Helper"))
    }

    public func stop() async throws {
        try await stop(requestID: nil)
    }

    public func stop(requestID: UUID?) async throws {
        let stopped = stateLock.withLock {
            if let requestID, activeRequestID != requestID {
                cancelledStartRequestIDs.insert(requestID)
                return false
            }
            runnerTask?.cancel()
            runnerTask = nil
            runner?.stop()
            runner = nil
            activeRequestID = nil
            return true
        }
        if stopped { onEvent?(.statusChanged(.stopped)) }
    }
}

/// Match the XPC message and capture its callback in one critical section.
/// Invoke outside the lock so the callback can safely enqueue work on the UI.
package final class HelperEventReceiver {
    private let lock = NSLock()
    private var requestID: UUID?
    private var callback: ((HelperEvent) -> Void)?

    package init() {}

    func handler() -> ((HelperEvent) -> Void)? { lock.withLock { callback } }
    func isBound(to id: UUID) -> Bool { lock.withLock { requestID == id } }

    package func bind(_ requestID: UUID?, _ callback: ((HelperEvent) -> Void)?) {
        lock.withLock {
            if self.requestID != requestID { format = .pending }
            self.requestID = requestID
            self.callback = callback
        }
    }

    // Old helpers announce .running before their first untagged lease. Accept
    // those events only on the connection dedicated to this start, and never
    // downgrade a session which has already sent a scoped event.
    private enum Format { case pending, scoped, legacy }
    private var format: Format = .pending

    package func receive(_ data: Data, from connectionID: UUID? = nil) {
        if let message = try? XPCPayloadCodec.decode(HelperServiceEvent.self, from: data) {
            let receive = lock.withLock { () -> ((HelperEvent) -> Void)? in
                guard requestID == message.requestID, connectionID == nil || connectionID == requestID else { return nil }
                format = .scoped
                return callback
            }
            receive?(message.event)
        } else if let event = try? XPCPayloadCodec.decode(HelperEvent.self, from: data) {
            let receive = lock.withLock { () -> ((HelperEvent) -> Void)? in
                guard connectionID == nil || connectionID == requestID else { return nil }
                if case .logEvent = event { return callback }
                guard requestID == connectionID else { return nil }
                if requestID == nil { return callback }
                if case .statusChanged(.running) = event, format == .pending { format = .legacy }
                return format == .legacy ? callback : nil
            }
            receive?(event)
        }
    }

    func connectionFailed(_ message: String, for id: UUID?) {
        let receive = lock.withLock { requestID == id ? callback : nil }
        receive?(.statusChanged(.error(message)))
    }
}

private final class HelperConnectionEvents: NSObject, DHCPHelperClientXPC {
    let receiver: HelperEventReceiver
    let requestID: UUID?

    init(receiver: HelperEventReceiver, requestID: UUID?) {
        self.receiver = receiver
        self.requestID = requestID
    }

    func helperEvent(_ eventData: Data) {
        receiver.receive(eventData, from: requestID)
    }
}

public final class XPCHelperClient: NSObject, HelperClientProtocol, DHCPHelperClientXPC {
    private let receiver = HelperEventReceiver()
    public var onEvent: ((HelperEvent) -> Void)? {
        get { receiver.handler() }
        set { receiver.bind(nil, newValue) }
    }

    public func setEventHandler(for requestID: UUID?, _ handler: @escaping (HelperEvent) -> Void) {
        connectionLock.withLock {
            receiver.bind(requestID, handler)
            if let requestID { replaceConnection(for: requestID) }
        }
    }

    private let connectionLock = NSLock()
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
        if let error = connectionLock.withLock({ registrationError }) { throw error }
    }

    public func repairHelperRegistration() async throws {
        try HelperRegistration().repair()
        updateRegistration(error: nil)
    }

    public func uninstallHelperRegistration() async throws {
        try HelperRegistration().uninstall()
        updateRegistration(error: HelperClientError.helperUnavailable)
    }

    private func updateRegistration(error: Error?) {
        connectionLock.withLock {
            registrationError = error
            replaceConnection(for: nil)
        }
    }

    // Called with connectionLock held so the request ID and connection
    // cannot be mixed across a repair, restart, or uninstall.
    private func replaceConnection(for requestID: UUID?) {
        invalidateConnectionSilently()
        connection = Self.makeConnection()
        configureConnection(for: requestID)
    }

    /// Tears down the current connection without firing the user-facing
    /// invalidation/interruption events, used when we intentionally replace it.
    private func invalidateConnectionSilently() {
        connection.interruptionHandler = nil
        connection.invalidationHandler = nil
        connection.invalidate()
    }

    private static func makeConnection() -> NSXPCConnection {
        NSXPCConnection(machServiceName: "com.dhcp-tool.helper", options: .privileged)
    }

    private func configureConnection(for requestID: UUID? = nil) {
        connection.remoteObjectInterface = NSXPCInterface(with: DHCPHelperXPC.self)
        connection.exportedInterface = NSXPCInterface(with: DHCPHelperClientXPC.self)
        connection.exportedObject = HelperConnectionEvents(receiver: receiver, requestID: requestID)
        // If the privileged helper crashes or the connection drops while the
        // service is running, no further events would arrive and the UI would
        // be stuck in `.running`. Surface an error status so the view model can
        // reset to an editable, recoverable state.
        connection.interruptionHandler = { [weak receiver] in
            receiver?.connectionFailed("与后台 Helper 的连接中断，DHCP 服务可能已停止，请重试", for: requestID)
        }
        connection.invalidationHandler = { [weak receiver] in
            receiver?.connectionFailed("后台 Helper 连接已失效，请修复后台服务后重试", for: requestID)
        }
        connection.resume()
    }

    public func start(config: DHCPConfig, retainedLeases: [DHCPLease]) async throws {
        try await start(config: config, retainedLeases: retainedLeases, requestID: UUID())
    }

    public func start(config: DHCPConfig, retainedLeases: [DHCPLease], requestID: UUID) async throws {
        let connection = try connectionLock.withLock {
            if let registrationError { throw registrationError }
            return self.connection
        }
        try Task.checkCancellation()
        let requestData = try XPCPayloadCodec.encode(HelperStartRequest(
            config: config,
            retainedLeases: retainedLeases,
            requestID: requestID,
            supportsScopedEvents: receiver.isBound(to: requestID)
        ))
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
        try await stop(requestID: nil)
    }

    public func stop(requestID: UUID?) async throws {
        let connection = connectionLock.withLock { self.connection }
        let requestData = try XPCPayloadCodec.encode(HelperStopRequest(requestID: requestID))
        let responseData: Data = try await withCheckedThrowingContinuation { continuation in
            let proxy = connection.remoteObjectProxyWithErrorHandler { error in
                continuation.resume(throwing: error)
            } as? DHCPHelperXPC
            guard let proxy else {
                continuation.resume(throwing: HelperClientError.proxyUnavailable)
                return
            }
            proxy.stop(requestData) { data in
                continuation.resume(returning: data)
            }
        }
        let response = try XPCPayloadCodec.decode(HelperCommandResponse.self, from: responseData)
        if !response.accepted {
            throw HelperClientError.commandRejected(response.message)
        }
    }

    public func helperEvent(_ eventData: Data) {
        receiver.receive(eventData)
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
