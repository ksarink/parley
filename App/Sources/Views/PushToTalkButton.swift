import MumbleCore
import SwiftUI

/// Talks while held, like the push-to-talk key.
struct PushToTalkButton: View {
    let connection: ConnectionModel

    private var isTalking: Bool {
        connection.model.ownSession.map(connection.talking.contains) ?? false
    }

    var body: some View {
        Label("Push to Talk", systemImage: isTalking ? "mic.circle.fill" : "mic.circle")
            .labelStyle(.titleAndIcon)
            .foregroundStyle(isTalking ? .green : .primary)
            // As tall as the toolbar buttons (36 pt), so a press anywhere on it counts, not just
            // on the text. Toolbars ignore `maxHeight: .infinity`.
            .padding(.horizontal, 10)
            .frame(minHeight: 36)
            .contentShape(.rect)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { _ in
                        if !connection.isPushToTalkPressed { connection.isPushToTalkPressed = true }
                    }
                    .onEnded { _ in connection.isPushToTalkPressed = false }
            )
            .help("Hold to talk, or hold \(PushToTalkMonitor.keyName)")
            .accessibilityAddTraits(.isButton)
    }
}
