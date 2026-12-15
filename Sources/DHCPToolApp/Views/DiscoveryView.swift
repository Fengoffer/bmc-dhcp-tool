import AppKit
import BMCDiscoveryCore
import DHCPToolAppCore
import DHCPToolShared
import SwiftUI

struct DiscoveryView: View {
    @ObservedObject var viewModel: DiscoveryViewModel
    // Built once and shared, not per-render: VendorLookup reads and decodes an
    // OUI JSON file from disk in its initializer, which previously ran on the
    // main thread on every SwiftUI body evaluation during a scan.
    private static let browserOpener = BrowserOpener()
    private static let vendorLookup = VendorLookup()
    private var browserOpener: BrowserOpener { Self.browserOpener }
    private var vendorLookup: VendorLookup { Self.vendorLookup }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                hero
                controls
                results
                footnote
            }
            .padding(18)
        }
        .background(ModernUI.windowBackground)
        .task {
            try? await viewModel.refreshInterfaces()
        }
    }

    private var hero: some View {
        HStack(alignment: .center, spacing: 14) {
            Image(systemName: viewModel.discoveryMode == .active ? "scope" : "dot.radiowaves.left.and.right")
                .font(.system(size: 22, weight: .semibold))
                .foregroundStyle(ModernUI.tint)
                .frame(width: 46, height: 46)
                .background(ModernUI.tint.opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            VStack(alignment: .leading, spacing: 4) {
                Text("BMC IP 探测")
                    .font(.title3.weight(.semibold))
                Text(viewModel.progressText)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            StatusPill(presentation: discoveryStatusPresentation)
        }
    }

    private var controls: some View {
        ModernPanel(title: "探测控制", systemImage: "slider.horizontal.3") {
            HStack(spacing: 12) {
                Picker("网络接口", selection: $viewModel.selectedInterface) {
                    ForEach(viewModel.interfaces) { item in
                        Text(interfaceLabel(item)).tag(Optional(item))
                    }
                }
                .frame(minWidth: 260)

                Picker("探测模式", selection: $viewModel.discoveryMode) {
                    ForEach(DiscoveryViewModel.Mode.allCases) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 190)
                .disabled(isRunning)

                Button(primaryButtonTitle) {
                    Task {
                        if isRunning {
                            viewModel.stopDiscovery()
                        } else {
                            await viewModel.startDiscovery()
                        }
                    }
                }
                .buttonStyle(.borderedProminent)

                ModernIconButton("刷新网卡", systemImage: "arrow.clockwise") {
                    Task { try? await viewModel.refreshInterfaces() }
                }
            }

            if let message = viewModel.message {
                HStack(spacing: 8) {
                    Image(systemName: messageIcon)
                    Text(message)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .font(.callout)
                .foregroundStyle(messageColor)
                .padding(.top, 2)
            }
        }
    }

    private var results: some View {
        ModernPanel(title: "探测结果", systemImage: "list.bullet.rectangle") {
            Table(viewModel.results) {
                TableColumn("IP 地址") { result in
                    Text(result.ipAddress.description)
                        .font(.system(.body, design: .monospaced))
                }
                TableColumn("MAC 地址") { result in
                    Text(result.macAddress ?? "-")
                        .font(.system(.body, design: .monospaced))
                }
                TableColumn("厂商") { result in
                    Text(vendorLookup.vendorName(for: result.macAddress))
                }
                TableColumn("BMC 类型") { result in
                    Text(result.serviceHint ?? "-")
                }
                TableColumn("发现方式") { result in
                    Text(result.source.displayName)
                }
                TableColumn("可信度") { result in
                    Text(result.confidence.displayName)
                }
                TableColumn("线索") { result in
                    Text(result.notes)
                        .lineLimit(2)
                }
                TableColumn("操作") { result in
                    HStack(spacing: 8) {
                        Button {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(result.ipAddress.description, forType: .string)
                        } label: {
                            Image(systemName: "doc.on.doc")
                        }
                        .help("复制 IP 地址")
                        Button {
                            if let url = browserOpener.url(for: result) {
                                NSWorkspace.shared.open(url)
                            }
                        } label: {
                            Image(systemName: "safari")
                        }
                        .help("在浏览器打开")
                    }
                }
            }
            .frame(minHeight: 360)
        }
    }

    private var footnote: some View {
        Text(footerText)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .padding(.horizontal, 4)
    }

    private var isRunning: Bool {
        switch viewModel.status {
        case .listening, .scanning:
            return true
        default:
            return false
        }
    }

    private var primaryButtonTitle: String {
        if isRunning {
            return "停止探测"
        }
        switch viewModel.discoveryMode {
        case .active:
            return "开始主动扫描"
        case .passive:
            return "开始被动监听"
        }
    }

    private var discoveryStatusPresentation: ServiceStatusPresentation {
        switch viewModel.status {
        case .stopped:
            return ServiceStatusPresentation(status: .stopped)
        case .listening, .scanning:
            return ServiceStatusPresentation(status: .running)
        case .completed:
            return ServiceStatusPresentation(status: .stopped)
        case .error(let message):
            return ServiceStatusPresentation(status: .error(message))
        }
    }

    private var messageColor: Color {
        if case .error = viewModel.status {
            return .red
        }
        return .orange
    }

    private var messageIcon: String {
        if case .error = viewModel.status {
            return "exclamationmark.triangle"
        }
        return "info.circle"
    }

    private var footerText: String {
        switch viewModel.discoveryMode {
        case .active:
            return "主动扫描会给所选网卡临时添加常见 /24 网段地址，结束或停止后自动移除；使用 sudo 运行可以提高未知网段发现率。请使用隔离链路，避免在生产网络上探测。"
        case .passive:
            return "被动监听会读取本机 ARP 缓存，并在权限允许时监听 ARP/IPv4 流量；不会主动扫描，也不会修改网卡地址。请让 BMC 与本机发生通信以产生线索。"
        }
    }

    private func interfaceLabel(_ item: DHCPToolShared.NetworkInterface) -> String {
        "\(item.displayName) · \(item.systemInterfaceId) · \(item.ipv4Address.description)/\(prefixLength(for: item.subnetMask))"
    }

    private func prefixLength(for subnetMask: IPv4Address) -> Int {
        subnetMask.rawValue.nonzeroBitCount
    }
}
