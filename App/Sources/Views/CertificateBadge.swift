import MumbleCore
import SwiftUI

/// Whether a server's certificate is signed by an authority macOS trusts (e.g. Let's Encrypt)
/// or not (e.g. self-signed: Parley asks before connecting). Ordinary text colour when all is
/// well, orange when not, so only a problem stands out; red when it replaced a certificate
/// that was trusted before. Used in the server lists and in Settings › Identities › Server
/// Certificates.
struct CertificateBadge: View {
    let isSystemTrusted: Bool
    var isChanged = false

    var body: some View {
        Image(systemName: isChanged ? "exclamationmark.shield.fill" : isSystemTrusted ? "checkmark.shield.fill" : "shield.slash")
            .foregroundStyle(isChanged ? Color.red : isSystemTrusted ? .primary : .orange)
            .help(description)
            .accessibilityLabel(description)
    }

    private var description: String {
        if isChanged { return "Certificate changed: a different certificate was trusted before" }
        return isSystemTrusted ? "Certificate signed by a trusted authority" : "Certificate not signed by a trusted authority"
    }
}

extension TrustOnFirstUseStore {
    /// What was trusted before for a server whose current certificate is `certificate`, if
    /// that certificate replaced it and is not signed by a trusted authority (connecting would
    /// show the changed-certificate warning). `.none` otherwise.
    func certificateChange(of certificate: ServerCertificateDetails, host: String, port: UInt16) -> PreviousServerTrust {
        guard !certificate.isSystemTrusted else { return .none }
        let info = ServerCertificateInfo(
            host: host, port: port,
            sha256Fingerprint: certificate.fingerprint.replacingOccurrences(of: ":", with: "").lowercased(),
            isSystemTrusted: false
        )
        return previousTrust(for: info)
    }
}
