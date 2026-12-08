import MumbleCore
import SwiftUI

/// Shows the connect form, or the server once a connection is active.
struct RootView: View {
    @Environment(AppModel.self) private var appModel
    @State private var form = ConnectForm.load()
    @State private var untrusted: ServerCertificateInfo?

    var body: some View {
        Group {
            if let connection = appModel.connection,
               connection.state.isActive || connection.state == .idle || appModel.reconnect != nil {
                ServerView(connection: connection)
            } else {
                ConnectView(form: $form, error: disconnectMessage) {
                    form.save()
                    Task { await appModel.connect(form) }
                }
            }
        }
        .onChange(of: appModel.connection?.state) { _, state in
            if case .disconnected(.untrustedCertificate(let info)) = state { untrusted = info }
        }
        .sheet(item: $untrusted) { certificate in
            TrustCertificateSheet(certificate: certificate) {
                untrusted = nil
                Task { await appModel.trustAndReconnect(certificate, form: form) }
            } onCancel: {
                untrusted = nil
            }
        }
    }

    private var disconnectMessage: String? {
        guard case .disconnected(let reason) = appModel.connection?.state else { return appModel.identityError }
        switch reason {
        case .userRequested, .untrustedCertificate: return appModel.identityError
        default: return reason.description
        }
    }
}

extension ServerCertificateInfo: @retroactive Identifiable {
    public var id: String { sha256Fingerprint }
}

struct TrustCertificateSheet: View {
    let certificate: ServerCertificateInfo
    let onTrust: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label("Unknown Server Certificate", systemImage: "lock.trianglebadge.exclamationmark")
                .font(.headline)
            Text("""
            \(certificate.host) presents a certificate that is not signed by a trusted authority. \
            This is normal for most Mumble servers. Only continue if you expect this server.
            """)
            .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 4) {
                Text("SHA-256 fingerprint").font(.caption).foregroundStyle(.secondary)
                Text(certificate.formattedFingerprint)
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Trust and Connect", action: onTrust)
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}
