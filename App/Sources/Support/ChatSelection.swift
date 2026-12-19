import AppKit

/// Text selected in the chat. SwiftUI has no way to ask a selectable `Text` for its
/// selection, but the view holding it keeps the keyboard focus (buttons don't take it), and it
/// tells accessibility what is selected.
@MainActor
enum ChatSelection {
    /// The selected text of the focused selectable text in the key window, if any. `nil`
    /// while typing in a text field (its editor is an `NSText`).
    static func selectedText() -> String? {
        guard let view = NSApp.keyWindow?.firstResponder as? NSView, !(view is NSText),
              let text = view.accessibilitySelectedText()?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty else { return nil }
        return text
    }
}
