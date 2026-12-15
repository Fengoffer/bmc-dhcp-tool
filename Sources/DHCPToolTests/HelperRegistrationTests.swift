import Foundation
import DHCPToolAppCore

let helperRegistrationTests: [TestCase] = [
    TestCase(name: "HelperRegistrationTests.currentVersionForcesUpdatedHelperPolicy") {
        try expectEqual(HelperRegistration.currentRegistrationVersion, 3)
    },
    TestCase(name: "HelperRegistrationTests.refreshesEnabledServiceWhenVersionIsOld") {
        let service = FakeHelperService(status: .enabled)
        let defaults = try makeIsolatedDefaults()
        defaults.set(1, forKey: HelperRegistration.registrationVersionKey)
        let registration = HelperRegistration(service: service, defaults: defaults, currentBundlePath: "/Applications/DHCP 工具.app")

        try registration.ensureRegistered()

        try expectEqual(service.calls, ["unregister", "register"])
        try expectEqual(defaults.integer(forKey: HelperRegistration.registrationVersionKey), HelperRegistration.currentRegistrationVersion)
    },
    TestCase(name: "HelperRegistrationTests.keepsEnabledServiceWhenVersionIsCurrent") {
        let service = FakeHelperService(status: .enabled)
        let defaults = try makeIsolatedDefaults()
        defaults.set(HelperRegistration.currentRegistrationVersion, forKey: HelperRegistration.registrationVersionKey)
        defaults.set("/Applications/DHCP 工具.app", forKey: HelperRegistration.registrationBundlePathKey)
        let registration = HelperRegistration(service: service, defaults: defaults, currentBundlePath: "/Applications/DHCP 工具.app")

        try registration.ensureRegistered()

        try expectEqual(service.calls, [])
    },
    TestCase(name: "HelperRegistrationTests.refreshesEnabledServiceWhenBundlePathChanges") {
        let service = FakeHelperService(status: .enabled)
        let defaults = try makeIsolatedDefaults()
        defaults.set(HelperRegistration.currentRegistrationVersion, forKey: HelperRegistration.registrationVersionKey)
        defaults.set("/tmp/DHCP 工具.app", forKey: HelperRegistration.registrationBundlePathKey)
        let registration = HelperRegistration(service: service, defaults: defaults, currentBundlePath: "/Applications/DHCP 工具.app")

        try registration.ensureRegistered()

        try expectEqual(service.calls, ["unregister", "register"])
        try expectEqual(defaults.string(forKey: HelperRegistration.registrationBundlePathKey), "/Applications/DHCP 工具.app")
    },
    TestCase(name: "HelperRegistrationTests.registersMissingService") {
        let service = FakeHelperService(status: .notRegistered)
        let defaults = try makeIsolatedDefaults()
        let registration = HelperRegistration(service: service, defaults: defaults, currentBundlePath: "/Applications/DHCP 工具.app")

        try registration.ensureRegistered()

        try expectEqual(service.calls, ["register"])
        try expectEqual(defaults.integer(forKey: HelperRegistration.registrationVersionKey), HelperRegistration.currentRegistrationVersion)
        try expectEqual(defaults.string(forKey: HelperRegistration.registrationBundlePathKey), "/Applications/DHCP 工具.app")
    },
    TestCase(name: "HelperRegistrationTests.repairReregistersEnabledService") {
        let service = FakeHelperService(status: .enabled)
        let defaults = try makeIsolatedDefaults()
        let registration = HelperRegistration(service: service, defaults: defaults, currentBundlePath: "/Applications/DHCP 工具.app")

        try registration.repair()

        try expectEqual(service.calls, ["unregister", "register"])
        try expectEqual(defaults.integer(forKey: HelperRegistration.registrationVersionKey), HelperRegistration.currentRegistrationVersion)
        try expectEqual(defaults.string(forKey: HelperRegistration.registrationBundlePathKey), "/Applications/DHCP 工具.app")
    },
    TestCase(name: "HelperRegistrationTests.repairReportsRequiredApproval") {
        let service = FakeHelperService(status: .requiresApproval)
        let defaults = try makeIsolatedDefaults()
        let registration = HelperRegistration(service: service, defaults: defaults, currentBundlePath: "/Applications/DHCP 工具.app")

        do {
            try registration.repair()
        } catch {
            try expectEqual(error.localizedDescription, "Helper 状态不可用：需要在系统设置中批准后台项目")
            try expectEqual(service.calls, [])
            return
        }
        throw TestFailure.failed("Repair should fail when System Settings approval is still required")
    },
    TestCase(name: "HelperRegistrationTests.uninstallClearsRememberedRegistration") {
        let service = FakeHelperService(status: .enabled)
        let defaults = try makeIsolatedDefaults()
        defaults.set(HelperRegistration.currentRegistrationVersion, forKey: HelperRegistration.registrationVersionKey)
        defaults.set("/Applications/DHCP 工具.app", forKey: HelperRegistration.registrationBundlePathKey)
        let registration = HelperRegistration(service: service, defaults: defaults, currentBundlePath: "/Applications/DHCP 工具.app")

        try registration.uninstall()

        try expectEqual(service.calls, ["unregister"])
        try expectEqual(defaults.integer(forKey: HelperRegistration.registrationVersionKey), 0)
        try expectEqual(defaults.string(forKey: HelperRegistration.registrationBundlePathKey), nil)
    }
]

private func makeIsolatedDefaults() throws -> UserDefaults {
    let suiteName = "DHCPToolTests.\(UUID().uuidString)"
    guard let defaults = UserDefaults(suiteName: suiteName) else {
        throw TestFailure.failed("Could not create isolated UserDefaults")
    }
    defaults.removePersistentDomain(forName: suiteName)
    return defaults
}

private final class FakeHelperService: HelperServiceManaging {
    var status: HelperServiceStatus
    private(set) var calls: [String] = []

    init(status: HelperServiceStatus) {
        self.status = status
    }

    func register() throws {
        calls.append("register")
        status = .enabled
    }

    func unregister() throws {
        calls.append("unregister")
        status = .notRegistered
    }
}
