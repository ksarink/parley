import MumbleCore
import SwiftUI

/// Settings › Identities › Server Certificates: the server certificates Parley remembers,
/// each removable from the trust store.
struct ServerCertificatesSheet: View {
    @Environment(AppModel.self) private var appModel
    @Environment(\.dismiss) private var dismiss
    @State private var certificates: [StoredServerCertificate] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Server Certificates").font(.headline)
            List {
                ForEach(certificates) { certificate in
                    row(certificate)
                }
                if certificates.isEmpty {
                    Text("No server certificates are stored yet.").foregroundStyle(.secondary)
                }
            }
            .listStyle(.bordered)
            .frame(minHeight: 260)

            Text("""
                Trusted by you: self-signed certificates you accepted. Remove one and Parley asks \
                again the next time you connect. Signed by an authority: remembered so that Parley \
                warns you if the server later presents a self-signed certificate instead.
                """)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 600, height: 440)
        .onAppear(perform: reload)
    }

    private func row(_ certificate: StoredServerCertificate) -> some View {
        HStack(alignment: .center, spacing: 10) {
            CertificateBadge(isSystemTrusted: certificate.kind == .signedByAuthority)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(certificate.address)
                    Text(certificate.kind == .signedByAuthority ? "Signed by an authority" : "Trusted by you")
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(.quaternary, in: .capsule)
                }
                Text(certificate.formattedFingerprint)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(certificate.formattedFingerprint)
            }
            Spacer()
            Button("Remove", systemImage: "trash", role: .destructive) {
                appModel.trustStore.forget(certificate)
                reload()
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
            .help("Remove from the trust store")
        }
        .padding(.vertical, 2)
        // Room for the overlay scroll bar, which would otherwise cover the remove button.
        .padding(.trailing, 14)
    }

    private func reload() {
        certificates = appModel.trustStore.storedCertificates()
    }
}
