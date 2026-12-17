import Foundation
import Synchronization

/// Mixes the voices of all remote speakers.
///
/// - `receive` is called by the network side (TCP and UDP, possibly at the same time).
/// - `render` is called by the real-time audio thread; it never allocates, locks or waits.
/// - `talkingSessions`, `isDeafened` and `volume` may be used from anywhere.
///
/// Holds a fixed set of `VoiceStream`s, assigned to speakers on demand and released by the
/// render thread when a speaker has finished. More simultaneous speakers than streams are
/// not heard (desktop Mumble behaves the same with its limited output buffers).
public final class PlaybackMixer: Sendable {
    private let streams: [VoiceStream]
    private let deafened = Atomic<Bool>(false)
    /// Linear output gain, as `Float` bits.
    private let gain = Atomic<UInt32>(Float(1).bitPattern)

    private struct Assignments {
        var streamForSession: [UInt32: Int] = [:]
        var nextGeneration: UInt64 = 1
    }
    /// Network-side bookkeeping. Never touched by the render thread.
    private let assignments = Mutex(Assignments())

    public init(maxSpeakers: Int = 32) throws(OpusError) {
        var streams: [VoiceStream] = []
        for _ in 0..<maxSpeakers {
            streams.append(try VoiceStream())
        }
        self.streams = streams
    }

    /// Silences all output (deafen). Incoming audio keeps being processed so that talking
    /// indicators still work.
    public var isDeafened: Bool {
        get { deafened.load(ordering: .relaxed) }
        set { deafened.store(newValue, ordering: .relaxed) }
    }

    /// Output volume as a linear factor (1 = unchanged, 2 = twice as loud). Loud voices are
    /// limited rather than clipped.
    public var volume: Float {
        get { Float(bitPattern: gain.load(ordering: .relaxed)) }
        set { gain.store(max(0, newValue).bitPattern, ordering: .relaxed) }
    }

    // MARK: - Network side

    /// Queues one Opus packet from `session` for playback. Returns `false` if it was dropped
    /// (too large, too many speakers, or the speaker's queue is full).
    @discardableResult
    public func receive(session: UInt32, frameNumber: UInt64, opus: Data, isTerminator: Bool, volume: Float = 1) -> Bool {
        guard !opus.isEmpty, opus.count <= VoiceStream.maxPacketSize else { return false }
        return opus.withUnsafeBytes { payload in
            assignments.withLock { assignments in
                var header = PacketRing.Header(frameNumber: frameNumber, isTerminator: isTerminator, volume: volume)

                if let index = assignments.streamForSession[session] {
                    let stream = streams[index]
                    let generation = stream.generation.load(ordering: .acquiring)
                    if generation != 0, stream.session.load(ordering: .relaxed) == session {
                        header.generation = generation
                        let pushed = stream.ring.push(header, payload: payload)
                        // Still ours after the push? Otherwise the render thread released the stream
                        // in between and will discard the packet: claim a stream again below.
                        if stream.generation.load(ordering: .acquiring) == generation { return pushed }
                    }
                    assignments.streamForSession[session] = nil
                }

                guard let index = streams.firstIndex(where: { $0.generation.load(ordering: .acquiring) == 0 }) else {
                    return false
                }
                let stream = streams[index]
                let generation = assignments.nextGeneration
                assignments.nextGeneration += 1
                assignments.streamForSession = assignments.streamForSession.filter { $0.value != index }
                assignments.streamForSession[session] = index
                stream.session.store(session, ordering: .relaxed)
                // Only the network side changes a stream away from 0, so this cannot race.
                stream.generation.store(generation, ordering: .releasing)
                header.generation = generation
                return stream.ring.push(header, payload: payload)
            }
        }
    }

    /// Drops every speaker and all audio queued for them, e.g. when leaving a server: the
    /// mixer outlives connections, and a stopped engine would otherwise keep half-played
    /// speech and replay it on the next start. Safe while rendering: packets already queued
    /// carry a generation that is never handed out again, so the render thread discards them.
    public func reset() {
        assignments.withLock { assignments in
            assignments.streamForSession.removeAll()
            for stream in streams {
                stream.generation.store(0, ordering: .releasing)
                stream.isTalking.store(false, ordering: .relaxed)
            }
        }
    }

    /// Sessions whose audio is playing right now.
    public func talkingSessions() -> Set<UInt32> {
        var result = Set<UInt32>()
        for stream in streams where stream.generation.load(ordering: .acquiring) != 0 {
            if stream.isTalking.load(ordering: .relaxed) {
                result.insert(stream.session.load(ordering: .relaxed))
            }
        }
        return result
    }

    // MARK: - Render thread

    /// Writes `frameCount` mixed mono samples (48 kHz) to `output`.
    public func render(into output: UnsafeMutablePointer<Float>, frameCount: Int) {
        output.update(repeating: 0, count: frameCount)
        for stream in streams {
            stream.render(into: output, count: frameCount)
        }
        if deafened.load(ordering: .relaxed) {
            output.update(repeating: 0, count: frameCount)
        } else {
            let gain = Float(bitPattern: self.gain.load(ordering: .relaxed))
            for i in 0..<frameCount {
                output[i] = min(1, max(-1, output[i] * gain))
            }
        }
    }
}
