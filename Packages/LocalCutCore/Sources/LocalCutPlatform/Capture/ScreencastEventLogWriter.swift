import Foundation
import AppKit
import CoreMedia
import LocalCutCore

/// Records user interactions during a capture session. Own-app recordings use
/// a local monitor and include key codes. Screen/window/application recordings
/// outside LocalCut use a global mouse/scroll monitor so auto-zoom can still
/// consume click positions without requesting Accessibility or logging text.
@MainActor
final class ScreencastEventLogWriter {
    private let sessionID: UUID
    private let startHostTimeUs: Int64
    private let outputURL: URL
    private var target: CaptureTarget
    private var captureRegion: CaptureRegion?
    private var events: [ScreencastEvent] = []
    /// Sees LocalCut's own events, for own-app recordings.
    private var localMonitor: Any?
    /// Sees other apps' mouse and scroll events, for all other recordings.
    private var globalMonitor: Any?

    /// Creates a writer that will store events relative to the given start time.
    ///
    /// - Parameters:
    ///   - sessionID: The capture session UUID.
    ///   - startHostTimeUs: The capture start time in host-time microseconds.
    ///   - directoryURL: The capture session directory where `events.json` will
    ///     be written.
    ///   - target: The capture target.
    ///   - captureRegion: Optional region within the display being captured.
    nonisolated init(sessionID: UUID,
                     startHostTimeUs: Int64,
                     directoryURL: URL,
                     target: CaptureTarget,
                     captureRegion: CaptureRegion? = nil) {
        self.sessionID = sessionID
        self.startHostTimeUs = startHostTimeUs
        self.outputURL = directoryURL.appendingPathComponent("events.json")
        self.target = target
        self.captureRegion = captureRegion
    }

    /// Begin monitoring events for the current target.
    func startMonitoring() {
        stopMonitoring()

        if target.isOwnApp {
            localMonitor = NSEvent.addLocalMonitorForEvents(matching: Self.localEventMask) { [weak self] event in
                self?.record(event, from: .ownAppLocal)
                return event
            }
        } else {
            globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: Self.globalEventMask) { [weak self] event in
                self?.record(event, from: .globalTarget)
            }
        }
    }

    /// Switch event-coordinate mapping when the live recorder switches source.
    func updateTarget(_ newTarget: CaptureTarget, captureRegion: CaptureRegion? = nil) {
        let wasMonitoring = localMonitor != nil || globalMonitor != nil
        if wasMonitoring {
            stopMonitoring()
        }
        target = newTarget
        self.captureRegion = captureRegion
        if wasMonitoring {
            startMonitoring()
        }
    }

    /// Stop monitoring without flushing accumulated events.
    func stopMonitoring() {
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }
        if let globalMonitor {
            NSEvent.removeMonitor(globalMonitor)
            self.globalMonitor = nil
        }
    }

    // AppKit wants a monitor removed on the main thread.
    isolated deinit {
        stopMonitoring()
    }

    /// Returns the accumulated events (for testing).
    func currentEvents() -> [ScreencastEvent] {
        events
    }

    /// Capture a snapshot of the accumulated events. Must be called on the
    /// main actor since `events` is actor-isolated.
    func snapshotEvents() -> [ScreencastEvent] {
        events
    }

    /// Writes `events` to `events.json`, off the main actor.
    @concurrent
    nonisolated func flush(events: [ScreencastEvent]) async throws {
        let log = ScreencastEventLog(sessionID: sessionID, events: events)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(log)
        try data.write(to: outputURL, options: .atomic)
    }

    // MARK: - Private

    private static let localEventMask: NSEvent.EventTypeMask = [
        .leftMouseDown, .leftMouseUp,
        .rightMouseDown, .rightMouseUp,
        .otherMouseDown, .otherMouseUp,
        .scrollWheel,
        .keyDown, .keyUp,
    ]

    private static let globalEventMask: NSEvent.EventTypeMask = [
        .leftMouseDown, .leftMouseUp,
        .rightMouseDown, .rightMouseUp,
        .otherMouseDown, .otherMouseUp,
        .scrollWheel,
    ]

    private func record(_ event: NSEvent, from source: ScreencastEventMonitorSource) {
        let nowUs = CaptureManifest.microseconds(from: CMClockGetTime(CMClockGetHostTimeClock()))
        let relativeUs = nowUs - startHostTimeUs
        guard relativeUs >= 0 else { return }
        let time = CMTime(value: relativeUs, timescale: CaptureManifest.microsecondTimescale)

        let kind: ScreencastEventKind
        var position: CGPoint?
        var keyPhase: ScreencastKeyPhase?

        switch event.type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            kind = .mouseDown
            position = normalizedPosition(of: event, from: source)
        case .leftMouseUp, .rightMouseUp, .otherMouseUp:
            kind = .mouseUp
            position = normalizedPosition(of: event, from: source)
        case .scrollWheel:
            kind = .scroll
            position = normalizedPosition(of: event, from: source)
        case .keyDown where source == .ownAppLocal:
            kind = .key
            keyPhase = .down
        case .keyUp where source == .ownAppLocal:
            kind = .key
            keyPhase = .up
        default:
            return
        }

        if source == .globalTarget, position == nil {
            return
        }

        events.append(ScreencastEvent(
            time: time,
            kind: kind,
            position: position,
            keyCode: source == .ownAppLocal ? event.keyCode : nil,
            modifierFlagsRaw: source == .ownAppLocal ? event.modifierFlags.rawValue : nil,
            keyPhase: keyPhase))
    }

    private func normalizedPosition(
        of event: NSEvent, from source: ScreencastEventMonitorSource
    ) -> CGPoint? {
        ScreencastEventCoordinateMapper.normalizedPosition(
            target: target,
            captureRegion: captureRegion,
            monitorSource: source,
            screenLocation: NSEvent.mouseLocation,
            locationInWindow: event.locationInWindow,
            windowSize: event.window?.frame.size)
    }
}

// MARK: - Own-App Detection

extension CaptureTarget {
    /// Returns true if this capture target is recording LocalCut Studio itself.
    nonisolated var isOwnApp: Bool {
        switch self {
        case .application(_, let bundleIdentifier, _, _, _, _):
            return bundleIdentifier == Bundle.main.bundleIdentifier
        case .display, .window:
            return false
        }
    }
}
