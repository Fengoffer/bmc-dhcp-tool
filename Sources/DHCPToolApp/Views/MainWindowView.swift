import AppKit
import SwiftUI
import DHCPToolAppCore
import DHCPToolShared

struct MainWindowView: View {
    @ObservedObject var viewModel: AppViewModel
    @ObservedObject var discoveryViewModel: DiscoveryViewModel
    @State private var selectedSection: Section = .dhcp
    private let browserOpener = BrowserOpener()

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            HStack(spacing: 0) {
                sidebar
                    .frame(width: 264)
                Divider()
                Group {
                    switch selectedSection {
                    case .dhcp:
                        dhcpWorkspace
                    case .discovery:
                        DiscoveryView(viewModel: discoveryViewModel)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(ModernUI.windowBackground)
    }

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("DHCP 工具")
                    .font(.title3.weight(.semibold))
                Text("BMC 直连地址分配与发现")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            HeaderStatusIndicator(presentation: ServiceStatusPresentation(status: viewModel.status))
            Button(viewModel.primaryButtonTitle) {
                Task { await viewModel.handlePrimaryButton() }
            }
            .buttonStyle(.borderedProminent)
            .disabled(!viewModel.canUsePrimaryButton)
            .keyboardShortcut(.return, modifiers: [.command])
            .accessibilityLabel(Text(viewModel.primaryButtonTitle))
            .accessibilityIdentifier("primary-dhcp-button")
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 8) {
                sectionButton(.dhcp, title: "DHCP 分配", subtitle: "给 BMC 自动分配地址", systemImage: "network")
                sectionButton(.discovery, title: "IP 探测", subtitle: "发现固定地址 BMC", systemImage: "scope")
            }

            sidebarGroup(title: "现场步骤", systemImage: "checklist") {
                ForEach(viewModel.fieldGuideSteps) { step in
                    HStack(alignment: .top, spacing: 9) {
                        Circle()
                            .fill(fieldGuideColor(step.state))
                            .frame(width: 7, height: 7)
                            .padding(.top, 6)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(step.title)
                                .font(.callout.weight(.medium))
                            Text(step.detail)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                }
            }

            maintenancePanel

            Spacer()
        }
        .padding(16)
        .background {
            AppVisualEffect(material: .sidebar)
            ModernUI.sidebarBackgroundWash
        }
    }

    private var maintenancePanel: some View {
        sidebarGroup(title: "维护", systemImage: "wrench.and.screwdriver") {
            MaintenanceActionRow(
                title: "导出诊断包",
                subtitle: "保存当前网卡、租约与日志",
                systemImage: "square.and.arrow.up",
                tint: ModernUI.tint,
                isEnabled: true
            ) {
                viewModel.exportDiagnostics()
            }

            MaintenanceActionRow(
                title: "修复后台服务",
                subtitle: "重新注册 DHCP 后台组件",
                systemImage: "cross.case",
                tint: ModernUI.tint,
                isEnabled: viewModel.canRepairHelper
            ) {
                Task { await viewModel.repairHelper() }
            }

            MaintenanceActionRow(
                title: "重置配置",
                subtitle: "恢复网卡与地址池默认值",
                systemImage: "arrow.counterclockwise",
                tint: ModernUI.cyan,
                isEnabled: viewModel.canEditConfiguration
            ) {
                viewModel.resetConfiguration()
            }

            MaintenanceActionRow(
                title: "清空租约记录",
                subtitle: "仅手动清空 App 内保留租约",
                systemImage: "list.bullet.rectangle.portrait",
                tint: ModernUI.cyan,
                isEnabled: !viewModel.leases.isEmpty
            ) {
                viewModel.clearLeases()
            }

            Divider()
                .padding(.vertical, 2)

            MaintenanceActionRow(
                title: "卸载后台服务",
                subtitle: "移除已安装的辅助服务",
                systemImage: "trash",
                tint: .red,
                isEnabled: viewModel.canUninstallHelper
            ) {
                Task { await viewModel.uninstallHelper() }
            }
        }
    }

    private func sidebarGroup<Content: View>(
        title: String,
        systemImage: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label {
                Text(title)
                    .font(.headline)
            } icon: {
                Image(systemName: systemImage)
                    .foregroundStyle(ModernUI.tint)
            }

            VStack(alignment: .leading, spacing: 8) {
                content()
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 8)
    }

