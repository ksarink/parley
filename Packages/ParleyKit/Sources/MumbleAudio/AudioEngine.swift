@preconcurrency import AVFoundation
import Foundation
import os

public enum AudioEngineError: Error, Equatable, CustomStringConvertible {
    case startFailed(String)

    public var description: String {
        switch self {
        case .startFailed(let reason): "Audio could not be started: \(reason)"
        }
    }
}

/// Microphone → `CapturePipeline`, `PlaybackMixer` → speakers.
///
/// Main-actor only, but never blocks it: the graph itself is built on `AudioGraphRunner`'s
/// queue. Each change asks for the latest wanted state, so a stop, restart or device change
/// while a start is under way always ends up in the right state.
@MainActor
public final class AudioEngine {
    public let mixer: PlaybackMixer
    public let capture: CapturePipeline

    /// Whether a microphone is in use (permission granted and an input device present).
    public private(set) var hasMicrophone = false
    public private(set) var isRunning = false
    /// Apple's voice processing: echo cancellation, noise suppression, automatic gain.
    /// Off by default: while it runs, macOS lowers the volume of other apps' audio (even at the
    /// lowest ducking level), and it isn't needed with headphones. Changing it restarts a
    /// running engine.
    public var usesVoiceProcessing: Bool {
        get { settings.usesVoiceProcessing }
        set { settings.usesVoiceProcessing = newValue }
    }
    /// UID of the microphone to use (`AudioDevice.id`); `nil` follows the system default.
    /// A device that isn't connected also means the default. Changing it restarts a running
    /// engine.
    public var inputDeviceUID: String? {
        get { settings.inputDeviceUID }
        set { settings.inputDeviceUID = newValue }
    }
    /// UID of the speakers or headphones to use; `nil` follows the system default. A device
    /// that isn't connected also means the default. Changing it restarts a running engine.
    public var outputDeviceUID: String? {
        get { settings.outputDeviceUID }
        set { settings.outputDeviceUID = newValue }
    }

    private var settings = AudioGraphSettings() {
        didSet { if settings != oldValue, isWanted, hasAskedForMicrophone { update() } }
    }
    /// Between `start()` and `stop()` (or a failure).
    private var isWanted = false
    private var hasAskedForMicrophone = false
    /// What the newest change asked the graph for; `nil`: stopped.
    private var requested: AudioGraphSettings?
    private var startError: AudioEngineError?

    private let runner: AudioGraphRunner
    private let requestMicrophoneAccess: @Sendable () async -> Bool
    /// Counts requested changes; only the newest one's outcome counts. Readable for tests.
    private(set) var revision = 0
    private var pendingUpdate: Task<Void, Never>?
    private var configurationTask: Task<Void, Never>?
    private var restartCheck: Task<Void, Never>?

    private static let log = Logger(subsystem: "Parley", category: "Audio")

    public init() throws(OpusError) {
        let mixer = try PlaybackMixer()
        let capture = try CapturePipeline()
        self.mixer = mixer
        self.capture = capture
        runner = AudioGraphRunner(graph: AudioGraph(mixer: mixer, capture: capture))
        requestMicrophoneAccess = Self.requestMicrophoneAccess
    }

    /// For tests: without real audio devices or the permission prompt.
    init(
        graph: sending any AudioGraphBuilding, requestMicrophoneAccess: @escaping @Sendable () async -> Bool
    ) throws(OpusError) {
        mixer = try PlaybackMixer()
        capture = try CapturePipeline()
        runner = AudioGraphRunner(graph: graph)
        self.requestMicrophoneAccess = requestMicrophoneAccess
    }

    /// Asks for microphone access (first time only), builds the graph and starts it. Without
    /// microphone access, playback still works. Returns once the engine runs, or without an
    /// error when `stop()` was called meanwhile.
    public func start() async throws(AudioEngineError) {
        isWanted = true
        let allowed = await requestMicrophoneAccess()
        guard isWanted else { return }
        hasAskedForMicrophone = true
        settings.withInput = allowed
        if requested != settings { update() }
        while let pendingUpdate { await pendingUpdate.value }
        if isWanted || isRunning { return }
        if let startError { throw startError }
    }

    /// Stops the engine, or a start that is still under way.
    public func stop() {
        configurationTask?.cancel()
        configurationTask = nil
        restartCheck?.cancel()
        restartCheck = nil
        isWanted = false
        startError = nil
        isRunning = false
        hasMicrophone = false
        update()
    }

    /// Rebuilds a running engine, e.g. when a chosen device was just plugged in.
    public func reselectDevices() {
        settings.rebuilds += 1
    }

    // MARK: - Changes

    /// Brings the graph to the currently wanted state, in the background.
    private func update() {
        revision += 1
        let revision = revision
        let target = isWanted ? settings : nil
        requested = target
        runner.announce(revision)
        pendingUpdate = Task {
            let outcome = await runner.apply(target, revision: revision)
            guard revision == self.revision else { return } // a newer change is pending
            pendingUpdate = nil
            finish(outcome)
        }
    }

    private func finish(_ outcome: AudioGraphRunner.Outcome) {
        switch outcome {
        case .running(let hasMicrophone):
            isRunning = true
            self.hasMicrophone = hasMicrophone
            startError = nil
            if configurationTask == nil { observeConfigurationChanges() }
        case .failed(let error):
            isWanted = false
            requested = nil
            isRunning = false
            hasMicrophone = false
            startError = error
        case .stopped, .superseded:
            break
        }
    }

    /// The engine stops itself when devices or formats change; rebuild it.
    private func observeConfigurationChanges() {
        let notifications = NotificationCenter.default.notifications(named: .AVAudioEngineConfigurationChange)
        configurationTask = Task { [weak self] in
            for await _ in notifications.map({ _ in () }) {
                guard let self else { return }
                self.scheduleRestartCheck()
            }
        }
    }

    /// Echo cancellation reports a configuration change right after every start, and device
    /// switches often send several in a row. Rebuilding each time switches the microphone off
    /// and on (the menu bar indicator flickers), so wait for things to settle and only rebuild
    /// if the engine really stopped.
    private func scheduleRestartCheck() {
        restartCheck?.cancel()
        restartCheck = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled, let self else { return }
            while let pendingUpdate = self.pendingUpdate { await pendingUpdate.value }
            guard !Task.isCancelled, self.isRunning else { return }
            let hasStopped = await self.runner.hasStoppedItself()
            guard !Task.isCancelled, self.isRunning, self.pendingUpdate == nil else { return }
            if hasStopped {
                Self.log.notice("Audio configuration changed; restarting")
                self.reselectDevices()
            } else {
                Self.log.notice("Audio configuration changed; engine still running, keeping it")
            }
        }
    }

    private nonisolated static func requestMicrophoneAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: true
        case .notDetermined: await AVCaptureDevice.requestAccess(for: .audio)
        default: false
        }
    }
}
