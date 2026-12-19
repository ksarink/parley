import AppKit
import SwiftUI

/// Shows `content` in a small window of its own just below the view this is the background
/// of, over everything (also past the bottom of Parley's window), like the system's
/// completion lists: it never covers the view and nothing moves. It never takes the
/// keyboard, so typing goes on in the field. Above the view instead when the screen ends
/// below it.
struct FloatingPanel<Content: View>: NSViewRepresentable {
    let isShown: Bool
    @ViewBuilder let content: () -> Content

    func makeNSView(context: Context) -> NSView { NSView() }

    func updateNSView(_ anchor: NSView, context: Context) {
        // After layout, so the anchor's frame is current.
        let shown = isShown
        let content = AnyView(content())
        DispatchQueue.main.async { context.coordinator.update(anchor: anchor, isShown: shown, content: content) }
    }

    static func dismantleNSView(_ anchor: NSView, coordinator: Coordinator) {
        coordinator.close()
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    @MainActor final class Coordinator {
        private var panel: NonKeyPanel?
        private var hosting: NSHostingView<AnyView>?

        func update(anchor: NSView, isShown: Bool, content: AnyView) {
            guard isShown, let window = anchor.window, window.isVisible else { return close() }
            let panel = panel ?? makePanel()
            hosting?.rootView = content
            let size = hosting?.fittingSize ?? .zero
            let anchorRect = window.convertToScreen(anchor.convert(anchor.bounds, to: nil))
            var origin = NSPoint(x: anchorRect.minX, y: anchorRect.minY - 4 - size.height)
            if let screen = window.screen, origin.y < screen.visibleFrame.minY {
                origin.y = anchorRect.maxY + 4
            }
            panel.setFrame(NSRect(origin: origin, size: size), display: true)
            if panel.parent !== window {
                panel.parent?.removeChildWindow(panel)
                window.addChildWindow(panel, ordered: .above)
            }
        }

        func close() {
            guard let panel else { return }
            panel.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
            self.panel = nil
            hosting = nil
        }

        private func makePanel() -> NonKeyPanel {
            let panel = NonKeyPanel(
                contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true
            )
            panel.isOpaque = false
            panel.backgroundColor = .clear
            panel.hasShadow = true
            panel.isReleasedWhenClosed = false
            let hosting = NSHostingView(rootView: AnyView(EmptyView()))
            panel.contentView = hosting
            self.panel = panel
            self.hosting = hosting
            return panel
        }
    }
}

/// A panel that never becomes the key window, so the text field keeps the keyboard.
final class NonKeyPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
