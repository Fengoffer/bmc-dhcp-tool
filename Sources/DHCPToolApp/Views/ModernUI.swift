import AppKit
import SwiftUI
import DHCPToolAppCore

enum ModernUI {
    static let windowBackground = Color(nsColor: .windowBackgroundColor)
    static let panelBackground = Color(nsColor: .controlBackgroundColor)
    static let softBackground = Color(nsColor: .textBackgroundColor)
    static let stroke = Color.primary.opacity(0.10)
    static let sidebarStroke = Color.primary.opacity(0.10)
    static let sidebarFill = Color.primary.opacity(0.045)
    static let sidebarBackgroundWash = Color(nsColor: .windowBackgroundColor).opacity(0.62)
    static let tint = Color(red: 0.13, green: 0.39, blue: 0.88)
    static let cyan = Color(red: 0.05, green: 0.62, blue: 0.72)
    static let spacing: CGFloat = 14

    static func toneColor(_ tone: PresentationTone) -> Color {
        switch tone {
        case .neutral:
            return .secondary
        case .progress:
            return .orange
        case .success:
            return .green
        case .warning:
            return .orange
        case .danger:
            return .red
        }
    }
}

struct AppVisualEffect: NSViewRepresentable {
    var material: NSVisualEffectView.Material
    var blendingMode: NSVisualEffectView.BlendingMode = .withinWindow

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = blendingMode
        view.state = .active
        view.isEmphasized = false
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
        nsView.blendingMode = blendingMode
        nsView.state = .active
        nsView.isEmphasized = false
    }
}

enum ModernPanelStyle {
    case solid
    case sidebar
}

struct ModernPanel<Content: View>: View {
    let title: String?
    let systemImage: String?
    let style: ModernPanelStyle
    @ViewBuilder var content: Content

    init(
        title: String? = nil,
        systemImage: String? = nil,
        style: ModernPanelStyle = .solid,
        @ViewBuilder content: () -> Content
    ) {
        self.title = title
        self.systemImage = systemImage
        self.style = style
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let title {
                Label {
                    Text(title)
                        .font(.headline)
                } icon: {
                    if let systemImage {
                        Image(systemName: systemImage)
                            .foregroundStyle(ModernUI.tint)
                    }
                }
            }
            content
        }
        .padding(14)
        .background {
            panelBackground
        }
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(panelStroke, lineWidth: 1)
        }
        .shadow(color: shadowColor, radius: style == .sidebar ? 8 : 0, x: 0, y: 4)
    }

    @ViewBuilder
    private var panelBackground: some View {
        switch style {
        case .solid:
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(ModernUI.panelBackground)
        case .sidebar:
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(ModernUI.sidebarFill)
        }
    }

    private var panelStroke: Color {
        switch style {
        case .solid:
            return ModernUI.stroke
        case .sidebar:
            return ModernUI.sidebarStroke
        }
    }

    private var shadowColor: Color {
        switch style {
        case .solid:
            return .clear
        case .sidebar:
            return .clear
        }
    }
}

struct StatusPill: View {
    let presentation: ServiceStatusPresentation

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: presentation.symbolName)
                .font(.system(size: 12, weight: .semibold))
            Text(presentation.title)
                .font(.callout.weight(.semibold))
        }
        .foregroundStyle(ModernUI.toneColor(presentation.tone))
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(ModernUI.toneColor(presentation.tone).opacity(0.12))
        .clipShape(Capsule())
    }
}

struct MetricTile: View {
    let title: String
    let value: String
    let systemImage: String
    var tint: Color = ModernUI.tint

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: systemImage)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 28, height: 28)
                .background(tint.opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(value)
                    .font(.system(.callout, design: .monospaced))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(ModernUI.softBackground.opacity(0.70))
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

struct ModernIconButton: View {
    let title: String
    let systemImage: String
    let role: ButtonRole?
    let action: () -> Void

    init(_ title: String, systemImage: String, role: ButtonRole? = nil, action: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.role = role
        self.action = action
    }

    var body: some View {
        Button(role: role, action: action) {
            Label(title, systemImage: systemImage)
        }
    }
}
