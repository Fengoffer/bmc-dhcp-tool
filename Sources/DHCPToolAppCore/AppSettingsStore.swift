import Foundation

public struct DHCPToolAppSettings: Equatable, Codable, Sendable {
    public var selectedInterfaceId: String?
    public var startIPText: String
    public var endIPText: String
    public var subnetMaskText: String
    /// The adapter's mask when saving, separate from the editable DHCP mask.
    public var interfaceSubnetMaskText: String?
    public var usesCustomPool: Bool?
    public var usesCustomSubnetMask: Bool?
    public var gatewayText: String
    public var dnsText: String
    public var autoStartOnInterfaceAttach: Bool
    public var reconnectGraceSeconds: TimeInterval
    public var leaseDurationMinutes: Int
    public var leaseBehaviorVersion: Int

    public init(
        selectedInterfaceId: String? = nil,
        startIPText: String = "",
        endIPText: String = "",
        subnetMaskText: String = "",
        interfaceSubnetMaskText: String? = nil,
        usesCustomPool: Bool? = nil,
        usesCustomSubnetMask: Bool? = nil,
        gatewayText: String = "",
        dnsText: String = "",
        autoStartOnInterfaceAttach: Bool = true,
        reconnectGraceSeconds: TimeInterval = 45,
        leaseDurationMinutes: Int = 0,
        leaseBehaviorVersion: Int = 1
    ) {
        self.selectedInterfaceId = selectedInterfaceId
        self.startIPText = startIPText
        self.endIPText = endIPText
        self.subnetMaskText = subnetMaskText
        self.interfaceSubnetMaskText = interfaceSubnetMaskText
        self.usesCustomPool = usesCustomPool
        self.usesCustomSubnetMask = usesCustomSubnetMask
        self.gatewayText = gatewayText
        self.dnsText = dnsText
        self.autoStartOnInterfaceAttach = autoStartOnInterfaceAttach
        self.reconnectGraceSeconds = reconnectGraceSeconds
        self.leaseDurationMinutes = leaseDurationMinutes
        self.leaseBehaviorVersion = leaseBehaviorVersion
    }

    enum CodingKeys: String, CodingKey {
        case selectedInterfaceId
        case startIPText
        case endIPText
        case subnetMaskText
        case interfaceSubnetMaskText
        case usesCustomPool
        case usesCustomSubnetMask
        case gatewayText
        case dnsText
        case autoStartOnInterfaceAttach
        case reconnectGraceSeconds
        case leaseDurationMinutes
        case leaseBehaviorVersion
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        selectedInterfaceId = try container.decodeIfPresent(String.self, forKey: .selectedInterfaceId)
        startIPText = try container.decodeIfPresent(String.self, forKey: .startIPText) ?? ""
        endIPText = try container.decodeIfPresent(String.self, forKey: .endIPText) ?? ""
        subnetMaskText = try container.decodeIfPresent(String.self, forKey: .subnetMaskText) ?? ""
        interfaceSubnetMaskText = try container.decodeIfPresent(String.self, forKey: .interfaceSubnetMaskText)
        usesCustomPool = try container.decodeIfPresent(Bool.self, forKey: .usesCustomPool)
        usesCustomSubnetMask = try container.decodeIfPresent(Bool.self, forKey: .usesCustomSubnetMask)
        gatewayText = try container.decodeIfPresent(String.self, forKey: .gatewayText) ?? ""
        dnsText = try container.decodeIfPresent(String.self, forKey: .dnsText) ?? ""
        autoStartOnInterfaceAttach = try container.decodeIfPresent(Bool.self, forKey: .autoStartOnInterfaceAttach) ?? true
        reconnectGraceSeconds = try container.decodeIfPresent(TimeInterval.self, forKey: .reconnectGraceSeconds) ?? 45
        leaseDurationMinutes = try container.decodeIfPresent(Int.self, forKey: .leaseDurationMinutes) ?? 0
        leaseBehaviorVersion = try container.decodeIfPresent(Int.self, forKey: .leaseBehaviorVersion) ?? 0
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
