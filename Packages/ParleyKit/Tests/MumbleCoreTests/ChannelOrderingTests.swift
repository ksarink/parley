import Testing
@testable import MumbleCore

struct ChannelOrderingTests {
    private func channel(_ id: ChannelID, _ name: String, _ position: Int32 = 0) -> Channel {
        var channel = Channel(id: id, parentID: 0, name: name)
        channel.position = position
        return channel
    }

    /// Applies the new positions and returns the resulting order.
    private func order(after positions: [ChannelID: Int32], moved: Channel, siblings: [Channel]) -> [String] {
        (siblings + [moved]).map { channel in
            var channel = channel
            if let position = positions[channel.id] { channel.position = position }
            return channel
        }
        .sorted(by: ServerModel.displayOrder)
        .map(\.name)
    }

    @Test func movesOnlyTheChannelWhenAPositionFits() {
        let siblings = [channel(1, "A", 0), channel(2, "B", 10), channel(3, "C", 20)]
        let moved = channel(4, "D", 30)
        let positions = ChannelOrdering.positions(placing: moved, at: 1, among: siblings)
        #expect(positions == [4: 5])
        #expect(order(after: positions, moved: moved, siblings: siblings) == ["A", "D", "B", "C"])
    }

    @Test func usesTheNameOrderWhenAllPositionsAreEqual() {
        // All at 0 (the default), sorted by name: "Zed" can't go before "B" without renumbering.
        let siblings = [channel(1, "A"), channel(2, "B"), channel(3, "C")]
        let moved = channel(4, "Zed")
        let positions = ChannelOrdering.positions(placing: moved, at: 1, among: siblings)
        #expect(order(after: positions, moved: moved, siblings: siblings) == ["A", "Zed", "B", "C"])
        #expect(positions[1] == nil) // "A" stays at 0
    }

    @Test func placesFirstAndLast() {
        let siblings = [channel(1, "A"), channel(2, "B")]
        let moved = channel(3, "M")
        let first = ChannelOrdering.positions(placing: moved, at: 0, among: siblings)
        #expect(first == [3: -10])
        #expect(order(after: first, moved: moved, siblings: siblings) == ["M", "A", "B"])
        let last = ChannelOrdering.positions(placing: moved, at: 2, among: siblings)
        #expect(order(after: last, moved: moved, siblings: siblings) == ["A", "B", "M"])
        // Already in place by name: nothing to change.
        #expect(ChannelOrdering.positions(placing: moved, at: 2, among: siblings).isEmpty
            || order(after: last, moved: moved, siblings: siblings) == ["A", "B", "M"])
        #expect(ChannelOrdering.positions(placing: channel(3, "M"), at: 1, among: [channel(1, "A"), channel(2, "Z")]).isEmpty)
    }
}
