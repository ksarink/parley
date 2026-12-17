import AppKit
import MumbleCore
import SwiftUI
import UniformTypeIdentifiers

/// Settings › Identities › Export: tick the identities and server certificates to export.
/// One identity alone becomes a `.p12`, certificates alone a `.json`, anything more a zip.
struct IdentityExportSheet: View {
    let preselected: Set<UUID>
    let onDone: () -> Void
    @Environment(AppModel.self) private var appModel
    @State private var identityIDs: Set<UUID> = []
    @State private var certificateIDs: Set<String> = []
    @State private var certificates: [StoredServerCertificate] = []
    @State private var password = ""
    @State private var confirmation = ""
    @State private var errorMessage: String?

    private var identities: IdentitiesModel { appModel.identities }
    private var format: IdentitiesModel.BackupFormat? {
        .init(identities: identityIDs.count, certificates: certificateIDs.count)
    }
    private var passwordsMatch: Bool { password == confirmation }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Export").font(.headline)
            HStack(alignment: .top, spacing: 16) {
                checklist("Identities", items: identities.entries, selection: $identityIDs) { entry in
                    Text(entry.name)
                }
                checklist("Server Certificates", items: certificates, selection: $certificateIDs) { certificate in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(certificate.address)
                        Text(certificate.kind == .trustedByUser ? "Trusted by you" : "Signed by an authority")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            if !identityIDs.isEmpty {
                Text("""
                    One password protects every exported identity. Leave it empty for no password \
                    (desktop Mumble's default); anyone with the file can then use the identities.
                    """)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                HStack {
                    SecureField("Password (optional)", text: $password)
                    SecureField("Repeat password", text: $confirmation)
                }
                if !passwordsMatch, !confirmation.isEmpty {
                    Text("The passwords don't match.").font(.caption).foregroundStyle(.red)
                }
            }
            HStack {
                Text(summary).font(.caption).foregroundStyle(.secondary)
                Spacer()
                if identities.isWorking { ProgressView().controlSize(.small) }
                Button("Cancel", role: .cancel, action: onDone)
                    .keyboardShortcut(.cancelAction)
                Button("Export…", action: export)
                    .keyboardShortcut(.defaultAction)
                    .disabled(format == nil || !passwordsMatch || identities.isWorking)
            }
        }
        .padding(20)
        .frame(width: 560)
        .onAppear {
            identityIDs = preselected
            certificates = appModel.trustStore.storedCertificates()
        }
        .alert("Export Failed", isPresented: Binding { errorMessage != nil } set: { if !$0 { errorMessage = nil } }) {
            Button("OK") {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private var summary: String {
        switch format {
        case nil: "Tick what to export."
        case .pkcs12: "Creates one .p12 file."
        case .certificates: "Creates one certificates file (.json)."
        case .archive: "Creates a zip with \(identityIDs.count + (certificateIDs.isEmpty ? 0 : 1)) files."
        }
    }

    /// A titled list of checkboxes with an All/None switch.
    private func checklist<Item: Identifiable, Row: View>(
        _ title: String, items: [Item], selection: Binding<Set<Item.ID>>, @ViewBuilder row: @escaping (Item) -> Row
    ) -> some View where Item.ID: Hashable {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.subheadline.weight(.semibold))
                Spacer()
                Button(selection.wrappedValue.count == items.count ? "None" : "All") {
                    selection.wrappedValue = selection.wrappedValue.count == items.count ? [] : Set(items.map(\.id))
                }
                .buttonStyle(.link)
                .disabled(items.isEmpty)
            }
            List(items) { item in
                Toggle(isOn: Binding {
                    selection.wrappedValue.contains(item.id)
                } set: { isOn in
                    if isOn { selection.wrappedValue.insert(item.id) } else { selection.wrappedValue.remove(item.id) }
                }) {
                    row(item)
                }
                .toggleStyle(.checkbox)
            }
            .listStyle(.bordered)
            .frame(height: 180)
            .overlay {
                if items.isEmpty { Text("None").foregroundStyle(.secondary) }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func export() {
        guard let format else { return }
        let ids = identities.entries.map(\.id).filter(identityIDs.contains) // in the list's order
        let chosen = certificates.filter { certificateIDs.contains($0.id) }
        let panel = NSSavePanel()
        switch format {
        case .pkcs12:
            panel.allowedContentTypes = [.pkcs12]
            panel.nameFieldStringValue = "\(identities.name(of: ids.first) ?? "Identity").p12"
        case .certificates:
            panel.allowedContentTypes = [.json]
            panel.nameFieldStringValue = IdentityBackup.certificatesFileName
        case .archive:
            panel.allowedContentTypes = [.zip]
            panel.nameFieldStringValue = "Parley Identities \(Date.now.formatted(.iso8601.year().month().day())).zip"
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let password = password
        Task {
            do {
                try await identities.exportBackup(identityIDs: ids, certificates: chosen, password: password, to: url)
                onDone()
            } catch {
                errorMessage = "\(error)"
            }
        }
    }
}

/// Settings › Identities › Import: one or several `.zip`, `.p12` or certificates `.json` files.
/// New identities are added (ones already here are skipped); server certificates are added or
/// replace the stored one for the same server, none are removed. Files are tried without a
/// password first; then the user is asked once, and that password is used for all of them.
struct IdentityImport: ViewModifier {
    @Binding var isStarted: Bool
    @Environment(AppModel.self) private var appModel
    @State private var waiting: [IdentityBackup.Identity] = []
    @State private var password = ""
    @State private var passwordWasWrong = false
    @State private var asksPassword = false
    @State private var report = ImportReport()
    @State private var showsReport = false

    func body(content: Content) -> some View {
        content
            .onChange(of: isStarted) { _, started in
                guard started else { return }
                isStarted = false
                // After the menu or button has finished, or the panel can end up behind it.
                DispatchQueue.main.async { chooseFiles() }
            }
            .sheet(isPresented: $asksPassword) { passwordSheet }
            .alert("Import", isPresented: $showsReport) {
                Button("OK") {}
            } message: {
                Text(report.text)
            }
    }

    private var passwordSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Password").font(.headline)
            Text(passwordWasWrong
                 ? "That password is wrong for \(waiting.count == 1 ? "this identity" : "these identities"). Try again."
                 : "\(waiting.map(\.name).formatted(.list(type: .and))) \(waiting.count == 1 ? "is" : "are") protected with a password.")
                .font(.callout)
                .foregroundStyle(passwordWasWrong ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                .fixedSize(horizontal: false, vertical: true)
            SecureField("Password", text: $password)
            HStack {
                Spacer()
                Button("Skip", role: .cancel) {
                    asksPassword = false
                    report.skipped += waiting.map(\.name)
                    waiting = []
                    password = ""
                    finish()
                }
                .keyboardShortcut(.cancelAction)
                Button("Import") {
                    asksPassword = false
                    let entered = password
                    password = ""
                    Task { await importIdentities(waiting, password: entered) }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 360)
    }

    private func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.zip, .pkcs12, .json]
        panel.allowsMultipleSelection = true
        panel.message = "Choose identities (.p12), a server certificates file (.json) or a Parley backup (.zip)."
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        let urls = panel.urls
        report = ImportReport()
        Task {
            do {
                let contents = try await IdentitiesModel.readBackup(urls)
                report.unreadable = contents.skipped
                if !contents.certificates.isEmpty {
                    let (added, updated) = appModel.trustStore.importCertificates(contents.certificates)
                    report.certificatesAdded = added
                    report.certificatesUpdated = updated
                    report.certificatesUnchanged = contents.certificates.count - added - updated
                }
                // Desktop Mumble exports without a password by default: try that first.
                await importIdentities(contents.identities, password: "", isFirstTry: true)
            } catch {
                report.unreadable.append(String(describing: error))
                finish()
            }
        }
    }

    private func importIdentities(_ identities: [IdentityBackup.Identity], password: String, isFirstTry: Bool = false) async {
        var stillLocked: [IdentityBackup.Identity] = []
        for outcome in await appModel.identities.importIdentities(identities, password: password) {
            switch outcome {
            case .imported(let name): report.imported.append(name)
            case .alreadyPresent(let name): report.alreadyPresent.append(name)
            case .needsPassword(let identity): stillLocked.append(identity)
            case .failed(let name, let reason): report.unreadable.append("\(name): \(reason)")
            }
        }
        if stillLocked.isEmpty {
            finish()
        } else {
            waiting = stillLocked
            passwordWasWrong = !isFirstTry
            asksPassword = true
        }
    }

    private func finish() {
        showsReport = !report.isEmpty
    }
}

/// What an import did, for the closing summary.
private struct ImportReport {
    var imported: [String] = []
    var alreadyPresent: [String] = []
    var skipped: [String] = []
    var unreadable: [String] = []
    var certificatesAdded = 0
    var certificatesUpdated = 0
    var certificatesUnchanged = 0

    var isEmpty: Bool {
        imported.isEmpty && alreadyPresent.isEmpty && skipped.isEmpty && unreadable.isEmpty
            && certificatesAdded + certificatesUpdated + certificatesUnchanged == 0
    }

    var text: String {
        var lines: [String] = []
        func names(_ list: [String]) -> String { list.formatted(.list(type: .and)) }
        if !imported.isEmpty { lines.append("Imported: \(names(imported)).") }
        if !alreadyPresent.isEmpty { lines.append("Already here, not imported again: \(names(alreadyPresent)).") }
        if !skipped.isEmpty { lines.append("Skipped (no password): \(names(skipped)).") }
        if certificatesAdded + certificatesUpdated + certificatesUnchanged > 0 {
            lines.append("""
                Server certificates: \(certificatesAdded) added, \(certificatesUpdated) replaced, \
                \(certificatesUnchanged) unchanged.
                """)
        }
        if !unreadable.isEmpty { lines.append("Not imported:\n" + unreadable.joined(separator: "\n")) }
        return lines.joined(separator: "\n\n")
    }
}
