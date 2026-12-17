import AppKit
import SwiftUI

/// An identity's avatar in Settings › Identities; clicking it changes or removes the picture,
/// resting the mouse on it shows it large (as in the channel tree).
/// The avatar belongs to the identity: Parley sends it to every server you join with it.
struct IdentityAvatar: View {
    let identityID: UUID
    let name: String
    @Environment(AppModel.self) private var appModel
    @State private var errorMessage: String?

    private var image: NSImage? { appModel.avatars.avatar(for: identityID).flatMap(NSImage.init(data:)) }

    var body: some View {
        if let image {
            menu.modifier(AvatarHoverPreview(image: image, name: name))
        } else {
            menu.help("Set an avatar for this identity")
        }
    }

    private var menu: some View {
        Menu {
            Button(image == nil ? "Choose Avatar…" : "Change Avatar…") {
                // After the menu has closed, or the panel appears behind it.
                DispatchQueue.main.async { choose() }
            }
            if image != nil {
                Button("Remove Avatar", role: .destructive) { IdentityAvatarActions.remove(for: identityID, in: appModel) }
            }
        } label: {
            if let image {
                AvatarView(image: image, size: 32, isTalking: false)
            } else {
                Image(systemName: "person.crop.circle.badge.plus")
                    .font(.system(size: 24))
                    .foregroundStyle(.secondary)
                    .frame(width: 32, height: 32)
            }
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .alert("Avatar", isPresented: Binding { errorMessage != nil } set: { if !$0 { errorMessage = nil } }) {
            Button("OK") {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.message = "Choose a picture. Parley crops it to a square and makes it small."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try IdentityAvatarActions.set(Data(contentsOf: url), for: identityID, in: appModel)
        } catch {
            errorMessage = "\(error)"
        }
    }
}

/// Changing an identity's avatar: stored for the identity, and sent right away when we are
/// connected with it.
@MainActor
enum IdentityAvatarActions {
    static func set(_ imageData: Data, for identityID: UUID, in appModel: AppModel) throws {
        if let connection = activeConnection(using: identityID, in: appModel) {
            try connection.setOwnAvatar(fromImage: imageData) // also stores it
        } else {
            try appModel.avatars.setAvatar(AvatarImage.prepare(imageData, limit: nil), for: identityID)
        }
    }

    static func remove(for identityID: UUID, in appModel: AppModel) {
        if let connection = activeConnection(using: identityID, in: appModel) {
            connection.removeOwnAvatar() // also forgets it
        } else {
            try? appModel.avatars.setAvatar(nil, for: identityID)
        }
    }

    private static func activeConnection(using identityID: UUID, in appModel: AppModel) -> ConnectionModel? {
        guard let connection = appModel.connection, connection.identityID == identityID,
              connection.state == .connected else { return nil }
        return connection
    }
}
