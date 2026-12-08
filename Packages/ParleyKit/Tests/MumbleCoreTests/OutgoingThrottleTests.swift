import Foundation
import Testing
@testable import MumbleCore

struct OutgoingThrottleTests {
    private func frame(_ marker: UInt8) -> Frame {
        Frame(type: MessageType.textMessage.rawValue, payload: Data([marker]))
    }

    @Test func letsABurstThroughThenSpacesTheRestInOrder() throws {
        let start = ContinuousClock.now
        var throttle = OutgoingThrottle(now: start)
        var sent: [UInt8] = []
        for marker in UInt8(0)..<7 {
            sent += throttle.submit(frame(marker), now: start).map { $0.payload[0] }
        }
        #expect(sent == [0, 1, 2, 3]) // the burst
        #expect(throttle.queue.count == 3)
        let delay = try #require(throttle.delayUntilNext())
        #expect(delay > .milliseconds(1000) && delay < .milliseconds(1200))

        sent += throttle.drain(now: start + .milliseconds(1200)).map { $0.payload[0] }
        #expect(sent == [0, 1, 2, 3, 4])
        sent += throttle.drain(now: start + .seconds(10)).map { $0.payload[0] }
        #expect(sent == [0, 1, 2, 3, 4, 5, 6])
        #expect(throttle.delayUntilNext() == nil)
    }

    @Test func onlyUserCommandsAreLimited() {
        #expect(OutgoingThrottle.isLimited(.channelState))
        #expect(OutgoingThrottle.isLimited(.acl))
        #expect(!OutgoingThrottle.isLimited(.ping))
        #expect(!OutgoingThrottle.isLimited(.permissionQuery))
        #expect(!OutgoingThrottle.isLimited(.udpTunnel))
    }
}
