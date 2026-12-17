import Foundation
@testable import MumbleAudio
import Synchronization
import Testing

/// The engine's start/stop ordering, with a fake graph instead of real audio devices.
@MainActor
@Suite struct AudioEngineTests {
    private let log = GraphLog()

    private func makeEngine(buildTime: TimeInterval = 0.05) throws -> AudioEngine {
        try AudioEngine(graph: FakeGraph(log: log, buildTime: buildTime), requestMicrophoneAccess: { true })
    }

    /// Waits until the graph's queue did everything requested so far.
    private func waitForBuilds(_ count: Int) async throws {
        for _ in 0..<500 where log.builds.count < count { try await Task.sleep(for: .milliseconds(10)) }
        #expect(log.builds.count == count)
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
        let engine = try makeEngine(buildTime: 0.2)
        let start = Task { try await engine.start() }
        for _ in 0..<500 where !log.isBuilding { try await Task.sleep(for: .milliseconds(1)) }
        engine.stop()
        try await start.value // no error: it was stopped on purpose
        #expect(!engine.isRunning)
        #expect(!log.isRunning)
    }

    @Test func startAfterStopDuringStartEndsRunning() async throws {
        let engine = try makeEngine(buildTime: 0.2)
        let first = Task { try await engine.start() }
        for _ in 0..<500 where !log.isBuilding { try await Task.sleep(for: .milliseconds(1)) }
        engine.stop()
        try await engine.start()
        try await first.value
        #expect(engine.isRunning)
        #expect(log.isRunning)
        // The stop never got its turn, so the graph was kept: no flicker.
        #expect(log.builds.count == 1)
    }

    @Test func settingChangedDuringStartIsUsed() async throws {
        let engine = try makeEngine(buildTime: 0.2)
        let start = Task { try await engine.start() }
        for _ in 0..<500 where !log.isBuilding { try await Task.sleep(for: .milliseconds(1)) }
        engine.inputDeviceUID = "other"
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
        try await waitForBuilds(2)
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

    var builds: [AudioGraphSettings] { state.withLock { $0.builds } }
    var isBuilding: Bool { state.withLock { $0.isBuilding } }
    var isRunning: Bool { state.withLock { $0.isRunning } }
    var usedMainThread: Bool { state.withLock { $0.usedMainThread } }
    var fails: Bool {
        get { state.withLock { $0.fails } }
        set { state.withLock { $0.fails = newValue } }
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
    private let buildTime: TimeInterval

    init(log: GraphLog, buildTime: TimeInterval) {
        self.log = log
        self.buildTime = buildTime
    }

    var isRunning: Bool { log.isRunning }

    func build(_ settings: AudioGraphSettings) throws(AudioEngineError) -> Bool {
        log.begin(settings)
        Thread.sleep(forTimeInterval: buildTime)
        let fails = log.fails
        log.end(running: !fails)
        if fails { throw .startFailed("test") }
        return settings.withInput
    }

    func tearDown() { log.end(running: false) }
}
