import AppKit
import ApplicationServices
import MumbleCore
import SwiftUI
import UniformTypeIdentifiers

/// Parley › Settings… (⌘,).
struct SettingsView: View {
    var body: some View {
        TabView {
            Tab("Audio", systemImage: "speaker.wave.2") { AudioSettingsTab() }
            Tab("Shortcuts", systemImage: "keyboard") { ShortcutsTab() }
            Tab("Certificate", systemImage: "person.text.rectangle") { CertificateTab() }
        }
        .frame(width: 460)
    }
}

// MARK: - Audio

private struct AudioSettingsTab: View {
    @Environment(AppModel.self) private var appModel
    @State private var previewID = UUID()

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            MicrophoneSection()
            Divider()
            OutputSection()
        }
        .padding(20)
        .onAppear { appModel.beginAudioPreview(previewID) }
        .onDisappear { appModel.endAudioPreview(previewID) }
    }
}

// MARK: - Shortcuts

private struct ShortcutsTab: View {
    @Environment(AppModel.self) private var appModel
    @State private var isTrusted = AXIsProcessTrusted()

    var body: some View {
        @Bindable var appModel = appModel
        Form {
            Picker("Transmit", selection: $appModel.transmitMode) {
                ForEach(TransmitMode.allCases) { Text($0.title).tag($0) }
            }
            LabeledContent("Push to Talk") {
                Text(PushToTalkMonitor.keyName)
            }
            Section {
                LabeledContent("While Parley is in the background") {
                    if isTrusted {
                        Label("Works", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    } else {
                        Button("Allow…") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                    }
                }
            } footer: {
                Text("""
                    Push to talk in other apps needs Parley to be allowed under Privacy & Security › \
                    Accessibility. Choosing another key comes in a later version.
                    """)
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        // Pick up a change made in System Settings.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            isTrusted = AXIsProcessTrusted()
        }
    }
}

// MARK: - Certificate

private struct CertificateTab: View {
    @Environment(AppModel.self) private var appModel
    @State private var exportPassword = ""
    @State private var exportURL: URL?
    @State private var isExporting = false
    @State private var importPasswordWasWrong = false
    @State private var confirmsImport = false
    @State private var importData: Data?
    @State private var importPassword = ""
    @State private var asksImportPassword = false
    @State private var confirmsCreate = false
    @State private var errorMessage: String?

    private var certificates: CertificateModel { appModel.certificates }

    var body: some View {
        Form {
            Section {
                if let info = certificates.info {
                    LabeledContent("Name", value: info.commonName)
                    LabeledContent("Fingerprint") {
                        Text(info.fingerprint)
                            .font(.caption.monospaced())
                            .textSelection(.enabled)
                            .multilineTextAlignment(.trailing)
                    }
                } else {
                    Text("Parley creates a certificate the first time you connect.")
                        .foregroundStyle(.secondary)
                }
            } footer: {
                Text("""
                    Servers recognise you by this certificate. If you registered on a server, you \
                    need it to log in as that user again, so keep a backup. Changes apply from the \
                    next connection.
                    """)
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            Section {
                HStack {
                    Button("Export…") { chooseExportFile() }
                        .disabled(certificates.info == nil)
                    Button("Import…") { confirmsImport = true }
                    Spacer()
                    if certificates.isWorking { ProgressView().controlSize(.small) }
                    Button("Create New…") { confirmsCreate = true }
                }
                .disabled(certificates.isWorking)
            }
        }
        .formStyle(.grouped)
        .task { await certificates.refresh() }
        .sheet(isPresented: $isExporting) { exportSheet }
        .sheet(isPresented: $asksImportPassword) { importPasswordSheet }
        .confirmationDialog("Replace your certificate?", isPresented: $confirmsImport) {
            // After the dialog has closed: two modal windows at once confuse AppKit.
            Button("Choose File…") { DispatchQueue.main.async { chooseImportFile() } }
        } message: {
            Text("""
                Servers will see you as the owner of the imported certificate. Export the current \
                one first if you may need it again.
                """)
        }
        .confirmationDialog("Create a new certificate?", isPresented: $confirmsCreate) {
            Button("Create New Certificate", role: .destructive) { createNew() }
        } message: {
            Text("""
                Servers will no longer recognise you: registrations made with the current \
                certificate stop working. Export it first if you may need it again.
                """)
        }
        .alert("Certificate", isPresented: Binding { errorMessage != nil } set: { if !$0 { errorMessage = nil } }) {
            Button("OK") {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    // MARK: Export

    private var exportSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Export Certificate").font(.headline)
            Text("Protect the file with a password, or leave it empty (desktop Mumble's default).")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            SecureField("Password (optional)", text: $exportPassword)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { isExporting = false }
                    .keyboardShortcut(.cancelAction)
                Button("Export") {
                    isExporting = false
                    export()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 340)
    }

    /// Where to save first, then the password sheet.
    private func chooseExportFile() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pkcs12]
        panel.nameFieldStringValue = "\(certificates.info?.commonName ?? "Parley").p12"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        exportURL = url
        isExporting = true
    }

    private func export() {
        let password = exportPassword
        exportPassword = ""
        guard let url = exportURL else { return }
        exportURL = nil
        Task {
            do {
                let data = try await certificates.export(password: password)
                try data.write(to: url, options: .atomic)
            } catch {
                errorMessage = "Export failed: \(error)"
            }
        }
    }

    // MARK: Import

    private var importPasswordSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Certificate Password").font(.headline)
            Text(importPasswordWasWrong ? "That password is wrong. Try again." : "This file is protected with a password.")
                .font(.callout)
                .foregroundStyle(importPasswordWasWrong ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
            SecureField("Password", text: $importPassword)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) {
                    asksImportPassword = false
                    importData = nil
                    importPassword = ""
                    importPasswordWasWrong = false
                }
                .keyboardShortcut(.cancelAction)
                Button("Import") {
                    asksImportPassword = false
                    importFile(password: importPassword)
                    importPassword = ""
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 320)
    }

    private func chooseImportFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pkcs12]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            importData = try Data(contentsOf: url)
        } catch {
            errorMessage = "The file could not be read: \(error.localizedDescription)"
            return
        }
        // Desktop Mumble exports without a password by default: try that first.
        importFile(password: "")
    }

    private func importFile(password: String) {
        guard let data = importData else { return }
        Task {
            do {
                try await certificates.importFile(data, password: password)
                importData = nil
                importPasswordWasWrong = false
            } catch IdentityError.wrongPassword {
                importPasswordWasWrong = !password.isEmpty
                asksImportPassword = true
            } catch {
                importData = nil
                errorMessage = "Import failed: \(error)"
            }
        }
    }

    // MARK: Create

    private func createNew() {
        let name = certificates.info?.commonName ?? ConnectForm.load().username
        Task {
            do {
                try await certificates.createNew(commonName: name.isEmpty ? "Parley" : name)
            } catch {
                errorMessage = "A new certificate could not be created: \(error)"
            }
        }
    }
}
