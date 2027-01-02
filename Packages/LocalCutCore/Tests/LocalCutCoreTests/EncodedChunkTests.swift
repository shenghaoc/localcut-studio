import Testing
import CoreMedia
@testable import LocalCutCore

@Suite("Encoded chunk model")
struct EncodedChunkTests {

    @Test("DTS defaults to PTS when not specified")
    func dtsDefaultsToPTS() {
        let pts = CMTime(seconds: 2.0, preferredTimescale: 600)
        let chunk = EncodedChunk(
            presentationTimeStamp: pts,
            duration: CMTime(seconds: 1.0, preferredTimescale: 600),
            byteSize: 512,
            isKeyframe: false,
            sourceID: UUID(),
            sourceFileURL: URL(filePath: "/tmp/test.mov"))

        #expect(chunk.decodeTimeStamp == pts)
    }
}
