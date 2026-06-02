import Foundation
import DHCPServerCore
import DHCPToolShared

final class HelperServiceController: NSObject, DHCPHelperXPC {
    private var runner: DHCPServiceRunner?
    private var client: DHCPHelperClientXPC?

    func attachClient(_ client: DHCPHelperClientXPC?) {
        self.client = client
    }

    func start(_ requestData: Data, withReply reply: @escaping (Data) -> Void) {
        do {
            let request = try XPCPayloadCodec.decode(HelperStartRequest.self, from: requestData)
            let serviceRunner = DHCPServiceRunner(config: request.config, transport: DHCPUdpTransport())
            runner = serviceRunner

            Task {
                await serviceRunner.start { [weak self] event in
                    self?.send(event)
                }
            }

            let response = HelperCommandResponse(accepted: true, message: "DHCP 服务已启动")
            reply(try XPCPayloadCodec.encode(response))
        } catch {
            let response = HelperCommandResponse(accepted: false, message: error.localizedDescription)
            reply((try? XPCPayloadCodec.encode(response)) ?? Data())
        }
    }

    func stop(withReply reply: @escaping (Data) -> Void) {
        Task {
            await runner?.stop()
            runner = nil
            send(.statusChanged(.stopped))
            let response = HelperCommandResponse(accepted: true, message: "DHCP 服务已停止")
            reply((try? XPCPayloadCodec.encode(response)) ?? Data())
        }
    }

    private func send(_ event: HelperEvent) {
        guard let data = try? XPCPayloadCodec.encode(event) else { return }
        client?.helperEvent(data)
    }
}

