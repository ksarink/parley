import MumbleCore
import SwiftUI

struct ConnectView: View {
    @Binding var form: ConnectForm
    let error: String?
    let isFavorite: Bool
    let onToggleFavorite: () -> Void
    let onConnect: () -> Void
    @Environment(AppModel.self) private var appModel

    private var identities: IdentitiesModel { appModel.identities }
    private var showsIdentityMenu: Bool { identities.entries.count > 1 }

    var body: some View {
        // Scrolls when the window is shorter than the form, centred otherwise. Without this the
        // form's height would stretch the whole split view past the window edges.
        GeometryReader { geometry in
            ScrollView {
                content
                    .padding(32)
                    .frame(maxWidth: .infinity, minHeight: geometry.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private var content: some View {
        VStack(spacing: 20) {
            Image(systemName: "waveform.circle.fill")
                .font(.system(size: 48))
                .foregroundStyle(.tint)
            Text("Connect to a Mumble Server").font(.title2.weight(.semibold))

            Form {
                TextField("Server", text: $form.host, prompt: Text("mumble.example.com"))
                TextField("Port", value: portField, format: .number.grouping(.never),
                          prompt: Text(String(ServerAddress.defaultPort)))
                TextField("Username", text: $form.username)
                    .anchorPreference(key: UsernameBoundsKey.self, value: .bounds) { $0 }
                SecureField("Password", text: $form.password, prompt: Text("Optional"))
            }
            // With several identities: the identity button right of the form's box, level with
            // the username row.
            .overlayPreferenceValue(UsernameBoundsKey.self) { anchor in
                GeometryReader { proxy in
                    if showsIdentityMenu, let anchor {
                        let row = proxy[anchor]
                        // The grey box ends about 10 pt after the field; the button sits just past it.
                        identityMenu
                            .position(x: row.maxX + 28, y: row.midY)
                    }
                }
            }
            .formStyle(.grouped)
            .frame(maxWidth: 380)
            .task { await identities.refresh() }
            .scrollDisabled(true)
            .fixedSize(horizontal: false, vertical: true)

            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .frame(maxWidth: 380)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // The heart sits left of Connect; a hidden copy on the right keeps Connect centred.
            HStack(spacing: 12) {
                favoriteToggle
                Button("Connect", action: onConnect)
                    .keyboardShortcut(.defaultAction)
                    .controlSize(.large)
                    .disabled(!form.isValid)
                favoriteToggle
                    .hidden()
                    .accessibilityHidden(true)
            }
        }
    }

    /// The port as the field shows it: empty for the default port, which the grey prompt then
    /// shows instead; clearing the field goes back to the default.
    private var portField: Binding<UInt16?> {
        Binding {
            form.port == ServerAddress.defaultPort ? nil : form.port
        } set: {
            form.port = $0 ?? ServerAddress.defaultPort
        }
    }

    /// Picks the identity (client certificate) to connect with.
    private var identityMenu: some View {
        Menu {
            Picker("Identity", selection: Binding {
                form.identityID ?? identities.defaultID
            } set: { form.identityID = $0 }) {
                ForEach(identities.entries) { entry in
                    Text(entry.id == identities.defaultID ? "\(entry.name) (Default)" : entry.name)
                        .tag(Optional(entry.id))
                }
            }
            .pickerStyle(.inline)
            Divider()
            SettingsLink { Text("Manage Identities…") }
        } label: {
            Image(systemName: "person.crop.circle")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Identity: \(identities.name(of: form.identityID) ?? "none")")
        .accessibilityLabel("Identity")
    }

    private var favoriteToggle: some View {
        FavoriteToggle(isFavorite: isFavorite, action: onToggleFavorite)
            .font(.title3)
            .disabled(!form.isValid)
    }
}

/// Where the username row is, for placing the identity button beside the form.
private struct UsernameBoundsKey: PreferenceKey {
    static let defaultValue: Anchor<CGRect>? = nil
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        value = value ?? nextValue()
    }
}
