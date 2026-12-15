import AppKit
import SwiftUI
import DHCPToolAppCore

@main
struct DHCPToolApp: App {
    init() {
        if CommandLine.arguments.contains("--dump-interfaces") {
            do {
                let interfaces = try NetworkInterfaceProvider().wiredIPv4Interfaces()
                if interfaces.isEmpty {
                    print("No selectable IPv4 interfaces")
                }
                for item in interfaces {
                    print("\(item.displayName) | id=\(item.id) | system=\(item.systemInterfaceId) | ip=\(item.ipv4Address.description) | mask=\(item.subnetMask.description) | dns=\(item.dnsServers.map(\.description).joined(separator: ","))")
                }
                Foundation.exit(0)
            } catch {
                print("Interface dump failed: \(error.localizedDescription)")
                Foundation.exit(2)
            }
        }
    }

    #if RELEASE_APP
    @StateObject private var viewModel = AppViewModel()
    #else
    @StateObject private var viewModel = AppViewModel(helperClient: LocalDevelopmentHelperClient())
    #endif
    @StateObject private var discoveryViewModel = DiscoveryViewModel()
    @State private var lifecycleObserver: AppLifecycleObserver?
    @State private var interfaceRefreshCoordinator: NetworkInterfaceRefreshCoordinator?

    var body: some Scene {
        WindowGroup("DHCP 工具") {
            MainWindowView(viewModel: viewModel, discoveryViewModel: discoveryViewModel)
                .background(ForegroundActivator().frame(width: 0, height: 0))
                .frame(minWidth: 1120, minHeight: 720)
                .task {
                    try? await viewModel.refreshInterfaces()
                    try? await discoveryViewModel.refreshInterfaces()
                    if interfaceRefreshCoordinator == nil {
                        interfaceRefreshCoordinator = NetworkInterfaceRefreshCoordinator {
                            try? await viewModel.refreshInterfaces()
                        } refreshDiscovery: {
                            try? await discoveryViewModel.refreshInterfaces()
                        }
                    }
                    if lifecycleObserver == nil {
                        let observer = AppLifecycleObserver(
                            stop: { reason in
                                try? await viewModel.stopService(reason: reason)
                            },
                            refreshInterfaces: {
                                interfaceRefreshCoordinator?.requestRefresh()
                            }
                        )
                        observer.start()
                        lifecycleObserver = observer
                    }
                }
        }
        .windowStyle(.titleBar)
    }
}
