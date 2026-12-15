import Foundation
import ServiceManagement

public enum HelperServiceStatus: Sendable {
    case enabled
    case notRegistered
    case notFound
    case requiresApproval
    case unknown
}

public protocol HelperServiceManaging: AnyObject {
    var status: HelperServiceStatus { get }
    func register() throws
    func unregister() throws
}

public enum HelperRegistrationError: Error, LocalizedError {
    case unavailableStatus(String)

    public var errorDescription: String? {
        switch self {
        case .unavailableStatus(let status):
            return "Helper 状态不可用：\(status)"
        }
    }
}

public struct HelperRegistration {
    public static let currentRegistrationVersion = 3
    public static let registrationVersionKey = "DHCPTool.HelperRegistrationVersion"
    public static let registrationBundlePathKey = "DHCPTool.HelperRegistrationBundlePath"

    private let service: HelperServiceManaging
    private let defaults: UserDefaults
    private let currentBundlePath: String

    public init(
        service: HelperServiceManaging? = nil,
        defaults: UserDefaults = .standard,
        currentBundlePath: String = Bundle.main.bundleURL.path
    ) {
        self.service = service ?? SystemHelperService(plistName: "com.dhcp-tool.helper.plist")
        self.defaults = defaults
        self.currentBundlePath = currentBundlePath
    }

    public func ensureRegistered() throws {
        switch service.status {
        case .enabled:
            if needsRegistrationRefresh {
                try service.unregister()
                try registerAndRememberVersion()
            }
            return
        case .notRegistered, .notFound:
            try registerAndRememberVersion()
        case .requiresApproval:
            throw HelperRegistrationError.unavailableStatus("需要在系统设置中批准后台项目")
        case .unknown:
            throw HelperRegistrationError.unavailableStatus("未知状态")
        }
    }

    public var currentStatus: HelperServiceStatus {
        service.status
    }

    public func repair() throws {
        switch service.status {
        case .enabled:
            try service.unregister()
            try registerAndRememberVersion()
        case .notRegistered, .notFound:
            try registerAndRememberVersion()
        case .requiresApproval:
            throw HelperRegistrationError.unavailableStatus("需要在系统设置中批准后台项目")
        case .unknown:
            throw HelperRegistrationError.unavailableStatus("未知状态")
        }
    }

    public func uninstall() throws {
        switch service.status {
        case .enabled, .requiresApproval, .unknown:
            try service.unregister()
        case .notRegistered, .notFound:
            break
        }
        defaults.removeObject(forKey: Self.registrationVersionKey)
        defaults.removeObject(forKey: Self.registrationBundlePathKey)
    }

    private func registerAndRememberVersion() throws {
        try service.register()
        if service.status == .requiresApproval {
            throw HelperRegistrationError.unavailableStatus("需要在系统设置中批准后台项目")
        }
        defaults.set(Self.currentRegistrationVersion, forKey: Self.registrationVersionKey)
        defaults.set(currentBundlePath, forKey: Self.registrationBundlePathKey)
    }

    private var needsRegistrationRefresh: Bool {
        defaults.integer(forKey: Self.registrationVersionKey) < Self.currentRegistrationVersion ||
            defaults.string(forKey: Self.registrationBundlePathKey) != currentBundlePath
    }
}

private final class SystemHelperService: HelperServiceManaging {
    private let service: SMAppService

    init(plistName: String) {
        self.service = SMAppService.daemon(plistName: plistName)
    }

    var status: HelperServiceStatus {
        switch service.status {
        case .enabled:
            return .enabled
        case .notRegistered:
            return .notRegistered
        case .notFound:
            return .notFound
        case .requiresApproval:
            return .requiresApproval
        @unknown default:
            return .unknown
        }
    }

    func register() throws {
        try service.register()
    }

    func unregister() throws {
        try service.unregister()
    }
}
