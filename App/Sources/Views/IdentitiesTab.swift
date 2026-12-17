import AppKit
import MumbleCore
import SwiftUI
import UniformTypeIdentifiers

/// Settings › Identities: the user's client certificates. Servers recognise a registered user by
/// the certificate, so each identity is a separate "you" on a server.
struct IdentitiesTab: View {
    @Environment(AppModel.self) private var appModel
    @State private var selection: UUID?
    @State private var naming: IdentityNaming?
    @State private var exportURL: URL?
    @State private var exportPassword = ""
    @State private var isExporting = false
    @State private var importData: Data?
    @State private var importPassword = ""
    @State private var importPasswordWasWrong = false
    @State private var asksImportPassword = false
    @State private var confirmsDelete = false
    @State private var errorMessage: String?
    @State private var showsServerCertificates = false

    private var identities: IdentitiesModel { appModel.identities }
    private var selected: IdentitiesModel.Entry? { identities.entries.first { $0.id == selection } }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            List(selection: $selection) {
                // The default is always first and stays put; the others can be dragged.
                ForEach(identities.entries.filter { $0.id == identities.defaultID }) { entry in
                    row(entry).tag(entry.id)
                }
                ForEach(identities.entries.filter { $0.id != identities.defaultID }) { entry in
                    row(entry).tag(entry.id)
                }
                .onMove { source, destination in
                    change { try await identities.moveOthers(fromOffsets: source, toOffset: destination) }
                }
                if identities.entries.isEmpty {
                    Text("Parley creates an identity the first time you connect.").foregroundStyle(.secondary)
                }
            }
            .listStyle(.bordered)
            .frame(height: 200)
            .contextMenu(forSelectionType: UUID.self) { ids in
                if let id = ids.first, let entry = identities.entries.first(where: { $0.id == id }) {
                    Button("Rename…") { naming = .rename(id, entry.name) }
                    if id != identities.defaultID {
                        Button("Move Up") { change { try await identities.move(id, by: -1) } }
                            .disabled(!identities.canMove(id, by: -1))
                        Button("Move Down") { change { try await identities.move(id, by: 1) } }
                            .disabled(!identities.canMove(id, by: 1))
                    }
                    Button("Export…") { chooseExportFile() }
                    Button("Use by Default") { change { try await identities.setDefault(id) } }
                        .disabled(id == identities.defaultID)
                    if appModel.avatars.avatar(for: id) != nil {
                        Button("Remove Avatar") { IdentityAvatarActions.remove(for: id, in: appModel) }
                    }
                    Divider()
                    Button("Delete…", role: .destructive) { confirmsDelete = true }
                }
            }

            HStack {
                Menu {
                    Button("New Identity…") { naming = .new }
                    Button("Import from File…") { DispatchQueue.main.async { chooseImportFile() } }
                } label: {
                    Label("Add", systemImage: "plus")
                }
                .fixedSize()
                Button("Export…") { chooseExportFile() }
                    .disabled(selected == nil)
                Button("Use by Default") {
                    if let id = selection { change { try await identities.setDefault(id) } }
                }
                .disabled(selected == nil || selection == identities.defaultID)
                Spacer()
                if identities.isWorking { ProgressView().controlSize(.small) }
                ControlGroup {
                    Button("Move Up", systemImage: "chevron.up") {
                        if let id = selection { change { try await identities.move(id, by: -1) } }
                    }
                    .disabled(!(selection.map { identities.canMove($0, by: -1) } ?? false))
                    Button("Move Down", systemImage: "chevron.down") {
                        if let id = selection { change { try await identities.move(id, by: 1) } }
                    }
                    .disabled(!(selection.map { identities.canMove($0, by: 1) } ?? false))
                }
                .labelStyle(.iconOnly)
                .fixedSize()
                .help("Move the selected identity up or down (the default always stays on top)")
                Button("Delete…", role: .destructive) { confirmsDelete = true }
                    .disabled(selected == nil)
            }
            .disabled(identities.isWorking)

