import AppKit
import Foundation

/// When our microphone is sent to the server.
enum TransmitMode: String, CaseIterable, Identifiable {
    /// Only while the push-to-talk key or button is held.
    case pushToTalk
    /// While the microphone hears speech (level above a threshold).
    case voiceActivation
    /// Always (unless muted).
    case continuous

    var id: Self { self }

    var title: String {
        switch self {
        case .pushToTalk: "Push to Talk"
        case .voiceActivation: "Voice Activation"
        case .continuous: "Continuous"
        }
    }

    private static let defaultsKey = "TransmitMode"

    static func load() -> TransmitMode {
        UserDefaults.standard.string(forKey: defaultsKey).flatMap(TransmitMode.init(rawValue:)) ?? .pushToTalk
    }

    func save() {
        UserDefaults.standard.set(rawValue, forKey: Self.defaultsKey)
    }
}

/// When to use Apple's echo cancellation. It also suppresses background noise, but makes
/// macOS turn down other apps' audio a little, so it is only on when needed by default.
enum EchoCancellationMode: String, CaseIterable, Identifiable {
    /// On for built-in or display speakers, off for headphones.
    case automatic
    /// Always on.
    case always
    /// Always off.
    case never

    var id: Self { self }

    var title: String {
        switch self {
        case .automatic: "Automatic"
        case .always: "On"
        case .never: "Off"
        }
    }

    private static let defaultsKey = "EchoCancellationMode"

    static func load() -> EchoCancellationMode {
        let defaults = UserDefaults.standard
        if let mode = defaults.string(forKey: defaultsKey).flatMap(EchoCancellationMode.init(rawValue:)) {
            return mode
        }
        // Earlier versions had an on/off switch; keep "on", turn "off" into automatic.
        return defaults.bool(forKey: "EchoCancellation") ? .always : .automatic
    }

    func save() {
        UserDefaults.standard.set(rawValue, forKey: Self.defaultsKey)
    }
}

/// Watches the push-to-talk key (Right Option).
///
/// The local monitor works while Parley is the active app. In the background a listen-only
/// event tap (`ModifierKeyTap`) takes over, once Parley may listen to keys (`mayListenInBackground`);
/// checked again whenever Parley becomes active, e.g. after allowing it in System Settings.
/// Not `NSEvent.addGlobalMonitorForEvents`: on macOS 27 that cost Parley all its mouse and
/// keyboard input, without the permission and with it.
@MainActor
final class PushToTalkMonitor {
    /// `kVK_RightOption`.
    static let keyCode: UInt16 = 61
    static let keyName = "Right Option"
    private static let rightOptionMask: UInt = 0x40

    private var monitors: [Any] = []
    /// Push to talk in other apps (see `ModifierKeyTap`).
    private var backgroundTap: ModifierKeyTap?
    private var activationObserver: NSObjectProtocol?
    private var isPressed = false
    private let onChange: @MainActor (Bool) -> Void

    init(onChange: @escaping @MainActor (Bool) -> Void) {
        self.onChange = onChange
        let local = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
            return event
        }
        monitors = [local].compactMap { $0 }
        startBackgroundTapIfAllowed()
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.startBackgroundTapIfAllowed() }
        }
    }

    /// Whether push-to-talk also works while another app is in front.
    var worksInBackground: Bool { backgroundTap != nil }

    func invalidate() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        backgroundTap?.stop()
        backgroundTap = nil
        if let activationObserver { NotificationCenter.default.removeObserver(activationObserver) }
        activationObserver = nil
    }

    private static let askedKey = "AskedForAccessibility"

    /// The permission's name in System Settings: "Accessibility" until macOS 26, renamed in 27.
    static var permissionName: String {
        if #available(macOS 27, *) { "Device Control and Data Access" } else { "Accessibility" }
    }

    /// Where to find it, e.g. for help texts.
    static var permissionPath: String { "System Settings › Privacy & Security › \(permissionName)" }

    /// Explains once ever why push to talk in other apps needs Accessibility, then (on
    /// Continue) shows macOS's own dialog, which also adds Parley to the list in System Settings.
    /// Later the Shortcuts settings show the state and the way to allow it.
    func askForBackgroundAccessOnce(defaults: UserDefaults = .standard) {
        guard !Self.mayListenInBackground, !defaults.bool(forKey: Self.askedKey) else { return }
        defaults.set(true, forKey: Self.askedKey)

        let alert = NSAlert()
        alert.messageText = "Push to Talk While Using Other Apps"
        alert.informativeText = """
            Hold \(Self.keyName) to talk, also while you're in another app such as a game or \
            your browser. To notice that key in the background, macOS requires Parley to be \
            allowed under \(Self.permissionName).

            macOS only offers this as one broad permission. Parley uses it for nothing but the \
            \(Self.keyName) key: it doesn't read what you type and doesn't control other apps.

            Without it, push to talk works while Parley is in front. You can change this any \
            time in \(Self.permissionPath).
            """
        alert.addButton(withTitle: "Continue")
        alert.addButton(withTitle: "Not Now")

        let respond = { (response: NSApplication.ModalResponse) in
            if response == .alertFirstButtonReturn { Self.requestAccessibility() }
        }
        if let window = NSApp.keyWindow ?? NSApp.mainWindow {
            alert.beginSheetModal(for: window) { response in
                MainActor.assumeIsolated { respond(response) }
            }
        } else {
            respond(alert.runModal())
        }
    }

    /// macOS's own dialog: explains Accessibility, offers to open System Settings, and adds
    /// Parley to the list there.
    static func requestAccessibility() {
        // The value of kAXTrustedCheckOptionPrompt (a global var, which Swift 6 won't read).
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    /// Whether macOS lets Parley listen to keys in other apps: Accessibility (what Parley asks
    /// for; "Device Control and Data Access" on macOS 27) or the narrower Input Monitoring.
    static var mayListenInBackground: Bool {
        AXIsProcessTrusted() || CGPreflightListenEventAccess()
    }

    private func startBackgroundTapIfAllowed() {
        guard backgroundTap == nil, Self.mayListenInBackground else { return }
        let tap = ModifierKeyTap { [weak self] keyCode, flags in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.handle(keyCode: keyCode, flags: flags) }
            }
        }
        if tap.start() { backgroundTap = tap }
    }

    private func handle(_ event: NSEvent) {
        handle(keyCode: event.keyCode, flags: UInt64(event.modifierFlags.rawValue))
    }

    private func handle(keyCode: UInt16, flags: UInt64) {
        guard keyCode == Self.keyCode else { return }
        // Device-dependent bit for the right Option key (NX_DEVICERALTKEYMASK), so the left key
        // doesn't keep push-to-talk pressed.
        let pressed = flags & UInt64(Self.rightOptionMask) != 0
        guard pressed != isPressed else { return }
        isPressed = pressed
        onChange(pressed)
    }
}
