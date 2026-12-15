import AppKit
import Foundation
import SystemConfiguration

@MainActor
final class AppLifecycleObserver {
    private let stop: (String) async -> Void
    private let refreshInterfaces: () -> Void
    private var tokens: [(NotificationCenter, NSObjectProtocol)] = []
    private var dynamicStore: SCDynamicStore?

    init(
        stop: @escaping (String) async -> Void,
        refreshInterfaces: @escaping () -> Void
    ) {
        self.stop = stop
        self.refreshInterfaces = refreshInterfaces
    }

    func start() {
        let center = NotificationCenter.default
        let terminate = center.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            Task { await self?.stop("App 已退出，DHCP 服务已停止") }
        }
        let workspace = NSWorkspace.shared.notificationCenter
        let sleep = workspace.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            Task { await self?.stop("Mac 即将睡眠，DHCP 服务已停止") }
        }
        tokens = [(center, terminate), (workspace, sleep)]
        startNetworkChangeObserver()
    }

    deinit {
        for (center, token) in tokens {
            center.removeObserver(token)
        }
        if let dynamicStore {
            SCDynamicStoreSetDispatchQueue(dynamicStore, nil)
        }
    }

    private func startNetworkChangeObserver() {
        var context = SCDynamicStoreContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )
        guard let store = SCDynamicStoreCreate(
            nil,
            "DHCPTool.InterfaceObserver" as CFString,
            { _, _, info in
                guard let info else { return }
                let observer = Unmanaged<AppLifecycleObserver>.fromOpaque(info).takeUnretainedValue()
                Task { @MainActor in
                    observer.refreshInterfaces()
                }
            },
            &context
        ) else {
            return
        }

        let keys = [
            "State:/Network/Global/IPv4",
            "State:/Network/Global/DNS"
        ] as CFArray
        let patterns = [
            "State:/Network/Interface/.*/IPv4",
            "State:/Network/Interface/.*/Link",
            "State:/Network/Service/.*/IPv4",
            "State:/Network/Service/.*/DNS"
        ] as CFArray

        guard SCDynamicStoreSetNotificationKeys(store, keys, patterns),
              SCDynamicStoreSetDispatchQueue(store, .main) else {
            SCDynamicStoreSetDispatchQueue(store, nil)
            return
        }
        dynamicStore = store
    }
}
