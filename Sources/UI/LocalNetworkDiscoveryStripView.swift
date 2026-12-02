import SwiftUI

struct LocalNetworkDiscoveryStripView: View {
    @StateObject private var discovery = LocalNetworkDiscoveryService()
    let onSelectURL: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("局域网 Bonjour 自动发现", systemImage: "bonjour")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button(discovery.isScanning ? "停止扫描" : "扫描局域网 NAS") {
                    if discovery.isScanning {
                        discovery.stop()
                    } else {
                        discovery.start()
                    }
                }
                .font(.caption.weight(.medium))
            }

            if discovery.services.isEmpty && discovery.isScanning {
                HStack(spacing: 6) {
                    ProgressView()
                        .controlSize(.small)
                    Text("正在搜索同网段 WebDAV / Alist / Emby 服务…")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            } else if !discovery.services.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(discovery.services) { svc in
                            Button {
                                onSelectURL(svc.suggestedURL)
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(svc.name)
                                        .font(.caption.weight(.semibold))
                                    Text(svc.typeBadge)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
        }
        .onDisappear {
            discovery.stop()
        }
    }
}
