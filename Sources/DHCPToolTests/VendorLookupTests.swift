import Foundation
import DHCPToolAppCore

let vendorLookupTests: [TestCase] = [
    TestCase(name: "VendorLookupTests.bundledResourceCoversRequestedVendors") {
        let resourceURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("Resources/VendorOUI.json")
        let data = try Data(contentsOf: resourceURL)
        let entries = try JSONDecoder().decode([VendorOUIEntry].self, from: data)
        let counts = Dictionary(grouping: entries, by: \.vendor).mapValues(\.count)

        try expect((counts["浪潮信息 / 浪潮"] ?? 0) >= 8, "浪潮相关 OUI 覆盖不足")
        try expect((counts["戴尔 Dell"] ?? 0) >= 190, "戴尔 OUI 覆盖不足")
        try expect((counts["惠普 HPE / HP"] ?? 0) >= 350, "惠普/HPE OUI 覆盖不足")
        try expect((counts["联想 Lenovo"] ?? 0) >= 150, "联想 OUI 覆盖不足")
        try expect((counts["H3C 新华三"] ?? 0) >= 160, "H3C OUI 覆盖不足")
        try expect((counts["华为 Huawei"] ?? 0) >= 2_000, "华为 OUI 覆盖不足")
        try expect((counts["超聚变 xFusion"] ?? 0) >= 2, "超聚变 OUI 覆盖不足")
        try expect((counts["宝德 PowerLeader"] ?? 0) >= 2, "宝德 OUI 覆盖不足")
        try expect((counts["Supermicro 超微"] ?? 0) >= 7, "Supermicro OUI 覆盖不足")
    },
    TestCase(name: "VendorLookupTests.identifiesRequestedVendors") {
        let lookup = VendorLookup(entries: [
            VendorOUIEntry(registry: "MA-L", assignment: "BC20BA", vendor: "浪潮信息 / 浪潮", organization: "Inspur"),
            VendorOUIEntry(registry: "MA-L", assignment: "D0431E", vendor: "戴尔 Dell", organization: "Dell"),
            VendorOUIEntry(registry: "MA-L", assignment: "644ED7", vendor: "惠普 HPE / HP", organization: "HP"),
            VendorOUIEntry(registry: "MA-L", assignment: "48C35A", vendor: "联想 Lenovo", organization: "Lenovo"),
            VendorOUIEntry(registry: "MA-L", assignment: "04A959", vendor: "H3C 新华三", organization: "H3C"),
            VendorOUIEntry(registry: "MA-L", assignment: "E00630", vendor: "华为 Huawei", organization: "Huawei"),
            VendorOUIEntry(registry: "MA-L", assignment: "441A4C", vendor: "超聚变 xFusion", organization: "xFusion"),
            VendorOUIEntry(registry: "MA-L", assignment: "5CB2DF", vendor: "宝德 PowerLeader", organization: "PowerLeader"),
            VendorOUIEntry(registry: "MA-L", assignment: "0CC47A", vendor: "Supermicro 超微", organization: "Supermicro")
        ])

        try expectEqual(lookup.vendorName(for: "BC:20:BA:00:00:01"), "浪潮信息 / 浪潮")
        try expectEqual(lookup.vendorName(for: "D0-43-1E-00-00-01"), "戴尔 Dell")
        try expectEqual(lookup.vendorName(for: "64:4E:D7:00:00:01"), "惠普 HPE / HP")
        try expectEqual(lookup.vendorName(for: "48:C3:5A:00:00:01"), "联想 Lenovo")
        try expectEqual(lookup.vendorName(for: "04:A9:59:00:00:01"), "H3C 新华三")
        try expectEqual(lookup.vendorName(for: "E0:06:30:00:00:01"), "华为 Huawei")
        try expectEqual(lookup.vendorName(for: "44:1A:4C:00:00:01"), "超聚变 xFusion")
        try expectEqual(lookup.vendorName(for: "5C:B2:DF:00:00:01"), "宝德 PowerLeader")
        try expectEqual(lookup.vendorName(for: "0C:C4:7A:00:00:01"), "Supermicro 超微")
        try expectEqual(lookup.vendorName(for: "AA:BB:CC:00:00:01"), "未知")
    },
    TestCase(name: "VendorLookupTests.prefersLongerAssignments") {
        let lookup = VendorLookup(entries: [
            VendorOUIEntry(registry: "MA-L", assignment: "AABBCC", vendor: "短前缀", organization: "short"),
            VendorOUIEntry(registry: "MA-S", assignment: "AABBCC001", vendor: "长前缀", organization: "long")
        ])

        try expectEqual(lookup.vendorName(for: "AA:BB:CC:00:10:00"), "长前缀")
    }
]
