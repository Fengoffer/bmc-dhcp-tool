import Foundation

public struct VendorOUIEntry: Codable, Equatable, Sendable {
    public let registry: String
    public let assignment: String
    public let vendor: String
    public let organization: String

    public init(registry: String, assignment: String, vendor: String, organization: String) {
        self.registry = registry
        self.assignment = assignment
        self.vendor = vendor
        self.organization = organization
    }
}

public final class VendorLookup: @unchecked Sendable {
    private let entries: [VendorOUIEntry]

    public init(entries: [VendorOUIEntry]) {
        self.entries = entries.sorted { $0.assignment.count > $1.assignment.count }
    }

    public convenience init(resourceURL: URL? = Bundle.main.url(forResource: "VendorOUI", withExtension: "json")) {
        let entries: [VendorOUIEntry]
        if let resourceURL,
           let data = try? Data(contentsOf: resourceURL),
           let decoded = try? JSONDecoder().decode([VendorOUIEntry].self, from: data) {
            entries = decoded
        } else {
            entries = Self.fallbackEntries
        }
        self.init(entries: entries)
    }

    public func vendorName(for macAddress: String?) -> String {
        guard let normalized = Self.normalized(macAddress), normalized.count >= 6 else {
            return "未知"
        }
        return entries.first { normalized.hasPrefix($0.assignment.uppercased()) }?.vendor ?? "未知"
    }

    public static func normalized(_ macAddress: String?) -> String? {
        guard let macAddress else { return nil }
        let hex = macAddress.filter(\.isHexDigit).uppercased()
        return hex.isEmpty ? nil : hex
    }

    private static let fallbackEntries: [VendorOUIEntry] = [
        VendorOUIEntry(registry: "MA-L", assignment: "BC20BA", vendor: "浪潮信息 / 浪潮", organization: "Inspur (Shandong) Electronic Information Co., Ltd"),
        VendorOUIEntry(registry: "MA-L", assignment: "C0A66D", vendor: "浪潮信息 / 浪潮", organization: "Inspur Group Co., Ltd."),
        VendorOUIEntry(registry: "MA-L", assignment: "D0431E", vendor: "戴尔 Dell", organization: "Dell Inc."),
        VendorOUIEntry(registry: "MA-L", assignment: "644ED7", vendor: "惠普 HPE / HP", organization: "HP Inc."),
        VendorOUIEntry(registry: "MA-L", assignment: "48C35A", vendor: "联想 Lenovo", organization: "LENOVO(BEIJING)CO., LTD."),
        VendorOUIEntry(registry: "MA-L", assignment: "04A959", vendor: "H3C 新华三", organization: "New H3C Technologies Co., Ltd"),
        VendorOUIEntry(registry: "MA-L", assignment: "E00630", vendor: "华为 Huawei", organization: "HUAWEI TECHNOLOGIES CO.,LTD"),
        VendorOUIEntry(registry: "MA-L", assignment: "441A4C", vendor: "超聚变 xFusion", organization: "xFusion Digital Technologies Co.,Ltd."),
        VendorOUIEntry(registry: "MA-L", assignment: "5CB2DF", vendor: "宝德 PowerLeader", organization: "Shenzhen Powerleader Storage Technology Co., Ltd."),
        VendorOUIEntry(registry: "MA-L", assignment: "0CC47A", vendor: "Supermicro 超微", organization: "Super Micro Computer, Inc.")
    ]
}