    private func sectionButton(_ section: Section, title: String, subtitle: String, systemImage: String) -> some View {
        Button {
            selectedSection = section
        } label: {
            HStack(spacing: 10) {
                Image(systemName: systemImage)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(selectedSection == section ? .white : ModernUI.tint)
                    .frame(width: 34, height: 34)
                    .background(selectedSection == section ? ModernUI.tint : ModernUI.tint.opacity(0.12))
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.callout.weight(.semibold))
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(selectedSection == section ? .white.opacity(0.80) : .secondary)
                }
                Spacer()
            }
            .padding(10)
            .foregroundStyle(selectedSection == section ? .white : .primary)
            .background {
                if selectedSection == section {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(ModernUI.tint)
                } else {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(ModernUI.sidebarFill)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(selectedSection == section ? Color.clear : ModernUI.sidebarStroke, lineWidth: 1)
            }
            .shadow(color: selectedSection == section ? ModernUI.tint.opacity(0.18) : .clear, radius: 8, x: 0, y: 4)
        }
        .buttonStyle(.plain)
    }

    private var dhcpWorkspace: some View {
        VStack(spacing: 12) {
            compactConfigurationPanel
            leasePanel
                .layoutPriority(1)
            logPanel
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var compactConfigurationPanel: some View {
        ModernPanel {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .center, spacing: 12) {
                    Label("网络与 DHCP 配置", systemImage: "slider.horizontal.3")
                        .font(.headline)
                    ModernIconButton("刷新网卡", systemImage: "arrow.clockwise") {
                        Task { try? await viewModel.refreshInterfaces() }
                    }
                    .controlSize(.small)
                    Spacer(minLength: 8)
                    if let selected = viewModel.selectedInterface {
                        summaryChip("本机 IP", selected.ipv4Address.description, systemImage: "cable.connector", tint: ModernUI.tint)
                    } else {
                        summaryChip("本机 IP", "未选择", systemImage: "cable.connector", tint: .secondary)
                    }

                    summaryChip("已分配", "\(viewModel.leases.count) 台", systemImage: "number.square", tint: ModernUI.cyan)
                    summaryChip("预检", viewModel.preflightStatusText, systemImage: "shield.checkered", tint: .green)
                }

                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .top, spacing: 12) {
                        configurationPicker
                            .frame(width: 310)
                        configurationField("起始地址", text: $viewModel.startIPText, placeholder: "10.10.10.101")
                            .frame(width: 160)
                        configurationField("结束地址", text: $viewModel.endIPText, placeholder: "10.10.10.254")
                            .frame(width: 160)
                        Spacer(minLength: 0)
                    }
                    HStack(alignment: .top, spacing: 12) {
                        configurationField("子网掩码", text: $viewModel.subnetMaskText, placeholder: "255.255.255.0")
                            .frame(width: 160)
                        configurationField("网关", text: $viewModel.gatewayText, placeholder: "10.10.10.100")
                            .frame(width: 160)
                        configurationField("DNS", text: $viewModel.dnsText, placeholder: "10.10.10.100, 8.8.8.8")
                            .frame(width: 260)
                        Spacer(minLength: 0)
                    }
                }

                HStack(spacing: 8) {
                    Image(systemName: viewModel.errorMessage == nil ? "checkmark.seal" : "exclamationmark.triangle")
                        .foregroundStyle(viewModel.errorMessage == nil ? .green : .orange)
                    Text(viewModel.poolRangeText)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                }

                HStack(spacing: 8) {
                    Text("DHCP 租期")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("0", value: $viewModel.leaseDurationMinutes, format: .number)
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 76)
                        .disabled(!viewModel.canEditConfiguration)
                    Text("分钟")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    Toggle(isOn: $viewModel.autoStartOnInterfaceAttach) {
                        Text("插入有线网卡自动启用")
                            .font(.callout)
                    }
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .help("默认开启。仅当新插入的有线网卡被选中时，才会在该网卡上自动启动 DHCP。")
                }
                .help("0 表示网线断开立即释放服务端租约，在线时向设备发送 60 分钟租期。填 5 则保留地址 5 分钟，重新接入并确认是原设备后再保留 5 分钟。设备端的租期在 DHCP 续租时更新。")
            }
        }
    }

    private var configurationPicker: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("网络接口")
                .font(.caption)
                .foregroundStyle(.secondary)
            Picker("网络接口", selection: $viewModel.selectedInterface) {
                if let bound = viewModel.selectedInterface, !viewModel.canEditConfiguration,
                   !viewModel.interfaces.contains(bound) {
                    Text(interfaceLabel(bound) + "（等待恢复）").tag(Optional(bound))
                } else if viewModel.interfaces.isEmpty {
                    Text("未检测到有线网卡").tag(Optional<DHCPToolShared.NetworkInterface>.none)
                } else if viewModel.selectedInterface == nil {
                    Text("等待上次使用的网卡或选择其他接口").tag(Optional<DHCPToolShared.NetworkInterface>.none)
                }
                ForEach(viewModel.interfaces) { item in
                    Text(interfaceLabel(item)).tag(Optional(item))
                }
            }
            .labelsHidden()
            .frame(maxWidth: .infinity, alignment: .leading)
            .disabled(!viewModel.canEditConfiguration)
        }
    }

    private func summaryChip(_ title: String, _ value: String, systemImage: String, tint: Color) -> some View {
        HStack(spacing: 6) {
            Image(systemName: systemImage)
                .foregroundStyle(tint)
            Text(title)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.system(.caption, design: .monospaced))
                .foregroundStyle(.primary)
        }
        .font(.caption)
        .lineLimit(1)
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(tint.opacity(0.10))
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }

    private func configurationField(_ title: String, text: Binding<String>, placeholder: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
            TextField(placeholder, text: text)
                .textFieldStyle(.roundedBorder)
                .font(.system(.callout, design: .monospaced))
                .controlSize(.regular)
                .disabled(!viewModel.canEditConfiguration)
                .onSubmit {
                    viewModel.recalculatePool()
                }
                .onChange(of: text.wrappedValue) { _ in
                    viewModel.recalculatePool()
                }
        }
    }

    private func interfaceLabel(_ item: DHCPToolShared.NetworkInterface) -> String {
        "\(item.displayName) · \(item.systemInterfaceId) · \(item.ipv4Address.description)/\(prefixLength(for: item.subnetMask))"
    }

    private func prefixLength(for subnetMask: IPv4Address) -> Int {
        subnetMask.rawValue.nonzeroBitCount
    }

    private var leasePanel: some View {
        ModernPanel {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Label("已分配的 BMC 地址", systemImage: "list.bullet.rectangle")
                        .font(.headline)
                    Text("核心列表")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(ModernUI.tint)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(ModernUI.tint.opacity(0.10))
                        .clipShape(Capsule())
                    Text("交换机场景下可集中观察多台服务器")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("\(viewModel.leases.count) 台设备")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(.secondary)
                }

                if viewModel.leases.isEmpty {
                    emptyLeaseState
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .frame(minHeight: 300)
                } else {
                    LeaseTableView(leases: viewModel.leases) { address in
                        if let url = browserOpener.url(for: address) {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .frame(minHeight: 300, maxHeight: .infinity)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var emptyLeaseState: some View {
        VStack(spacing: 10) {
            Image(systemName: "server.rack")
                .font(.system(size: 32, weight: .semibold))
                .foregroundStyle(ModernUI.tint.opacity(0.55))
                .frame(width: 58, height: 58)
                .background(ModernUI.tint.opacity(0.10))
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            Text("等待 BMC 获取地址")
                .font(.headline)
            Text("启动 DHCP 后，已分配的服务器 BMC 地址会显示在这里。")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color.primary.opacity(0.025))
        }
    }

    private var logPanel: some View {
        ModernPanel {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Label("运行日志", systemImage: "terminal")
                        .font(.headline)
                    Spacer()
                    Text("最近 40 条")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let diagnosticsExportMessage = viewModel.diagnosticsExportMessage {
                    Text(diagnosticsExportMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                if viewModel.logs.isEmpty {
                    HStack(spacing: 8) {
                        Image(systemName: "text.alignleft")
                        Text("暂无运行日志")
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(Color.primary.opacity(0.025))
                    }
                } else {
                    List(viewModel.logs.prefix(40), id: \.self) { log in
                        Text(log)
                            .font(.system(.caption, design: .monospaced))
                            .lineLimit(1)
                            .textSelection(.enabled)
                    }
                    .frame(maxHeight: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }
        }
        .frame(height: 112)
    }

    private func fieldGuideColor(_ state: FieldGuideStep.State) -> Color {
        switch state {
        case .passed:
            return .green
        case .warning:
            return .orange
        case .failed:
            return .red
        case .pending:
            return .secondary
        }
    }
}

private enum Section {
    case dhcp
    case discovery
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}

private struct HeaderStatusIndicator: View {
    let presentation: ServiceStatusPresentation

    var body: some View {
        HStack(spacing: 7) {
            Circle()
                .fill(ModernUI.toneColor(presentation.tone))
                .frame(width: 8, height: 8)
            Text(presentation.title)
                .font(.callout.weight(.medium))
                .foregroundStyle(.secondary)
        }
        .lineLimit(1)
        .accessibilityLabel("服务状态：\(presentation.title)")
    }
}

private struct MaintenanceActionRow: View {
    let title: String
    let subtitle: String
    let systemImage: String
    let tint: Color
    let isEnabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: systemImage)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(isEnabled ? tint : .secondary)
                    .frame(width: 28, height: 28)
                    .background((isEnabled ? tint : Color.secondary).opacity(0.10))
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(isEnabled ? .primary : .secondary)
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 0)

                Image(systemName: "chevron.right")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .padding(.horizontal, 8)
            .padding(.vertical, 7)
            .background {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(isEnabled ? Color.primary.opacity(0.035) : Color.clear)
            }
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.55)
    }
}
