import Foundation

public struct DHCPToolAppSettings: Equatable, Codable, Sendable {
    public var selectedInterfaceId: String?
    public var startIPText: String
    public var endIPText: String
    public var subnetMaskText: String
    public var gatewayText: String
    public var dnsText: String

    public init(
        selectedInterfaceId: String? = nil,
        startIPText: String = "",
        endIPText: String = "",
        subnetMaskText: String = "",
        gatewayText: String = "",
        dnsText: String = ""
    ) {
        self.selectedInterfaceId = selectedInterfaceId
        self.startIPText = startIPText
        self.endIPText = endIPText
        self.subnetMaskText = subnetMaskText
        self.gatewayText = gatewayText
        self.dnsText = dnsText
    }
}

public protocol AppSettingsStoring: AnyObject {
    func load() -> DHCPToolAppSettings
    func save(_ settings: DHCPToolAppSettings)
    func reset()
}

public final class UserDefaultsAppSettingsStore: AppSettingsStoring {
    private let defaults: UserDefaults
    private let key: String

    public init(defaults: UserDefaults = .standard, key: String = "DHCPTool.AppSettings") {
        self.defaults = defaults
        self.key = key
    }

    public func load() -> DHCPToolAppSettings {
        guard let data = defaults.data(forKey: key),
              let settings = try? JSONDecoder().decode(DHCPToolAppSettings.self, from: data) else {
            return DHCPToolAppSettings()
        }
        return settings
    }

    public func save(_ settings: DHCPToolAppSettings) {
        guard let data = try? JSONEncoder().encode(settings) else {
            return
        }
        defaults.set(data, forKey: key)
    }

    public func reset() {
        defaults.removeObject(forKey: key)
    }
}
