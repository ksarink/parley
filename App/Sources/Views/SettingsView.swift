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
            Tab("Identities", systemImage: "person.text.rectangle") { IdentitiesTab() }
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
            AudioControls()
            Divider()
            AudioQualityRow()
        }
        .padding(20)
            .onAppear { appModel.beginAudioPreview(previewID) }
            .onDisappear { appModel.endAudioPreview(previewID) }
    }
}

// MARK: - Shortcuts

private struct ShortcutsTab: View {
    @State private var isTrusted = PushToTalkMonitor.mayListenInBackground

    var body: some View {
        Form {
            Section {
                LabeledContent("Push to Talk") {
                    Text(PushToTalkMonitor.keyName)
                }
                if isTrusted {
                    LabeledContent("In other apps") {
                        Label("Works", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                    }
                } else {
                    PushToTalkAccessWarning()
                }
            } footer: {
                Text("""
                    Push to talk in other apps needs Parley to be allowed under Privacy & Security › \
                    \(PushToTalkMonitor.permissionName). Choosing another key comes in a later \
                    version. The transmit mode is under Audio.
                    """)
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        // Pick up a change made in System Settings.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            isTrusted = PushToTalkMonitor.mayListenInBackground
        }
    }
}
