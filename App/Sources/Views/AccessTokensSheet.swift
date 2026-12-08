import SwiftUI

/// Edits the access tokens (channel passwords) for the current server.
struct AccessTokensSheet: View {
    @State var tokens: [String]
    let onSave: ([String]) -> Void
    @State private var newToken = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Access Tokens").font(.headline)
            Text("""
                Passwords for protected channels on this server. Parley sends them when connecting \
                and whenever you change them.
                """)
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

            List {
                ForEach(tokens.indices, id: \.self) { index in
                    HStack {
                        Text(tokens[index]).textSelection(.enabled)
                        Spacer()
                        Button("Remove", systemImage: "minus.circle.fill") { tokens.remove(at: index) }
                            .labelStyle(.iconOnly)
                            .buttonStyle(.borderless)
                            .foregroundStyle(.secondary)
                    }
                }
                if tokens.isEmpty {
                    Text("No access tokens.").foregroundStyle(.secondary)
                }
            }
            .frame(height: 140)
            .listStyle(.bordered)

            HStack {
                TextField("New token", text: $newToken)
                    .onSubmit(add)
                Button("Add", action: add)
                    .disabled(newToken.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save") {
                    add()
                    onSave(tokens)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 380)
    }

    private func add() {
        let token = newToken.trimmingCharacters(in: .whitespaces)
        guard !token.isEmpty, !tokens.contains(token) else { return }
        tokens.append(token)
        newToken = ""
    }
}
