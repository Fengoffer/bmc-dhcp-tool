import AppKit
import SwiftUI
import DHCPToolAppCore

@main
struct DHCPToolApp: App {
    #if RELEASE_APP
    @StateObject private var viewModel = AppViewModel()
    #else
    @StateObject private var viewModel = AppViewModel(helperClient: LocalDevelopmentHelperClient())
    #endif
    @StateObject private var discoveryViewModel = DiscoveryViewModel()
    @State private var lifecycleObserver: AppLifecycleObserver?

    var body: some Scene {
        WindowGroup("DHCP 工具") {
            MainWindowView(viewModel: viewModel, discoveryViewModel: discoveryViewModel)
                .background(ForegroundActivator().frame(width: 0, height: 0))
                .frame(minWidth: 1120, minHeight: 720)
                .task {
                    try? await viewModel.refreshInterfaces()
                    if lifecycleObserver == nil {
                        let observer = AppLifecycleObserver { reason in
                            try? await viewModel.stopService(reason: reason)
                        }
                        observer.start()
                        lifecycleObserver = observer
                    }
                }
        }
        .windowStyle(.titleBar)
    }
}
