import Foundation

@MainActor
public final class NetworkInterfaceRefreshCoordinator {
    public typealias RefreshAction = @MainActor @Sendable () async -> Void

    private let debounceNanoseconds: UInt64
    private let refreshDHCP: RefreshAction
    private let refreshDiscovery: RefreshAction
    private var pendingTask: Task<Void, Never>?

    public init(
        debounceNanoseconds: UInt64 = 500_000_000,
        refreshDHCP: @escaping RefreshAction,
        refreshDiscovery: @escaping RefreshAction
    ) {
        self.debounceNanoseconds = debounceNanoseconds
        self.refreshDHCP = refreshDHCP
        self.refreshDiscovery = refreshDiscovery
    }

    public func requestRefresh() {
        pendingTask?.cancel()
        pendingTask = Task { @MainActor [debounceNanoseconds, refreshDHCP, refreshDiscovery] in
            try? await Task.sleep(nanoseconds: debounceNanoseconds)
            guard !Task.isCancelled else { return }
            await refreshDHCP()
            guard !Task.isCancelled else { return }
            await refreshDiscovery()
        }
    }

    deinit {
        pendingTask?.cancel()
    }
}
