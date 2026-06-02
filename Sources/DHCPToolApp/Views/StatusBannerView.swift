import SwiftUI
import DHCPToolAppCore
import DHCPToolShared

struct StatusBannerView: View {
    let status: ServiceStatus
    let message: String?

    var body: some View {
        let presentation = ServiceStatusPresentation(status: status)
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: presentation.symbolName)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(ModernUI.toneColor(presentation.tone))
                .frame(width: 30, height: 30)
                .background(ModernUI.toneColor(presentation.tone).opacity(0.12))
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(presentation.title)
                    .font(.headline)
                Text(message?.isEmpty == false ? message! : presentation.detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
        }
        .padding(12)
        .background(ModernUI.toneColor(presentation.tone).opacity(0.08))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(ModernUI.toneColor(presentation.tone).opacity(0.20), lineWidth: 1)
        }
    }
}
