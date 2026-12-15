import Foundation
import DHCPServerCore
import DHCPToolShared

enum HelperConfigValidationError: LocalizedError {
    case missingInterface
    case invalidPoolRange
    case serverInsidePool
    case poolTooLarge(UInt64)
    case invalidLeaseDuration

    var errorDescription: String? {
        switch self {
        case .missingInterface:
            return "配置缺少有效的网卡标识"
        case .invalidPoolRange:
            return "地址池范围无效：开始 IP 大于结束 IP"
        case .serverInsidePool:
            return "地址池不能包含本机地址"
        case .poolTooLarge(let count):
            return "地址池过大（\(count) 个地址），超出安全上限"
        case .invalidLeaseDuration:
            return "租约时长无效"
        }
    }
}

enum HelperServiceLifecycleError: LocalizedError {
    case cancelledStartRequest

    var errorDescription: String? {
        "启动请求已取消"
    }
}

final class HelperServiceController: NSObject, DHCPHelperXPC {
    /// Hard cap on the pool size the privileged helper will accept from an XPC
    /// caller, to bound resource usage regardless of who is calling.
    private static let maxPoolAddresses: UInt64 = 65_536

    // All mutable state is confined to this serial queue to avoid data races
    // between the XPC connection queue and the runner's event callbacks.
    private let stateQueue = DispatchQueue(label: "com.dhcp-tool.helper.state")
    private var runner: DHCPServiceRunner?
    private var activeStartRequestID: UUID?
    private var cancelledStartRequestIDs: Set<UUID> = []
    private weak var client: DHCPHelperClientXPC?

    func attachClient(_ client: DHCPHelperClientXPC?) {
        stateQueue.async { self.client = client }
    }

    func detachClient(_ client: DHCPHelperClientXPC?) {
        stateQueue.async {
            // Only clear if the departing connection owns the current client.
            if self.client === client {
                self.client = nil
            }
        }
    }

    func start(_ requestData: Data, withReply reply: @escaping (Data) -> Void) {
        do {
            let request = try XPCPayloadCodec.decode(HelperStartRequest.self, from: requestData)
            try Self.validate(config: request.config)

            let serviceRunner = DHCPServiceRunner(
                config: request.config,
                transport: DHCPUdpTransport(),
                interfaceAddressConfigurator: DHCPInterfaceAddressConfigurator(),
                retainedLeases: request.retainedLeases,
                addressConflictProbe: ARPAddressConflictProbe()
            )

            // Tear down any existing service first so we never leak a socket or
            // double-bind port 67, then bind synchronously and only report
            // success once the socket is actually open.
            try stateQueue.sync {
                guard self.cancelledStartRequestIDs.remove(request.requestID) == nil else {
                    throw HelperServiceLifecycleError.cancelledStartRequest
                }
                let previous = self.runner
                self.runner = nil
                self.activeStartRequestID = nil
                previous?.stop()
                try serviceRunner.open()
                self.runner = serviceRunner
                self.activeStartRequestID = request.requestID
            }

            Task { [weak self] in
                await serviceRunner.serve { [weak self] event in
                    self?.send(event, requestID: request.requestID, scoped: request.supportsScopedEvents == true)
                }
            }

            let response = HelperCommandResponse(accepted: true, message: "DHCP 服务已启动")
            reply(try XPCPayloadCodec.encode(response))
        } catch {
            let response = HelperCommandResponse(accepted: false, message: error.localizedDescription)
            reply((try? XPCPayloadCodec.encode(response)) ?? Data())
        }
    }

    func stop(_ requestData: Data, withReply reply: @escaping (Data) -> Void) {
        do {
            let request = try XPCPayloadCodec.decode(HelperStopRequest.self, from: requestData)
            let stopped = stateQueue.sync {
                if let requestID = request.requestID,
                   self.activeStartRequestID != requestID {
                    self.cancelledStartRequestIDs.insert(requestID)
                    return false
                }
                self.runner?.stop()
                self.runner = nil
                self.activeStartRequestID = nil
                return true
            }
            if stopped { send(.statusChanged(.stopped), requestID: nil) }
            let response = HelperCommandResponse(accepted: true, message: "DHCP 服务已停止")
            reply((try? XPCPayloadCodec.encode(response)) ?? Data())
        } catch {
            let response = HelperCommandResponse(accepted: false, message: error.localizedDescription)
            reply((try? XPCPayloadCodec.encode(response)) ?? Data())
        }
    }

    private func send(_ event: HelperEvent, requestID: UUID?, scoped: Bool = false) {
        let data: Data
        do {
            if scoped, let requestID {
                data = try XPCPayloadCodec.encode(HelperServiceEvent(requestID: requestID, event: event))
            } else {
                data = try XPCPayloadCodec.encode(event)
            }
        } catch { return }
        let target: DHCPHelperClientXPC? = stateQueue.sync {
            self.activeStartRequestID == requestID ? self.client : nil
        }
        target?.helperEvent(data)
    }

    static func validate(config: DHCPConfig) throws {
        guard !config.interfaceId.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw HelperConfigValidationError.missingInterface
        }
        guard config.poolStart <= config.poolEnd else {
            throw HelperConfigValidationError.invalidPoolRange
        }
        guard config.serverAddress < config.poolStart || config.serverAddress > config.poolEnd else {
            throw HelperConfigValidationError.serverInsidePool
        }
        let poolCount = UInt64(config.poolEnd.rawValue - config.poolStart.rawValue) + 1
        guard poolCount <= maxPoolAddresses else {
            throw HelperConfigValidationError.poolTooLarge(poolCount)
        }
        guard config.leaseDurationSeconds > 0, config.leaseDurationSeconds <= 86_400 * 7 else {
            throw HelperConfigValidationError.invalidLeaseDuration
        }
    }
}
