import Foundation
import DHCPToolShared
import Security

final class HelperXPCService: NSObject, NSXPCListenerDelegate {
    private let listener: NSXPCListener
    private let controller = HelperServiceController()

    /// A privileged helper must always enforce a concrete caller requirement.
    /// An ad-hoc/unsigned helper has no Team Identifier and therefore rejects
    /// every connection unless a custom deployment supplies an explicit code
    /// requirement through `DHCP_HELPER_CLIENT_REQUIREMENT`.
    private static let clientAuthorizationDecision = HelperClientAuthorizationPolicy.decision(
        teamIdentifier: ownTeamIdentifier(),
        overrideRequirement: ProcessInfo.processInfo.environment["DHCP_HELPER_CLIENT_REQUIREMENT"]
    )

    /// Reads the Team Identifier from the helper's own code signature, if any.
    private static func ownTeamIdentifier() -> String? {
        var code: SecCode?
        guard SecCodeCopySelf(SecCSFlags(rawValue: 0), &code) == errSecSuccess,
              let code else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, SecCSFlags(rawValue: 0), &staticCode) == errSecSuccess,
              let staticCode else { return nil }
        var infoCF: CFDictionary?
        let flags = SecCSFlags(rawValue: kSecCSSigningInformation)
        guard SecCodeCopySigningInformation(staticCode, flags, &infoCF) == errSecSuccess,
              let info = infoCF as? [String: Any] else { return nil }
        let team = info[kSecCodeInfoTeamIdentifier as String] as? String
        return (team?.isEmpty == false) ? team : nil
    }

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
        guard #available(macOS 13.0, *) else {
            FileHandle.standardError.write(Data("[helper] 拒绝连接：系统不支持 XPC 调用方签名校验\n".utf8))
            return false
        }
        switch Self.clientAuthorizationDecision {
        case .requireCodeSigningRequirement(let requirement):
            connection.setCodeSigningRequirement(requirement)
        case .rejectMissingTeamIdentifier:
            FileHandle.standardError.write(Data("[helper] 拒绝连接：特权 Helper 缺少 Team Identifier\n".utf8))
            return false
        }

        connection.exportedInterface = NSXPCInterface(with: DHCPHelperXPC.self)
        connection.exportedObject = controller
        connection.remoteObjectInterface = NSXPCInterface(with: DHCPHelperClientXPC.self)

        let remoteClient = connection.remoteObjectProxy as? DHCPHelperClientXPC
        controller.attachClient(remoteClient)

        // Detach the client when its connection goes away so we don't send
        // events into a dead proxy or retain a stale reference.
        connection.invalidationHandler = { [weak controller] in
            controller?.detachClient(remoteClient)
        }
        connection.interruptionHandler = { [weak controller] in
            controller?.detachClient(remoteClient)
        }

        connection.resume()
        return true
    }
}
