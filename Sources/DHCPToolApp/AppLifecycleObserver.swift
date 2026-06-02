import AppKit
import Foundation

@MainActor
final class AppLifecycleObserver {
    private let stop: (String) async -> Void
    private var tokens: [NSObjectProtocol] = []

    init(stop: @escaping (String) async -> Void) {
        self.stop = stop
    }

    func start() {
        let center = NotificationCenter.default
        tokens.append(center.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            Task { await self?.stop("App 已退出，DHCP 服务已停止") }
        })
        tokens.append(center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
            Task { await self?.stop("Mac 即将睡眠，DHCP 服务已停止") }
        })
    }

    deinit {
        for token in tokens {
            NotificationCenter.default.removeObserver(token)
        }
    }
}

