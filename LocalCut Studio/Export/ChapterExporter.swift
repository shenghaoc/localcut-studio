import Foundation
import CoreMedia
import LocalCutCore

/// Writes the chapters of an export: a YouTube text file beside the movie, and
/// the samples of the movie's chapter track. Uses the `.chapter` markers.
nonisolated enum ChapterExporter {

    // MARK: - Text file

    /// Throws if YouTube would not accept the chapters. No chapters are valid.
    static func validate(_ markers: [TimelineMarker], projectDuration: CMTime) throws {
        guard !markers.isEmpty else { return }
        let issues = YouTubeChapterValidator.validate(
            YouTubeChapterValidator.chapters(from: markers), projectDuration: projectDuration)
        guard issues.isEmpty else {
            throw RenderQueueError.chapterValidationFailed(issues.map(\.localizedDescription).joined(separator: " "))
        }
    }

    /// Writes `<movie>.chapters.txt` beside the movie, if there are chapters.
    static func writeSidecar(markers: [TimelineMarker], projectDuration: CMTime, outputURL: URL) throws {
        guard !markers.isEmpty else { return }
        try validate(markers, projectDuration: projectDuration)
        try YouTubeChapterValidator.format(YouTubeChapterValidator.chapters(from: markers))
            .write(to: outputURL.deletingPathExtension().appendingPathExtension("chapters.txt"),
                   atomically: true, encoding: .utf8)
    }

    // MARK: - Chapter track

    /// The samples of a text track with one title for each chapter. Players only
    /// read chapters from a text track, not from timed metadata.
    static func chapterSamples(
        from markers: [TimelineMarker], projectDuration: CMTime
    ) throws -> [CMReadySampleBuffer<CMSampleBuffer.DynamicContent>] {
        let chapters = YouTubeChapterValidator.chapters(from: markers)
        guard !chapters.isEmpty else { return [] }
        try validate(markers, projectDuration: projectDuration)
        let format = try textFormat()
        let ends = chapters.dropFirst().map(\.time) + [projectDuration]
        return try zip(chapters, ends).map { chapter, end in
            // The first chapter may start up to half a second late.
            let start = chapter.time == chapters[0].time ? .zero : chapter.time
            return try sample(chapter.title, at: CMTimeRange(start: start, end: end), format: format)
        }
    }

    /// A 3GPP text sample: the length of the UTF-8 text, then the text.
    private static func sample(
        _ title: String, at range: CMTimeRange, format: CMFormatDescription
    ) throws -> CMReadySampleBuffer<CMSampleBuffer.DynamicContent> {
        // Whole characters only, within the 16-bit length.
        var text = title
        while text.utf8.count > Int(UInt16.max) { text.removeLast() }
        let length = UInt16(text.utf8.count)
        let bytes = [UInt8(length >> 8), UInt8(length & 0xFF)] + Array(text.utf8)

        let block = try CMBlockBuffer(length: bytes.count)
        try bytes.withUnsafeBytes { try block.replaceDataBytes(with: $0) }
        let buffer = try CMSampleBuffer(
            dataBuffer: block, formatDescription: format, numSamples: 1,
            sampleTimings: [CMSampleTimingInfo(duration: range.duration, presentationTimeStamp: range.start,
                                               decodeTimeStamp: .invalid)],
            sampleSizes: [bytes.count])
        return CMReadySampleBuffer(unsafeBuffer: buffer)
    }

    /// Players don't draw a chapter track, so the style only has to be valid.
    static func textFormat() throws -> CMFormatDescription {
        func colour(_ value: Int) -> [CFString: Any] {
            [kCMTextFormatDescriptionColor_Red: value, kCMTextFormatDescriptionColor_Green: value,
             kCMTextFormatDescriptionColor_Blue: value, kCMTextFormatDescriptionColor_Alpha: value]
        }
        let extensions: [CFString: Any] = [
            kCMTextFormatDescriptionExtension_DisplayFlags: 0,
            kCMTextFormatDescriptionExtension_HorizontalJustification: 0,
            kCMTextFormatDescriptionExtension_VerticalJustification: 0,
            kCMTextFormatDescriptionExtension_BackgroundColor: colour(0),
            kCMTextFormatDescriptionExtension_DefaultTextBox: [
                kCMTextFormatDescriptionRect_Top: 0, kCMTextFormatDescriptionRect_Left: 0,
                kCMTextFormatDescriptionRect_Bottom: 0, kCMTextFormatDescriptionRect_Right: 0,
            ],
            kCMTextFormatDescriptionExtension_DefaultStyle: [
                kCMTextFormatDescriptionStyle_StartChar: 0, kCMTextFormatDescriptionStyle_EndChar: 0,
                kCMTextFormatDescriptionStyle_Font: 1, kCMTextFormatDescriptionStyle_FontFace: 0,
                kCMTextFormatDescriptionStyle_FontSize: 12,
                kCMTextFormatDescriptionStyle_ForegroundColor: colour(255),
            ] as [CFString: Any],
            kCMTextFormatDescriptionExtension_FontTable: ["1": "Sans-Serif"],
        ]
        var format: CMFormatDescription?
        let status = CMFormatDescriptionCreate(
            allocator: nil, mediaType: kCMMediaType_Text, mediaSubType: kCMTextFormatType_3GText,
            extensions: extensions as CFDictionary, formatDescriptionOut: &format)
        guard let format else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
        return format
    }
}
