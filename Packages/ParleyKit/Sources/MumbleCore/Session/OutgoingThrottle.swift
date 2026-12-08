import os

/// Keeps user commands under the server's flood protection.
///
/// Mumble servers allow each client a burst of `messageburst` (default 5) such messages, then
/// `messagelimit` (default 1) per second, and silently drop the rest. Commands that would
/// exceed it wait here instead and leave in order.
struct OutgoingThrottle {
    /// Message types the server counts.
    static func isLimited(_ type: MessageType) -> Bool {
        switch type {
        case .userState, .channelState, .channelRemove, .acl, .textMessage, .userRemove: true
        default: false
        }
    }

    /// A little below the server's defaults, so timing differences never tip it over.
    var capacity: Double = 4
    var perSecond: Double = 0.9

    private var tokens: Double
    private var lastRefill: ContinuousClock.Instant
    private(set) var queue: [Frame] = []

    init(now: ContinuousClock.Instant = .now) {
        tokens = capacity
        lastRefill = now
    }

    /// Takes a frame; returns the frames that may be sent now (in order).
    mutating func submit(_ frame: Frame, now: ContinuousClock.Instant = .now) -> [Frame] {
        queue.append(frame)
        return drain(now: now)
    }

    /// The frames whose turn has come.
    mutating func drain(now: ContinuousClock.Instant = .now) -> [Frame] {
        refill(now: now)
        var ready: [Frame] = []
        while !queue.isEmpty, tokens >= 1 {
            tokens -= 1
            ready.append(queue.removeFirst())
        }
        return ready
    }

    /// How long until the next queued frame may go; nil when nothing waits.
    func delayUntilNext() -> Duration? {
        guard !queue.isEmpty else { return nil }
        return .milliseconds(Int64(max(0, 1 - tokens) / perSecond * 1000) + 10)
    }

    private mutating func refill(now: ContinuousClock.Instant) {
        let elapsed = now - lastRefill
        let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        tokens = min(capacity, tokens + seconds * perSecond)
        lastRefill = now
    }
}

extension Session {
    /// Sends throttled commands as their turn comes.
    func scheduleThrottleDrain() {
        guard throttleTask == nil, let delay = throttle.delayUntilNext() else { return }
        throttleLog.notice("Holding \(self.throttle.queue.count) command(s) back for the server's flood protection")
        throttleTask = Task { [weak self] in
            try? await Task.sleep(for: delay)
            await self?.drainThrottle()
        }
    }

    private func drainThrottle() {
        throttleTask = nil
        guard let channel, state.isActive else { return }
        throttle.drain().forEach(channel.send)
        scheduleThrottleDrain()
    }
}

private let throttleLog = Logger(subsystem: "Parley", category: "Session")
