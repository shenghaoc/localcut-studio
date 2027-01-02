import CoreVideo
import Foundation
import LocalCutCore
import Testing
@testable import LocalCut_Studio

/// What the program monitor shows.
@Suite("Program monitor", .serialized)
struct ProgramMonitorTests {
    private let source = CaptureSourceDescriptor(
        id: UUID(), kind: .display, displayName: "Screen", relativePath: "screen.mov", width: 64, height: 64, frameRate: 30)
    private let folder = FileManager.default.temporaryDirectory.appending(path: "ProgramMonitorTests-\(UUID().uuidString)")

    private func scene(_ layers: SceneSourceRef...) -> SceneDefinition {
        SceneDefinition(name: "Scene", layers: layers.enumerated().map { SceneLayer(sourceRef: $1, zIndex: $0) })
    }

    private func withSession(_ scenes: [SceneDefinition], size: CGSize = CGSize(width: 64, height: 64),
                             _ body: (ProgramSession) async throws -> Void) async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let session = ProgramSession(budget: EncoderBudget(maxConcurrent: 4), rootURL: folder)
        try await session.start(sources: [source], scenes: scenes, renderSize: size)
        do { try await body(session) } catch {
            _ = try? await session.stop()
            throw error
        }
        _ = try await session.stop()
    }

    /// One colour in a frame of the source.
    private func picture(red: UInt8) throws -> CVReadOnlyPixelBuffer {
        try makeTestBuffer().withUnsafeBuffer { buffer in
            CVPixelBufferLockBaseAddress(buffer, [])
            defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
            let base = try #require(CVPixelBufferGetBaseAddress(buffer)).assumingMemoryBound(to: UInt8.self)
            for y in 0..<CVPixelBufferGetHeight(buffer) {
                for x in 0..<CVPixelBufferGetWidth(buffer) {
                    let pixel = base + y * CVPixelBufferGetBytesPerRow(buffer) + x * 4
                    (pixel[0], pixel[1], pixel[2], pixel[3]) = (0, 0, red, 255)
                }
            }
            nonisolated(unsafe) let result = buffer
            return CVReadOnlyPixelBuffer(unsafeBuffer: result)
        }
    }

    /// The middle pixel: red, green and blue.
    private func middle(_ frame: CVReadOnlyPixelBuffer?) throws -> [Int] {
        try #require(frame).withUnsafeBuffer { buffer in
            CVPixelBufferLockBaseAddress(buffer, .readOnly)
            defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
            let base = try #require(CVPixelBufferGetBaseAddress(buffer)).assumingMemoryBound(to: UInt8.self)
            let pixel = base + CVPixelBufferGetHeight(buffer) / 2 * CVPixelBufferGetBytesPerRow(buffer)
                + CVPixelBufferGetWidth(buffer) / 2 * 4
            return [Int(pixel[2]), Int(pixel[1]), Int(pixel[0])]
        }
    }

    @Test("It starts with the frame that is live, in the project's size", .timeLimit(.minutes(1)))
    func startsWithLiveFrame() async throws {
        try await withSession([scene(.colour(hex: "#FF0000"))], size: CGSize(width: 3840, height: 2160)) { session in
            var frames = await session.frames().makeAsyncIterator()
            let frame = try #require(await frames.next())
            #expect(frame.withUnsafeBuffer { CVPixelBufferGetWidth($0) } == 3840)
            #expect(try middle(frame) == [255, 0, 0])
        }
    }

    @Test("A scene switch shows at once, although no source sends a frame", .timeLimit(.minutes(1)))
    func switchWithStillSources() async throws {
        let scenes = [scene(.colour(hex: "#FF0000")), scene(.colour(hex: "#00FF00")), scene(.captureSource(UUID()))]
        try await withSession(scenes) { session in
            var frames = await session.frames().makeAsyncIterator()
            var pixel = try middle(await frames.next())
            #expect(pixel == [255, 0, 0])
            await session.switchScene(to: scenes[1].id)
            pixel = try middle(await frames.next())
            #expect(pixel == [0, 255, 0])
            await session.switchScene(to: scenes[2].id)
            pixel = try middle(await frames.next())
            #expect(pixel == [0, 0, 0], "a scene without a picture is black, not the last scene")
        }
    }

    @Test("Many frames at once are drawn once, and the last one is shown", .timeLimit(.minutes(1)))
    func burst() async throws {
        try await withSession([scene(.captureSource(source.id))]) { session in
            var frames = await session.frames().makeAsyncIterator()
            await session.feedFrame(sourceID: source.id, buffer: try picture(red: 10))
            var pixel = try middle(await frames.next())
            #expect(pixel[0] < 50)
            for red in [60, 120, 250] as [UInt8] {
                await session.feedFrame(sourceID: source.id, buffer: try picture(red: red))
            }
            pixel = try middle(await frames.next())
            #expect(pixel[0] > 240)
        }
    }

    @MainActor
    @Test("The view shows frames and ends with the session", .timeLimit(.minutes(1)))
    func view() async throws {
        let first = scene(.colour(hex: "#0000FF"))
        try await withSession([first]) { session in
            let view = ProgramMonitorNSView(session: session)
            while view.frameOnScreen == nil { try await Task.sleep(for: .milliseconds(5)) }
            #expect(try middle(view.frameOnScreen) == [0, 0, 255])
            #expect(view.layer?.contents != nil)
            view.stop()
        }
    }
}
