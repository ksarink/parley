import MumbleCore
import SwiftUI

/// Shows the connect form, or the server once a connection is active.
struct RootView: View {
    @Environment(AppModel.self) private var appModel
    @State private var form = ConnectForm.load()
    @State private var untrusted: UntrustedCertificate?

    var body: some View {
        Group {
            if let connection = appModel.connection,
               connection.state.isActive || connection.state == .idle || appModel.reconnect != nil {
                ServerView(connection: connection)
            } else {
                StartView(form: $form, error: disconnectMessage) {
                    form.save()
                    Task { await appModel.connect(form) }
                }
            }
        }
        .onChange(of: appModel.connection?.state) { _, state in
            if case .disconnected(.untrustedCertificate(let info)) = state {
                untrusted = UntrustedCertificate(certificate: info, previous: appModel.trustStore.previousTrust(for: info))
            }
        }
        .sheet(item: $untrusted) { untrusted in
            let certificate = untrusted.certificate
            TrustCertificateSheet(certificate: certificate, previous: untrusted.previous) { decision in
                self.untrusted = nil
                switch decision {
                case .trust: Task { await appModel.trustAndReconnect(certificate, form: form) }
                case .allowOnce: Task { await appModel.allowOnceAndReconnect(certificate, form: form) }
                case .cancel: break
                }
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

/// A rejected server certificate, with what was trusted for the server before.
struct UntrustedCertificate: Identifiable {
    let certificate: ServerCertificateInfo
    let previous: PreviousServerTrust
    var id: String { certificate.sha256Fingerprint }
}

/// Asks whether to accept a server certificate macOS does not trust. A plain question on
/// first use (self-signed certificates are normal for Mumble); a prominent warning when it
/// replaces a certificate that was trusted before, which is what an attacker in the middle
/// would present.
struct TrustCertificateSheet: View {
    enum Decision { case trust, allowOnce, cancel }

    let certificate: ServerCertificateInfo
    let previous: PreviousServerTrust
    let onDecision: (Decision) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if previous.isChange {
                changedWarning
            } else {
                Label("Unknown Server Certificate", systemImage: "lock.trianglebadge.exclamationmark")
                    .font(.headline)
                Text("""
                \(certificate.host) presents a certificate that is not signed by a trusted authority. \
                This is normal for most Mumble servers. Only continue if you expect this server.
                """)
                .fixedSize(horizontal: false, vertical: true)
            }
            fingerprints
            buttons
        }
        .padding(20)
        .frame(width: previous.isChange ? 500 : 440)
    }

    private var changedWarning: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "exclamationmark.octagon.fill")
                    .font(.system(size: 40))
                    .foregroundStyle(.red)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("The Server Certificate Has Changed")
                        .font(.title2.bold())
                    Text("This connection might not be secure.")
                        .font(.headline)
                        .foregroundStyle(.red)
                }
            }
            Text(changeExplanation)
                .fixedSize(horizontal: false, vertical: true)
            Text("""
            Someone may be intercepting the connection to read or change what you say and \
            write. We recommend that you disconnect and confirm the change with the server's \
            administrator before you continue.
            """)
            .fontWeight(.semibold)
            .fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading) // as wide as the sheet
        .background(.red.opacity(0.1), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.red.opacity(0.6), lineWidth: 1))
    }

    private var changeExplanation: String {
        switch previous {
        case .systemTrusted:
            """
            \(certificate.host) used to present a certificate signed by a trusted authority. \
            Now it presents one that is not signed by any trusted authority.
            """
        case .userTrusted, .none:
            """
            \(certificate.host) presents a different certificate from the one you trusted before, \
            and the new one is not signed by a trusted authority.
            """
        }
    }

    private var fingerprints: some View {
        VStack(alignment: .leading, spacing: 8) {
            fingerprint(previous.isChange ? "New SHA-256 fingerprint" : "SHA-256 fingerprint", certificate.formattedFingerprint)
            switch previous {
            case .systemTrusted(let old), .userTrusted(let old):
                fingerprint("Previous SHA-256 fingerprint", ServerCertificateInfo.format(fingerprint: old))
            case .none:
                EmptyView()
            }
        }
    }

    private func fingerprint(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(Self.twoLines(value))
                .font(.caption.monospaced())
                .textSelection(.enabled)
                .fixedSize()
        }
    }

    /// `AA:BB:…` split into lines of 16 bytes (two for SHA-256), so it fits the sheet and
    /// the halves are easy to compare.
    private static func twoLines(_ fingerprint: String) -> String {
        let bytes = fingerprint.split(separator: ":")
        return stride(from: 0, to: bytes.count, by: 16).map { start in
            bytes[start..<min(start + 16, bytes.count)].joined(separator: ":")
        }.joined(separator: "\n")
    }

    @ViewBuilder private var buttons: some View {
        HStack {
            if previous.isChange {
                // Disconnecting is the safe choice, so it is the default (Return) button.
                Button("Allow Once") { onDecision(.allowOnce) }
                    .help("Connect this time without saving the new certificate. The next connection warns again.")
                Button("Trust New Certificate and Connect") { onDecision(.trust) }
                    .help("Replace the previously trusted certificate with this one.")
                Spacer()
                Button("Disconnect") { onDecision(.cancel) }
                    .keyboardShortcut(.defaultAction)
                    .background {
                        // Escape disconnects too (a button takes only one shortcut).
                        Button("") { onDecision(.cancel) }
                            .keyboardShortcut(.cancelAction)
                            .opacity(0)
                            .accessibilityHidden(true)
                    }
            } else {
                Spacer()
                Button("Cancel", role: .cancel) { onDecision(.cancel) }
                    .keyboardShortcut(.cancelAction)
                Button("Trust and Connect") { onDecision(.trust) }
                    .keyboardShortcut(.defaultAction)
            }
        }
    }
}
