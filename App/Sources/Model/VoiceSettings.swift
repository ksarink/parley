import AppKit
import Foundation

/// When our microphone is sent to the server.
enum TransmitMode: String, CaseIterable, Identifiable {
    /// Only while the push-to-talk key or button is held.
    case pushToTalk
    /// Always (unless muted).
    case continuous

    var id: Self { self }

    var title: String {
        switch self {
        case .pushToTalk: "Push to Talk"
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

/// Watches the push-to-talk key (Right Option).
///
/// The local monitor works while Parley is the active app. The global monitor additionally
/// works in the background, but macOS only delivers those events once the user has allowed
/// Parley under Privacy & Security → Accessibility; without that it stays silent.
@MainActor
final class PushToTalkMonitor {
    /// `kVK_RightOption`.
    static let keyCode: UInt16 = 61
    static let keyName = "Right Option"
    private static let rightOptionMask: UInt = 0x40

    private var monitors: [Any] = []
    private var isPressed = false
    private let onChange: @MainActor (Bool) -> Void

    init(onChange: @escaping @MainActor (Bool) -> Void) {
        self.onChange = onChange
        let local = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
            return event
        }
        let global = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
        }
        monitors = [local, global].compactMap { $0 }
    }

    func invalidate() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
    }

    private func handle(_ event: NSEvent) {
        guard event.keyCode == Self.keyCode else { return }
        // Device-dependent bit for the right Option key (NX_DEVICERALTKEYMASK), so the left key
        // doesn't keep push-to-talk pressed.
        let pressed = event.modifierFlags.rawValue & Self.rightOptionMask != 0
        guard pressed != isPressed else { return }
        isPressed = pressed
        onChange(pressed)
    }
}
