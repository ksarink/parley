import Foundation
import Testing
@testable import MumbleAudio

private extension PlaybackMixer {
    func render(into buffer: inout [Float]) {
        buffer.withUnsafeMutableBufferPointer { pointer in
            if let base = pointer.baseAddress { render(into: base, frameCount: pointer.count) }
        }
    }
}

struct PlaybackMixerTests {
    /// `count` 20 ms Opus packets of a 440 Hz sine.
    private func sinePackets(_ count: Int) throws -> [Data] {
        let encoder = try OpusEncoder(bitrate: 40_000)
        return try (0..<count).map { packet in
            let pcm = (0..<960).map { i in 0.5 * sin(2 * .pi * 440 * Float(packet * 960 + i) / 48_000) }
            return Data(try encoder.encode(pcm))
        }
    }

    /// Renders `chunks` × 10 ms and returns the RMS of each chunk.
    @discardableResult
    private func render(_ mixer: PlaybackMixer, chunks: Int, each: ((Int) -> Void)? = nil) -> [Float] {
        var buffer = [Float](repeating: 0, count: 480)
        return (0..<chunks).map { index in
            mixer.render(into: &buffer)
            each?(index)
            return sqrt(buffer.map { $0 * $0 }.reduce(0, +) / 480)
        }
    }

    private func send(_ packets: [Data], from session: UInt32, to mixer: PlaybackMixer, firstFrame: UInt64 = 0) {
        for (index, packet) in packets.enumerated() {
            let ok = mixer.receive(
                session: session, frameNumber: firstFrame + UInt64(index * 2), opus: packet,
                isTerminator: index == packets.count - 1
            )
            #expect(ok)
        }
    }

    @Test func playsReceivedVoiceAndEndsOnTerminator() throws {
        let mixer = try PlaybackMixer(maxSpeakers: 4)
        send(try sinePackets(10), from: 7, to: mixer)

        var talkingWhilePlaying = false
        let levels = render(mixer, chunks: 40) { index in
            if index == 5 { talkingWhilePlaying = mixer.talkingSessions() == [7] }
        }
        #expect(talkingWhilePlaying)
        #expect(levels.filter { $0 > 0.1 }.count >= 15, "\(levels)") // ~200 ms of audible sine
        #expect(mixer.talkingSessions().isEmpty)
        #expect(levels.suffix(10).allSatisfy { $0 == 0 })
    }

    @Test func speakerWithoutTerminatorTimesOut() throws {
        let mixer = try PlaybackMixer(maxSpeakers: 1)
        var packets = try sinePackets(5)
        packets.removeLast() // no terminator arrives
        for (index, packet) in packets.enumerated() {
            mixer.receive(session: 3, frameNumber: UInt64(index * 2), opus: packet, isTerminator: false)
        }
        render(mixer, chunks: 40)
        #expect(mixer.talkingSessions().isEmpty)
        // The stream is free again for someone else.
        #expect(mixer.receive(session: 4, frameNumber: 0, opus: packets[0], isTerminator: true))
    }

    @Test func resetDropsHalfPlayedSpeech() throws {
        let mixer = try PlaybackMixer(maxSpeakers: 2)
        let packets = try sinePackets(20)
        send(packets, from: 5, to: mixer)
        render(mixer, chunks: 5) // speaking, then the engine stops (no more renders)
        #expect(mixer.talkingSessions() == [5])

        mixer.reset()
        #expect(mixer.talkingSessions().isEmpty)
        // The engine starts again for the next server: the old speech must not come back.
        let levels = render(mixer, chunks: 40)
        #expect(levels.allSatisfy { $0 == 0 }, "\(levels)")
        #expect(mixer.talkingSessions().isEmpty)

        // Someone with the same session number on the new server is heard normally.
        send(Array(packets.prefix(10)), from: 5, to: mixer)
        #expect(render(mixer, chunks: 30).filter { $0 > 0.1 }.count >= 15)
    }

    @Test func deafenSilencesOutputButKeepsIndicators() throws {
        let mixer = try PlaybackMixer(maxSpeakers: 2)
        mixer.isDeafened = true
        send(try sinePackets(10), from: 1, to: mixer)
        var talking = false
        let levels = render(mixer, chunks: 10) { _ in talking = talking || mixer.talkingSessions() == [1] }
        #expect(levels.allSatisfy { $0 == 0 })
        #expect(talking)
    }

    @Test func mixesTwoSpeakers() throws {
        let mixer = try PlaybackMixer(maxSpeakers: 2)
        let packets = try sinePackets(10)
        send(packets, from: 1, to: mixer)
        send(packets, from: 2, to: mixer, firstFrame: 5000)
        var both = false
        render(mixer, chunks: 6) { _ in both = both || mixer.talkingSessions() == [1, 2] }
        #expect(both)
    }

    @Test func moreSpeakersThanStreamsAreDropped() throws {
        let mixer = try PlaybackMixer(maxSpeakers: 2)
        let packet = try sinePackets(1)[0]
        #expect(mixer.receive(session: 1, frameNumber: 0, opus: packet, isTerminator: false))
        #expect(mixer.receive(session: 2, frameNumber: 0, opus: packet, isTerminator: false))
        #expect(!mixer.receive(session: 3, frameNumber: 0, opus: packet, isTerminator: false))
        // A known speaker keeps their stream.
        #expect(mixer.receive(session: 1, frameNumber: 2, opus: packet, isTerminator: true))
    }

    @Test func rejectsEmptyAndOversizedPackets() throws {
        let mixer = try PlaybackMixer(maxSpeakers: 1)
        #expect(!mixer.receive(session: 1, frameNumber: 0, opus: Data(), isTerminator: false))
        #expect(!mixer.receive(session: 1, frameNumber: 0, opus: Data(count: VoiceStream.maxPacketSize + 1), isTerminator: false))
    }

    /// Random bytes as Opus must neither crash nor produce out-of-range samples.
    @Test func garbagePacketsAreSurvivable() throws {
        let mixer = try PlaybackMixer(maxSpeakers: 4)
        var generator = SystemRandomNumberGenerator()
        var buffer = [Float](repeating: 0, count: 480)
        for round in 0..<300 {
            let length = Int.random(in: 1...300, using: &generator)
            let bytes = Data((0..<length).map { _ in UInt8.random(in: 0...255, using: &generator) })
            mixer.receive(
                session: UInt32(round % 6), frameNumber: UInt64.random(in: 0...1_000_000, using: &generator),
                opus: bytes, isTerminator: Bool.random()
            )
            mixer.render(into: &buffer)
            #expect(buffer.allSatisfy { $0.isFinite && abs($0) <= 1 })
        }
    }

    /// Network thread receives while a "render thread" renders, as in the app.
    @Test func concurrentReceiveAndRender() async throws {
        let mixer = try PlaybackMixer(maxSpeakers: 3)
        let packets = try sinePackets(50)
        let renderer = Task.detached {
            var buffer = [Float](repeating: 0, count: 256)
            for _ in 0..<2_000 {
                mixer.render(into: &buffer)
                await Task.yield()
            }
        }
        for burst in 0..<20 {
            for session: UInt32 in 1...5 {
                for (index, packet) in packets.prefix(5).enumerated() {
                    mixer.receive(
                        session: session, frameNumber: UInt64(burst * 10 + index * 2), opus: packet,
                        isTerminator: index == 4
                    )
                }
            }
            await Task.yield()
        }
        await renderer.value
    }
}
