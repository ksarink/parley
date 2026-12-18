import Foundation
import Synchronization

/// Runs audio graph changes one after the other, off the main thread: creating Apple's voice
/// processing alone takes most of a second.
final class AudioGraphRunner: @unchecked Sendable {
    enum Outcome: Sendable, Equatable {
        case stopped
        case running(hasMicrophone: Bool)
        case failed(AudioEngineError)
        /// Skipped: a newer change was requested before this one's turn came.
        case superseded
    }

    /// Not above `default`: starting and releasing an `AVAudioEngine` waits for system audio threads
    /// of that priority, and waiting for a lower one is a priority inversion (Xcode: "hang risk").
    private let queue = DispatchQueue(label: "parley.audio-graph", qos: .default)
    private let latestRevision = Atomic<Int>(0)

    // Queue-confined state.
    private let graph: any AudioGraphBuilding
    private var current: (settings: AudioGraphSettings, hasMicrophone: Bool)?

    init(graph: sending any AudioGraphBuilding) {
        self.graph = graph
    }

    /// Makes `revision` the newest change; older ones that haven't begun are skipped.
    func announce(_ revision: Int) {
        latestRevision.store(revision, ordering: .releasing)
    }

    /// Brings the graph to `target` (`nil`: stopped). Keeps a running graph that already
    /// matches, e.g. after a stop and start in quick succession.
    func apply(_ target: AudioGraphSettings?, revision: Int) async -> Outcome {
        await withCheckedContinuation { continuation in
            queue.async {
                guard revision == self.latestRevision.load(ordering: .acquiring) else {
                    return continuation.resume(returning: .superseded)
                }
                continuation.resume(returning: self.change(to: target))
            }
        }
    }

    /// Whether the graph should be running but stopped itself (devices or formats changed).
    func hasStoppedItself() async -> Bool {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: self.current != nil && !self.graph.isRunning) }
        }
    }

    private func change(to target: AudioGraphSettings?) -> Outcome {
        if let target, let current, current.settings == target, graph.isRunning {
            return .running(hasMicrophone: current.hasMicrophone)
        }
        if current != nil {
            graph.tearDown()
            current = nil
        }
        guard let target else { return .stopped }
        do throws(AudioEngineError) {
            let hasMicrophone = try graph.build(target)
            current = (target, hasMicrophone)
            return .running(hasMicrophone: hasMicrophone)
        } catch {
            return .failed(error)
        }
    }
}
