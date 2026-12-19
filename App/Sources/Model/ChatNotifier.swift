import AppKit
import MumbleCore
import UserNotifications

/// Tells the user about chat messages while Parley is in the background: a notification per
/// message and an unread count on the Dock icon. Both are cleared when Parley becomes active.
@MainActor
final class ChatNotifier {
    private var unread = 0
    private var askedForPermission = false
    private var observer: NSObjectProtocol?

    init() {
        observer = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.clear() }
        }
    }

    /// Asks once per launch; macOS only shows the prompt the first time.
    func requestPermissionIfNeeded() {
        guard !askedForPermission else { return }
        askedForPermission = true
        Task {
            _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
        }
    }

    /// `channelName` is where it was posted; ignored for private messages. Mentions of us
    /// also notify while Parley is active, unless its window is in front.
    func received(_ message: ChatMessage, channelName: String?, isMention: Bool = false) {
        guard !NSApp.isActive || (isMention && !MainWindowController.shared.isMainWindowKey) else { return }
        if !NSApp.isActive { // cleared when Parley becomes active
            unread += 1
            NSApp.dockTile.badgeLabel = String(unread)
        }

        let content = UNMutableNotificationContent()
        content.title = isMention ? "\(message.senderName) mentioned you" : message.senderName
        if message.isPrivate {
            content.subtitle = "Private message"
        } else if let channelName {
            content.subtitle = channelName
        }
        let text = HTMLText.plainText(message.html)
        content.body = text.isEmpty ? "Sent a message that can't be shown here." : text
        content.sound = .default
        content.threadIdentifier = "chat"
        let request = UNNotificationRequest(identifier: message.id.uuidString, content: content, trigger: nil)
        Task {
            try? await UNUserNotificationCenter.current().add(request)
        }
    }

    private func clear() {
        guard unread > 0 else { return }
        unread = 0
        NSApp.dockTile.badgeLabel = nil
        UNUserNotificationCenter.current().removeAllDeliveredNotifications()
    }
}
