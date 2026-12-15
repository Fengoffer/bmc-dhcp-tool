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
    },
    TestCase(name: "PackageSmokeTests.localPackageBuildDoesNotEnablePrivilegedHelperByDefault") {
        let scriptURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("scripts/package-macos-app.sh")
        let script = try String(contentsOf: scriptURL)

        try expect(
            script.contains("USE_PRIVILEGED_HELPER:-0"),
            "Package script should default to local in-process DHCP mode"
        )
        try expect(
            script.contains(#"swift build "${build_args[@]}" --product DHCPToolApp"# + "\n"),
            "Default package build should not define RELEASE_APP"
        )
        try expect(
            script.contains(#"swift build "${build_args[@]}" --product DHCPToolApp -Xswiftc -DRELEASE_APP"#),
            "Privileged helper mode should still be available explicitly"
        )
    },
    TestCase(name: "PackageSmokeTests.privilegedHelperRejectsMissingTeamIdentifier") {
        let decision = HelperClientAuthorizationPolicy.decision(
            teamIdentifier: nil,
            overrideRequirement: nil
        )

        try expectEqual(decision, .rejectMissingTeamIdentifier)
    },
    TestCase(name: "PackageSmokeTests.privilegedHelperRequiresSameTeamOrExplicitRequirement") {
        let sameTeam = HelperClientAuthorizationPolicy.decision(
            teamIdentifier: "TEAM123456",
            overrideRequirement: nil
        )
        let custom = HelperClientAuthorizationPolicy.decision(
            teamIdentifier: nil,
            overrideRequirement: "identifier com.example.client"
        )

        try expectEqual(
            sameTeam,
            .requireCodeSigningRequirement(
                "anchor apple generic and certificate leaf[subject.OU] = \"TEAM123456\""
            )
        )
        try expectEqual(custom, .requireCodeSigningRequirement("identifier com.example.client"))
    },
    TestCase(name: "PackageSmokeTests.privilegedAdHocSigningRequiresDangerousOverride") {
        let rejected = try runSigningPolicy([
            "USE_PRIVILEGED_HELPER": "1",
            "CODE_SIGN_IDENTITY": "-"
        ])
        let rejectedWithoutRequirement = try runSigningPolicy([
            "USE_PRIVILEGED_HELPER": "1",
            "CODE_SIGN_IDENTITY": "-",
            "ALLOW_INSECURE_PRIVILEGED_ADHOC_SIGNING": "1"
        ])
        let explicitlyAllowed = try runSigningPolicy([
            "USE_PRIVILEGED_HELPER": "1",
            "CODE_SIGN_IDENTITY": "-",
            "ALLOW_INSECURE_PRIVILEGED_ADHOC_SIGNING": "1",
            "DHCP_HELPER_CLIENT_REQUIREMENT": "identifier \"com.dhcp-tool.app\""
        ])

        try expect(rejected.status != 0, "Privileged ad-hoc signing must fail by default")
        try expect(
            rejectedWithoutRequirement.status != 0,
            "Privileged ad-hoc signing must fail when the helper would reject every client"
        )
        try expectEqual(explicitlyAllowed.status, 0)
    },
    TestCase(name: "PackageSmokeTests.packageEmbedsExplicitHelperClientRequirement") {
        let scriptURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("scripts/package-macos-app.sh")
        let script = try String(contentsOf: scriptURL)

        try expect(
            script.contains("EnvironmentVariables.DHCP_HELPER_CLIENT_REQUIREMENT"),
            "Privileged local packages must pass their explicit client requirement to the helper"
        )
    },
    TestCase(name: "PackageSmokeTests.signedPrivilegedAndLocalAdHocPoliciesRemainAllowed") {
        let signedPrivileged = try runSigningPolicy([
            "USE_PRIVILEGED_HELPER": "1",
            "CODE_SIGN_IDENTITY": "Developer ID Application: Test (TEAM123456)"
        ])
        let localAdHoc = try runSigningPolicy([
            "USE_PRIVILEGED_HELPER": "0",
            "CODE_SIGN_IDENTITY": "-"
        ])

        try expectEqual(signedPrivileged.status, 0)
        try expectEqual(localAdHoc.status, 0)
    },
    TestCase(name: "PackageSmokeTests.packageScriptRunsSigningPolicyBeforeBuild") {
        let scriptURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("scripts/package-macos-app.sh")
        let script = try String(contentsOf: scriptURL)
        let policyIndex = try expectSubstring("check-macos-signing-policy.sh", in: script)
        let buildIndex = try expectSubstring("swift build ", in: script)

        try expect(policyIndex < buildIndex, "Signing policy must run before any release build")
    },
    TestCase(name: "PackageSmokeTests.helperReplacementDoesNotDetachPreviousStop") {
        let sourceURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("Sources/DHCPHelper/HelperServiceController.swift")
        let source = try String(contentsOf: sourceURL)

        try expect(
            !source.contains("Task { await previous.stop() }"),
            "Helper replacement must finish closing the previous socket before opening a new one"
        )
    },
    TestCase(name: "PackageSmokeTests.helperRejectsStartCancelledBeforeArrival") {
        let sourceURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("Sources/DHCPHelper/HelperServiceController.swift")
        let source = try String(contentsOf: sourceURL)

        try expect(
            source.contains("cancelledStartRequestIDs") && source.contains("request.requestID"),
            "A timed-out start request must remain cancelled even if it reaches the helper after stop"
        )
    }
]

private func runSigningPolicy(_ environment: [String: String]) throws -> (status: Int32, output: String) {
    let scriptURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
        .appendingPathComponent("scripts/check-macos-signing-policy.sh")
    let process = Process()
    let pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: "/bin/bash")
    process.arguments = [scriptURL.path]
    process.environment = ProcessInfo.processInfo.environment.merging(environment) { _, new in new }
    process.standardOutput = pipe
    process.standardError = pipe
    try process.run()
    process.waitUntilExit()
    let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    return (process.terminationStatus, output)
}

private func expectSubstring(_ substring: String, in source: String) throws -> String.Index {
    guard let range = source.range(of: substring) else {
        throw TestFailure.failed("Expected source to contain \(substring)")
    }
    return range.lowerBound
}
