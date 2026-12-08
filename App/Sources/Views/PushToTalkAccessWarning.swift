import AppKit
import SwiftUI

/// Shown while push to talk can't work in other apps: Parley isn't allowed under
/// Accessibility. The button brings up macOS's dialog again. Disappears once allowed.
struct PushToTalkAccessWarning: View {
    @State private var isTrusted = PushToTalkMonitor.mayListenInBackground

    var body: some View {
        Group {
            if !isTrusted {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.yellow)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("""
                            Push to talk only works while Parley is in front. For other apps, \
                            allow Parley under Privacy & Security › \(PushToTalkMonitor.permissionName).
                            """)
                        .fixedSize(horizontal: false, vertical: true)
                        Button("Allow…", action: PushToTalkMonitor.requestAccessibility)
                    }
                }
                .font(.callout)
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.yellow.opacity(0.15), in: .rect(cornerRadius: 8))
                // System Settings changes it while Parley is in the background; checking is cheap.
                .task {
                    while !Task.isCancelled, !isTrusted {
                        try? await Task.sleep(for: .seconds(2))
                        isTrusted = PushToTalkMonitor.mayListenInBackground
                    }
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            isTrusted = PushToTalkMonitor.mayListenInBackground
        }
    }
}
