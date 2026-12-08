/// Which channel positions to change so that a channel ends up at a given place among its
/// (new) siblings. Mumble sorts siblings by position, then name; positions are per channel.
public enum ChannelOrdering {
    /// New positions that put `moved` at `index` among `siblings` (the other channels under
    /// the target parent, in display order, without `moved`). Changes only `moved` when a
    /// position fits; otherwise renumbers in steps of 10, leaving out unchanged channels.
    public static func positions(placing moved: Channel, at index: Int, among siblings: [Channel]) -> [ChannelID: Int32] {
        let index = max(0, min(index, siblings.count))
        let previous = index > 0 ? siblings[index - 1] : nil
        let next = index < siblings.count ? siblings[index] : nil
        var candidates: [Int32] = []
        switch (previous, next) {
        case let (previous?, next?):
            candidates = [previous.position + (next.position - previous.position) / 2, previous.position, next.position]
        case let (previous?, nil):
            candidates = [previous.position, previous.position &+ 10]
        case let (nil, next?):
            candidates = [next.position, next.position &- 10]
        case (nil, nil):
            candidates = [moved.position]
        }
        let desired = siblings.map(\.id).inserted(moved.id, at: index)
        for position in candidates {
            var candidate = moved
            candidate.position = position
            if (siblings + [candidate]).sorted(by: ServerModel.displayOrder).map(\.id) == desired {
                return position == moved.position ? [:] : [moved.id: position]
            }
        }
        var renumbered: [ChannelID: Int32] = [:]
        let all = siblings.inserted(moved, at: index)
        for (offset, channel) in all.enumerated() where channel.position != Int32(offset * 10) || channel.id == moved.id {
            renumbered[channel.id] = Int32(offset * 10)
        }
        return renumbered
    }
}

private extension Array {
    func inserted(_ element: Element, at index: Int) -> [Element] {
        var copy = self
        copy.insert(element, at: index)
        return copy
    }
}
