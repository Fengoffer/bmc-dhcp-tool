import Foundation
import DHCPServerCore
import DHCPToolShared

let packageSmokeTests: [TestCase] = [
    TestCase(name: "PackageSmokeTests.sharedTargetLinks") {
        try expect(DHCPToolSharedPackage.isLinked, "Shared target did not link")
    },
    TestCase(name: "PackageSmokeTests.serverCoreTargetLinks") {
        try expect(DHCPServerCorePackage.isLinked, "Server core target did not link")
    },
    TestCase(name: "PackageSmokeTests.helperDaemonUsesBundleProgram") {
        let plistURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("Resources/LaunchDaemons/com.dhcp-tool.helper.plist")
        let data = try Data(contentsOf: plistURL)
        let plist = try PropertyListSerialization.propertyList(from: data, options: [], format: nil)
        guard let dictionary = plist as? [String: Any] else {
            throw TestFailure.failed("Helper daemon plist should be a dictionary")
        }

        try expectEqual(dictionary["BundleProgram"] as? String, "Contents/MacOS/DHCPHelper")
        try expect(dictionary["ProgramArguments"] == nil, "SMAppService daemon plist should not use relative ProgramArguments")
    }
]
