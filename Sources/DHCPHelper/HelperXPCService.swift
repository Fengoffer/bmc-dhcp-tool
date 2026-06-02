import Foundation
import DHCPToolShared

final class HelperXPCService: NSObject, NSXPCListenerDelegate {
    private let listener: NSXPCListener
    private let controller = HelperServiceController()

    override init() {
        self.listener = NSXPCListener(machServiceName: "com.dhcp-tool.helper")
        super.init()
        self.listener.delegate = self
    }

    func run() {
        listener.resume()
        RunLoop.main.run()
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        connection.exportedInterface = NSXPCInterface(with: DHCPHelperXPC.self)
        connection.exportedObject = controller
        connection.remoteObjectInterface = NSXPCInterface(with: DHCPHelperClientXPC.self)
        controller.attachClient(connection.remoteObjectProxy as? DHCPHelperClientXPC)
        connection.resume()
        return true
    }
}

