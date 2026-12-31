import CoreMedia
import Testing
@testable import LocalCutCore

@Suite("Caption exporter")
struct CaptionExporterTests {
    private func line(_ start: Double, _ duration: Double, _ text: String) -> CaptionLine {
        CaptionLine(range: CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600),
                                       duration: CMTime(seconds: duration, preferredTimescale: 600)), text: text)
    }

    @Test("SRT keeps times and line breaks, and leaves out empty lines")
    func srt() {
        let lines = [line(0.5, 1.25, "One\n\ntwo"), line(2, 1, "  "), line(3661, 1, "你好")]
        let text = CaptionExporter.srt(lines)
        #expect(text == """
            1
            00:00:00,500 --> 00:00:01,750
            One
            two

            2
            01:01:01,000 --> 01:01:02,000
            你好

            """)
        #expect(CaptionImporter.parseSRT(text).map(\.range) == [lines[0].range, lines[2].range])
        #expect(CaptionExporter.srt([]).isEmpty)
    }
}
