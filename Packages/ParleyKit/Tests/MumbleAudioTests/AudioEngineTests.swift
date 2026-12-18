import Foundation
@testable import MumbleAudio
import Synchronization
import Testing

/// The engine's start/stop ordering, with a fake graph instead of real audio devices.
@MainActor
@Suite struct AudioEngineTests {
    private let log = GraphLog()

    private func makeEngine() throws -> AudioEngine {
        try AudioEngine(graph: FakeGraph(log: log), requestMicrophoneAccess: { true })
    }

    /// Waits for something that is certain to happen. The limit only ends a broken test, so
    /// it's generous: CI machines can be very slow.
    private func wait(until condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(30)
        while !condition() {
            try #require(ContinuousClock.now < deadline, "waited too long")
            try await Task.sleep(for: .milliseconds(2))
        }
    }

    @Test func buildsOffTheMainThread() async throws {
        let engine = try makeEngine()
        try await engine.start()
        #expect(engine.isRunning)
        #expect(engine.hasMicrophone)
        #expect(log.builds.count == 1)
        #expect(!log.usedMainThread)
    }

    @Test func simultaneousStartsBuildOnce() async throws {
        let engine = try makeEngine()
        async let first: Void = engine.start()
        async let second: Void = engine.start()
        _ = try await (first, second)
        #expect(engine.isRunning)
        #expect(log.builds.count == 1)
    }

    @Test func stopDuringStartEndsStopped() async throws {
        let engine = try makeEngine()
        log.holdBuilds()
        defer { log.releaseBuilds() }
        let start = Task { try await engine.start() }
        try await wait { log.isBuilding }
        engine.stop()
        log.releaseBuilds()
        try await start.value // no error: it was stopped on purpose
        #expect(!engine.isRunning)
        #expect(!log.isRunning)
    }

    @Test func startAfterStopDuringStartEndsRunning() async throws {
        let engine = try makeEngine()
        log.holdBuilds()
        defer { log.releaseBuilds() }
        let first = Task { try await engine.start() }
        try await wait { log.isBuilding }
        engine.stop()
        let second = Task { try await engine.start() }
        try await wait { engine.revision == 3 } // start, stop, start
        log.releaseBuilds()
        try await second.value
        try await first.value
        #expect(engine.isRunning)
        #expect(log.isRunning)
        // The stop never got its turn, so the graph was kept: no flicker.
        #expect(log.builds.count == 1)
    }

    @Test func settingChangedDuringStartIsUsed() async throws {
        let engine = try makeEngine()
        log.holdBuilds()
        defer { log.releaseBuilds() }
        let start = Task { try await engine.start() }
        try await wait { log.isBuilding }
        engine.inputDeviceUID = "other"
        log.releaseBuilds()
        try await start.value
        #expect(engine.isRunning)
        #expect(log.builds.map(\.inputDeviceUID) == [nil, "other"])
    }

    @Test func reselectingRebuildsOnlyWhileRunning() async throws {
        let engine = try makeEngine()
        engine.reselectDevices()
        #expect(log.builds.isEmpty)
        try await engine.start()
        engine.reselectDevices()
        try await wait { log.builds.count == 2 }
        engine.stop()
        engine.usesVoiceProcessing = true
        try await engine.start()
        #expect(log.builds.last?.usesVoiceProcessing == true)
        #expect(log.builds.count == 3)
    }

    @Test func failureIsReportedAndCanBeRetried() async throws {
        let engine = try makeEngine()
        log.fails = true
        await #expect(throws: AudioEngineError.startFailed("test")) { try await engine.start() }
        #expect(!engine.isRunning)
        log.fails = false
        try await engine.start()
        #expect(engine.isRunning)
    }
}

private final class GraphLog: Sendable {
    private struct State {
        var builds: [AudioGraphSettings] = []
        var isBuilding = false
        var isRunning = false
        var usedMainThread = false
        var fails = false
    }
    private let state = Mutex(State())
    private let gate = NSCondition()
    private let isHeld = Mutex(false)

    var builds: [AudioGraphSettings] { state.withLock { $0.builds } }
    var isBuilding: Bool { state.withLock { $0.isBuilding } }
    var isRunning: Bool { state.withLock { $0.isRunning } }
    var usedMainThread: Bool { state.withLock { $0.usedMainThread } }
    var fails: Bool {
        get { state.withLock { $0.fails } }
        set { state.withLock { $0.fails = newValue } }
    }

    /// Makes builds wait until `releaseBuilds()`, so a test can act during one.
    func holdBuilds() { isHeld.withLock { $0 = true } }

    func releaseBuilds() {
        gate.lock()
        isHeld.withLock { $0 = false }
        gate.broadcast()
        gate.unlock()
    }

    func waitWhileHeld() {
        gate.lock()
        while isHeld.withLock({ $0 }) { gate.wait() }
        gate.unlock()
    }

    func begin(_ settings: AudioGraphSettings) {
        let isMain = Thread.isMainThread
        state.withLock {
            $0.builds.append(settings)
            $0.isBuilding = true
            $0.usedMainThread = $0.usedMainThread || isMain
        }
    }

    func end(running: Bool) {
        state.withLock {
            $0.isBuilding = false
            $0.isRunning = running
        }
    }
}

private final class FakeGraph: AudioGraphBuilding {
    private let log: GraphLog

    init(log: GraphLog) {
        self.log = log
    }

    var isRunning: Bool { log.isRunning }

    func build(_ settings: AudioGraphSettings) throws(AudioEngineError) -> Bool {
        log.begin(settings)
        log.waitWhileHeld()
        let fails = log.fails
        log.end(running: !fails)
        if fails { throw .startFailed("test") }
        return settings.withInput
    }

    func tearDown() { log.end(running: false) }
}
