import AppKit
import SwiftUI

/// What the main window's buttons do: the close button disconnects and quits Parley; the
/// minimise button (and ⌘M) hides it to the menu bar, also out of the Dock and ⌘Tab.
@MainActor
final class MainWindowController: NSObject {
    static let shared = MainWindowController()

    private weak var window: NSWindow?
    private var observers: [NSObjectProtocol] = []
    private var toolbarObserver: NSObjectProtocol?
    private var stretchesTitle = false
    private var stretchConstraint: NSLayoutConstraint?
    /// The view the constraint is on. Weak: SwiftUI replaces toolbar views, and a constraint
    /// doesn't keep its views alive (reading a gone one from it crashes).
    private weak var stretchedView: NSView?
    /// Called before quitting from the close button (to disconnect).
    var onQuit: (() -> Void)?

    var isMainWindowKey: Bool { window != nil && window === NSApp.keyWindow }

    func attach(_ window: NSWindow) {
        // SwiftUI may reset the button, so take it over on every update.
        if let button = window.standardWindowButton(.miniaturizeButton) {
            button.target = self
            button.action = #selector(hideToMenuBar)
        }
        guard window !== self.window else { return }
        self.window = window
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = [
            NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { _ in
                MainActor.assumeIsolated { MainWindowController.shared.quit() }
            },
            // Minimising some other way (e.g. double-clicking the title bar): hide instead.
            NotificationCenter.default.addObserver(forName: NSWindow.didMiniaturizeNotification, object: window, queue: .main) { _ in
                MainActor.assumeIsolated {
                    MainWindowController.shared.window?.deminiaturize(nil)
                    MainWindowController.shared.hideToMenuBar()
                }
            },
        ]
    }

    /// Lets the first toolbar item after the sidebar (our title) take up the free width, so
    /// the buttons after it sit at the window's right edge. SwiftUI offers no working way to do
    /// this for a custom title (`ToolbarSpacer` is ignored, and extra AppKit items are removed
    /// on every update), so the item's view gets a weak "as wide as possible" constraint.
    /// Checked again whenever SwiftUI adds toolbar items (it rebuilds them when the view changes).
    func setStretchesToolbarTitle(_ wanted: Bool) {
        stretchesTitle = wanted
        if toolbarObserver == nil {
            toolbarObserver = NotificationCenter.default.addObserver(
                forName: NSToolbar.willAddItemNotification, object: nil, queue: .main
            ) { _ in
                DispatchQueue.main.async { MainActor.assumeIsolated { MainWindowController.shared.updateTitleStretch() } }
            }
        }
        updateTitleStretch()
    }

    private func updateTitleStretch() {
        let titleView = stretchesTitle ? toolbarTitleView() : nil
        guard titleView == nil || titleView !== stretchedView else { return }
        if stretchedView != nil { stretchConstraint?.isActive = false }
        stretchConstraint = nil
        stretchedView = nil
        guard let titleView else { return }
        titleView.setContentHuggingPriority(.init(1), for: .horizontal)
        let constraint = titleView.widthAnchor.constraint(equalToConstant: 10_000)
        constraint.priority = .init(2)
        constraint.isActive = true
        stretchConstraint = constraint
        stretchedView = titleView
    }

    private func toolbarTitleView() -> NSView? {
        guard let items = window?.toolbar?.items,
              let separator = items.firstIndex(where: {
                  $0.itemIdentifier.rawValue.hasPrefix("com.apple.SwiftUI.splitViewSeparator")
              }), items.indices.contains(separator + 1) else { return nil }
        return items[separator + 1].view
    }

    /// Hides the window; Parley lives on in the menu bar only (and stays connected).
    @objc func hideToMenuBar() {
        window?.orderOut(nil)
        NSApp.setActivationPolicy(.accessory)
    }

    /// Brings the window (and the Dock icon) back. Returns false if there is no window yet.
    @discardableResult
    func show() -> Bool {
        NSApp.setActivationPolicy(.regular)
        guard let window else { return false }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        return true
    }

    private func quit() {
        onQuit?()
        NSApp.terminate(nil)
    }
}

/// Hands the hosting window to `MainWindowController`.
struct MainWindowAccessor: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        DispatchQueue.main.async {
            if let window = view.window { MainWindowController.shared.attach(window) }
        }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        if let window = view.window { MainWindowController.shared.attach(window) }
    }
}

/// Opening Parley again (Dock, Finder, Spotlight) while it is hidden brings the window back.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        MainActor.assumeIsolated {
            // If there's no window yet, let SwiftUI open one.
            !MainWindowController.shared.show()
        }
    }
}
