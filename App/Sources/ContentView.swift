import MumbleAudio
import MumbleCore
import SwiftUI

/// M0 placeholder: proves the app links the core and audio packages.
struct ContentView: View {
    var body: some View {
        ContentUnavailableView {
            Label("Parley", systemImage: "waveform")
        } description: {
            Text("A native client for Mumble servers.")
        } actions: {
            VStack(alignment: .leading, spacing: 4) {
                LabeledContent("Protocol", value: ProtocolVersion.client.description)
                LabeledContent("Codec", value: OpusFormat.libraryVersion)
            }
            .font(.callout.monospaced())
            .foregroundStyle(.secondary)
        }
    }
}

#Preview {
    ContentView()
}
