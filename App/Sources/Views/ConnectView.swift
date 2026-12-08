import MumbleCore
import SwiftUI

struct ConnectView: View {
    @Binding var form: ConnectForm
    let error: String?
    let isFavorite: Bool
    let onToggleFavorite: () -> Void
    let onConnect: () -> Void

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
                TextField("Port", value: $form.port, format: .number.grouping(.never))
                TextField("Username", text: $form.username)
                SecureField("Password", text: $form.password, prompt: Text("Optional"))
            }
            .formStyle(.grouped)
            .frame(maxWidth: 380)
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

    private var favoriteToggle: some View {
        FavoriteToggle(isFavorite: isFavorite, action: onToggleFavorite)
            .font(.title3)
            .disabled(!form.isValid)
    }
}
