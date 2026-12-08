import MumbleCore
import SwiftUI

struct ConnectView: View {
    @Binding var form: ConnectForm
    let error: String?
    let onConnect: () -> Void

    var body: some View {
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

            Button("Connect", action: onConnect)
                .keyboardShortcut(.defaultAction)
                .controlSize(.large)
                .disabled(!form.isValid)
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
