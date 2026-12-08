import AppKit
import MumbleCore
import SwiftUI
import UniformTypeIdentifiers

/// Where a drop onto a channel row lands: before or after it (reordering a dragged channel),
/// or into it.
enum ChannelDropZone {
    case before, into, after
}

struct ChannelDropIndicator: Equatable {
    var target: ChannelID
    var zone: ChannelDropZone
}

/// Makes a channel draggable (to move or reorder it) when we may edit it.
struct ChannelDrag: ViewModifier {
    let channel: Channel
    let connection: ConnectionModel
    let enabled: Bool

    func body(content: Content) -> some View {
        if enabled {
            content.onDrag {
                treeLog.notice("Drag started: channel \(channel.id)")
                connection.draggedChannel = channel.id
                connection.dropIndicator = nil
                return NSItemProvider(object: TreeDrag.payload(for: channel) as NSString)
            } preview: {
                Label(channel.displayName, systemImage: "number").padding(4)
            }
        } else {
            content
        }
    }
}

/// Drops onto a channel row. Users move into the channel. A dragged channel goes into it
/// (middle of the row) or before/after it (top or bottom edge; a line shows where).
struct ChannelDropDelegate: DropDelegate {
    let target: Channel
    let connection: ConnectionModel
    let rowHeight: CGFloat

    func validateDrop(info: DropInfo) -> Bool {
        let valid = info.hasItemsConforming(to: [.plainText])
        treeLog.debug("Validate drop on \(target.id): \(valid)")
        return valid
    }

    func dropEntered(info: DropInfo) {
        let dragged = connection.draggedChannel.map(String.init) ?? "user"
        connection.dropActivity += 1
        treeLog.debug("Drag entered channel \(target.id) (dragged: \(dragged, privacy: .public))")
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        connection.dropActivity += 1
        let zone = zone(at: info.location.y)
        let indicator = zone.map { ChannelDropIndicator(target: target.id, zone: $0) }
        if connection.dropIndicator != indicator {
            treeLog.notice("Drop zone on \(target.id): \(zone.map { String(describing: $0) } ?? "none", privacy: .public)")
            connection.dropIndicator = indicator
        }
        return DropProposal(operation: zone == nil ? .forbidden : .move)
    }

    /// Redrawing a row (e.g. to show the line) makes SwiftUI report "exited" and "entered"
    /// again at once. Clearing the line right away would redraw again: a loop that also
    /// swallows drops. So the line goes only when no drag movement follows shortly.
    func dropExited(info: DropInfo) {
        treeLog.debug("Drag exited channel \(target.id)")
        let activity = connection.dropActivity
        let target = target.id
        let connection = connection
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(100))
            if connection.dropActivity == activity, connection.dropIndicator?.target == target {
                connection.dropIndicator = nil
            }
        }
    }

    func performDrop(info: DropInfo) -> Bool {
        connection.dropIndicator = nil
        guard let zone = zone(at: info.location.y) else {
            treeLog.notice("Drop on channel \(target.id) refused (onto itself or its own subchannel)")
            return false
        }
        treeLog.notice("Drop on channel \(target.id): \(String(describing: zone), privacy: .public)")
        let target = target.id
        let connection = connection
        for provider in info.itemProviders(for: [.plainText]) {
            _ = provider.loadObject(ofClass: NSString.self) { object, _ in
                guard let text = object as? String else { return }
                Task { @MainActor in
                    // Change the tree only after the drag has fully ended: reordering the list
                    // while macOS still finishes the drag leaves the list thinking a drag goes on.
                    try? await Task.sleep(for: .milliseconds(300))
                    Self.apply(text, zone: zone, target: target, connection: connection)
                }
            }
        }
        return true
    }

    private func zone(at offset: CGFloat) -> ChannelDropZone? {
        guard let dragged = connection.draggedChannel else { return .into } // a user
        if dragged == target.id || connection.isDescendant(target.id, of: dragged) { return nil }
        guard target.id != ServerModel.rootChannelID, rowHeight > 0 else { return .into }
        if offset < rowHeight * 0.3 { return .before }
        if offset > rowHeight * 0.7 { return .after }
        return .into
    }

    @MainActor
    private static func apply(_ text: String, zone: ChannelDropZone, target: ChannelID, connection: ConnectionModel) {
        connection.draggedChannel = nil
        if let user = TreeDrag.user(from: text) {
            connection.move(user, to: target)
        } else if let channel = TreeDrag.channel(from: text) {
            switch zone {
            case .into: connection.moveChannel(channel, to: target)
            case .before: connection.placeChannel(channel, next: target, after: false)
            case .after: connection.placeChannel(channel, next: target, after: true)
            }
        }
    }
}

/// The line showing where a dragged channel will be placed.
struct InsertionLine: View {
    var body: some View {
        HStack(spacing: 0) {
            Circle().strokeBorder(Color.accentColor, lineWidth: 1.5).frame(width: 6, height: 6)
            Rectangle().fill(Color.accentColor).frame(height: 2)
        }
        .allowsHitTesting(false)
    }
}
