import CoreGraphics
import Foundation

/// Listens to modifier key changes (`flagsChanged`) in every app, for push to talk in the
/// background. A listen-only event tap on its own thread: it never holds up events, and
/// Parley's main thread isn't involved. (`NSEvent.addGlobalMonitorForEvents` made Parley
/// receive no input at all on macOS 27, also with every permission granted.)
///
/// Needs Input Monitoring (`CGPreflightListenEventAccess`); without it, `start` fails.
final class ModifierKeyTap: @unchecked Sendable {
    /// Key code and the event's raw flags (including the device-dependent left/right bits).
    typealias Handler = @Sendable (_ keyCode: UInt16, _ flags: UInt64) -> Void

    private let handler: Handler
    private let lock = NSLock()
    private var tap: CFMachPort?
    private var runLoop: CFRunLoop?

    init(handler: @escaping Handler) {
        self.handler = handler
    }

    /// Starts listening on a background thread. False if macOS refused the tap.
    func start() -> Bool {
        let started = DispatchSemaphore(value: 0)
        let thread = Thread { [self] in
            let mask = CGEventMask(1 << CGEventType.flagsChanged.rawValue)
            guard let tap = CGEvent.tapCreate(
                tap: .cgSessionEventTap, place: .headInsertEventTap, options: .listenOnly,
                eventsOfInterest: mask, callback: Self.callback,
                userInfo: Unmanaged.passUnretained(self).toOpaque()
            ), let source = CFMachPortCreateRunLoopSource(nil, tap, 0) else {
                started.signal()
                return
            }
            let runLoop = CFRunLoopGetCurrent()
            CFRunLoopAddSource(runLoop, source, .commonModes)
            CGEvent.tapEnable(tap: tap, enable: true)
            lock.withLock {
                self.tap = tap
                self.runLoop = runLoop
            }
            started.signal()
            CFRunLoopRun()
        }
        thread.name = "Parley push to talk"
        thread.qualityOfService = .userInteractive
        thread.start()
        started.wait()
        return lock.withLock { tap != nil }
    }

    func stop() {
        let (tap, runLoop) = lock.withLock { (self.tap, self.runLoop) }
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        if let runLoop { CFRunLoopStop(runLoop) }
        lock.withLock {
            self.tap = nil
            self.runLoop = nil
        }
    }

    private static let callback: CGEventTapCallBack = { _, type, event, userInfo in
        guard let userInfo else { return Unmanaged.passUnretained(event) }
        let tap = Unmanaged<ModifierKeyTap>.fromOpaque(userInfo).takeUnretainedValue()
        switch type {
        case .tapDisabledByTimeout, .tapDisabledByUserInput:
            // macOS switches a tap off if it seems stuck; just switch it back on.
            if let port = tap.lock.withLock({ tap.tap }) { CGEvent.tapEnable(tap: port, enable: true) }
        case .flagsChanged:
            let keyCode = UInt16(truncatingIfNeeded: event.getIntegerValueField(.keyboardEventKeycode))
            tap.handler(keyCode, event.flags.rawValue)
        default:
            break
        }
        return Unmanaged.passUnretained(event)
    }
}
