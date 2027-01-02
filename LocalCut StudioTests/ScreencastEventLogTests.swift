import Testing
import AppKit
import Foundation
import CoreMedia
import LocalCutCore
@testable import LocalCut_Studio
@testable import LocalCutPlatform

// MARK: - Own-App Detection

@Suite("CaptureTarget own-app detection")
struct CaptureTargetOwnAppTests {
    @Test("Only an application target with this app's bundle ID is own-app", arguments: [
        (CaptureTarget.application(processID: 1, bundleIdentifier: Bundle.main.bundleIdentifier ?? "com.test",
                                   name: "LocalCut Studio", displayID: 1, width: 1920, height: 1080), true),
        (.application(processID: 2, bundleIdentifier: "com.other.app",
                      name: "Other", displayID: 1, width: 1920, height: 1080), false),
        (.display(displayID: 1, width: 1920, height: 1080), false),
        (.window(windowID: 123, title: "Window", owner: "Other", width: 800, height: 600,
                 frame: CGRect(x: 10, y: 20, width: 800, height: 600)), false),
    ])
    func ownApp(target: CaptureTarget, expected: Bool) {
        #expect(target.isOwnApp == expected)
    }
}

@Suite("Screencast event coordinate mapping")
struct ScreencastEventCoordinateMapperTests {
    @Test("Non-own app target records mouse events in display coordinate space")
    func appTargetMapsDisplaySpace() {
        let target = CaptureTarget.application(
            processID: 99,
            bundleIdentifier: "com.example.Other",
            name: "Other",
            displayID: 7,
            width: 1920,
            height: 1080)

        let position = ScreencastEventCoordinateMapper.normalizedPosition(
            target: target,
            captureRegion: nil,
            monitorSource: .globalTarget,
            screenLocation: CGPoint(x: 960, y: 540),
            locationInWindow: .zero,
            windowSize: nil,
            screenFrameProvider: { displayID in
                displayID == 7 ? CGRect(x: 0, y: 0, width: 1920, height: 1080) : nil
            })

        #expect(position == CGPoint(x: 0.5, y: 0.5))
    }

    @Test("Window target drops events outside the captured window")
    func windowTargetDropsOutsideEvents() {
        let target = CaptureTarget.window(
            windowID: 42,
            title: "Editor",
            owner: "Other",
            width: 800,
            height: 600,
            frame: CGRect(x: 100, y: 200, width: 800, height: 600))

        let outside = ScreencastEventCoordinateMapper.normalizedPosition(
            target: target,
            captureRegion: nil,
            monitorSource: .globalTarget,
            screenLocation: CGPoint(x: 50, y: 500),
            locationInWindow: CGPoint(x: 400, y: 300),
            windowSize: CGSize(width: 800, height: 600),
            screenFrameProvider: { _ in nil })

        #expect(outside == nil)
    }

    @Test("Display region maps relative to the captured region")
    func displayRegionMapsRelativeToRegion() throws {
        let region = try #require(CaptureRegion(
            displayID: 7,
            selectionInScreen: CGRect(x: 100, y: 200, width: 400, height: 300),
            screenFrame: CGRect(x: 0, y: 0, width: 1920, height: 1080),
            displayPixelWidth: 1920,
            displayPixelHeight: 1080))

        let position = ScreencastEventCoordinateMapper.normalizedPosition(
            target: .display(displayID: 7, width: 1920, height: 1080),
            captureRegion: region,
            monitorSource: .globalTarget,
            screenLocation: CGPoint(x: 300, y: 350),
            locationInWindow: .zero,
            windowSize: nil,
            screenFrameProvider: { displayID in
                displayID == 7 ? CGRect(x: 0, y: 0, width: 1920, height: 1080) : nil
            })

        #expect(position == CGPoint(x: 0.5, y: 0.5))
    }
}

// MARK: - Event Log Writer Lifecycle

@Suite("ScreencastEventLogWriter lifecycle")
struct ScreencastEventLogWriterTests {
    @Test("Writer creates events.json on flush")
    func flushCreatesFile() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let writer = ScreencastEventLogWriter(
            sessionID: UUID(),
            startHostTimeUs: 0,
            directoryURL: dir,
            target: .display(displayID: 1, width: 1920, height: 1080))
        try await writer.flush(events: [])

        let eventsURL = dir.appendingPathComponent("events.json")
        #expect(FileManager.default.fileExists(atPath: eventsURL.path))

        let data = try Data(contentsOf: eventsURL)
        let log = try JSONDecoder().decode(ScreencastEventLog.self, from: data)
        #expect(log.events.isEmpty)
    }
}

@Suite("Screencast event log of LocalCut itself")
@MainActor
struct OwnAppEventLogTests {
    @Test("A click has no key code and a key press has one")
    func recordsClicksAndKeys() throws {
        let writer = ScreencastEventLogWriter(
            sessionID: UUID(), startHostTimeUs: 0, directoryURL: .temporaryDirectory,
            target: .application(processID: 1, bundleIdentifier: Bundle.main.bundleIdentifier ?? "",
                                 name: "LocalCut Studio", displayID: 1, width: 1920, height: 1080))
        let click = try #require(NSEvent.mouseEvent(
            with: .leftMouseDown, location: .zero, modifierFlags: .shift, timestamp: 0, windowNumber: 0,
            context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        let key = try #require(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: 0,
            context: nil, characters: "k", charactersIgnoringModifiers: "k", isARepeat: false, keyCode: 40))

        writer.record(click, from: .ownAppLocal)
        writer.record(key, from: .ownAppLocal)

        #expect(writer.snapshotEvents().map(\.keyCode) == [nil, 40])
        #expect(writer.snapshotEvents().map(\.kind) == [.mouseDown, .key])
    }
}
