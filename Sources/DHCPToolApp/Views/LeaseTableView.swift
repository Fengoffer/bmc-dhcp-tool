import AppKit
import SwiftUI
import DHCPToolAppCore
import DHCPToolShared

struct LeaseTableView: View {
    let leases: [DHCPLease]
    let openAddress: (IPv4Address) -> Void
    private let vendorLookup = VendorLookup()

    var body: some View {
        Table(leases) {
            TableColumn("分配 IP") { lease in
                Text(lease.assignedAddress.description)
                    .font(.system(.callout, design: .monospaced))
            }
            .width(min: 104, ideal: 116, max: 132)
            TableColumn("厂商") { lease in
                Text(vendorLookup.vendorName(for: lease.clientMacAddress))
            }
            .width(min: 96, ideal: 112, max: 150)
            TableColumn("BMC 类型") { lease in
                Text(lease.bmcHint ?? "-")
            }
            .width(min: 76, ideal: 88, max: 120)
            TableColumn("MAC 地址") { lease in
                Text(lease.clientMacAddress)
                    .font(.system(.callout, design: .monospaced))
            }
            .width(min: 132, ideal: 142, max: 160)
            TableColumn("主机名") { lease in
                Text(lease.hostName ?? "-")
            }
            .width(min: 88, ideal: 110, max: 160)
            TableColumn("Vendor 标识") { lease in
                Text(lease.vendorClassIdentifier ?? "-")
            }
            .width(min: 110, ideal: 128, max: 190)
            TableColumn("时间") { lease in
                Text(lease.assignedAt, style: .time)
                    .help("分配于 \(lease.assignedAt.formatted(date: .abbreviated, time: .standard))，服务端保留至 \(lease.expiresAt.formatted(date: .abbreviated, time: .standard))")
            }
            .width(min: 64, ideal: 72, max: 90)
            TableColumn("操作") { lease in
                HStack(spacing: 8) {
                    Button {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(lease.assignedAddress.description, forType: .string)
                    } label: {
                        Image(systemName: "doc.on.doc")
                    }
                    .help("复制 IP 地址")
                    Button {
                        openAddress(lease.assignedAddress)
                    } label: {
                        Image(systemName: "safari")
                    }
                    .help("在浏览器打开")
                }
                .buttonStyle(.borderless)
            }
            .width(min: 62, ideal: 72, max: 82)
        }
        .font(.callout)
    }
}