            Text("""
                Servers recognise a registered user by the identity's certificate. Keep a backup \
                (Export) of identities you registered with: without it you can't log in as that \
                user again. On the connect screen, the button next to the username picks the \
                identity; servers remember the one you used last. Drag identities (or use the \
                arrows) to order them; the default always stays on top. Click the picture to set \
                the identity's avatar: every server you join with it gets that avatar.
                """)
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            if let error = identities.loadError {
                Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).font(.caption)
            }

            Divider()
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Server Certificates")
                    Text("The servers' certificates Parley trusts.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Server Certificates…") { showsServerCertificates = true }
            }
        }
        .padding(20)
        .sheet(isPresented: $showsServerCertificates) { ServerCertificatesSheet() }
        .task {
            await identities.refresh()
            if selection == nil { selection = identities.defaultID }
        }
        .sheet(item: $naming) { naming in
            NameSheet(naming: naming) { name in
                self.naming = nil
                switch naming {
                case .new: change { try await identities.create(name: name) }
                case .rename(let id, _): change { try await identities.rename(id, to: name) }
                }
            } onCancel: {
                self.naming = nil
            }
        }
        .sheet(isPresented: $isExporting) { exportSheet }
        .sheet(isPresented: $asksImportPassword) { importPasswordSheet }
        .confirmationDialog("Delete “\(selected?.name ?? "")”?", isPresented: $confirmsDelete) {
            Button("Delete", role: .destructive) {
                if let id = selection {
                    selection = nil
                    appModel.avatars.forget(id)
                    change { try await identities.delete(id) }
                }
            }
        } message: {
            Text("""
                Its certificate is removed from this Mac. Servers where you registered with it will \
                no longer recognise you. Export it first if you may need it again.
                """)
        }
        .alert("Identities", isPresented: Binding { errorMessage != nil } set: { if !$0 { errorMessage = nil } }) {
            Button("OK") {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func row(_ entry: IdentitiesModel.Entry) -> some View {
        HStack(spacing: 10) {
            IdentityAvatar(identityID: entry.id, name: entry.name)
            details(entry)
        }
    }

    private func details(_ entry: IdentitiesModel.Entry) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(entry.name)
                if entry.id == identities.defaultID {
                    Text("Default")
                        .font(.caption2.weight(.medium))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(.tint.opacity(0.2), in: .capsule)
                }
            }
            Text(entry.fingerprint)
                .font(.caption2.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.vertical, 2)
    }

    private func change(_ work: @escaping @MainActor () async throws -> Void) {
        Task {
            do {
                try await work()
            } catch {
                errorMessage = "\(error)"
            }
        }
    }

    // MARK: Export

    private var exportSheet: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Export “\(selected?.name ?? "")”").font(.headline)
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
        guard let entry = selected else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pkcs12]
        panel.nameFieldStringValue = "\(entry.name).p12"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        exportURL = url
        isExporting = true
    }

    private func export() {
        let password = exportPassword
        exportPassword = ""
        guard let url = exportURL, let id = selection else { return }
        exportURL = nil
        change {
            let data = try await identities.export(id, password: password)
            try data.write(to: url, options: .atomic)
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
                try await identities.importFile(data, password: password)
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
}

/// The name sheet's purpose: a new identity, or renaming one.
private enum IdentityNaming: Identifiable {
    case new
    case rename(UUID, String)

    var id: String {
        switch self {
        case .new: "new"
        case .rename(let id, _): id.uuidString
        }
    }

    var isNew: Bool {
        if case .new = self { return true }
        return false
    }

    var initialName: String {
        switch self {
        case .new: ""
        case .rename(_, let name): name
        }
    }
}

/// Name for a new identity, or a new name for one.
private struct NameSheet: View {
    let naming: IdentityNaming
    let onDone: (String) -> Void
    let onCancel: () -> Void
    @State private var name = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(naming.isNew ? "New Identity" : "Rename Identity").font(.headline)
            if naming.isNew {
                Text("Creates a new certificate. Servers see it as a different person.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            TextField("Name", text: $name)
                .onSubmit(done)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel, action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button(naming.isNew ? "Create" : "Rename", action: done)
                    .keyboardShortcut(.defaultAction)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 320)
        .onAppear { name = naming.initialName }
    }

    private func done() {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        if !trimmed.isEmpty { onDone(trimmed) }
    }
}
