import CoreMedia
import Foundation

/// Writes captions as an SRT file.
public enum CaptionExporter {
    public static func srt(_ lines: [CaptionLine]) -> String {
        lines.compactMap { line -> (CaptionLine, String)? in
            // An empty line would end the cue.
            let text = line.text.split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                .joined(separator: "\n")
            return text.isEmpty ? nil : (line, text)
        }
        .enumerated()
        .map { index, cue in
            "\(index + 1)\n\(timestamp(cue.0.range.start)) --> \(timestamp(cue.0.range.end))\n\(cue.1)\n"
        }
        .joined(separator: "\n")
    }

    private static func timestamp(_ time: CMTime) -> String {
        let seconds = time.seconds
        let total = seconds.isFinite ? max(0, Int((seconds * 1000).rounded())) : 0
        func padded(_ value: Int, _ width: Int) -> String {
            let digits = String(value)
            return String(repeating: "0", count: max(0, width - digits.count)) + digits
        }
        return "\(padded(total / 3_600_000, 2)):\(padded(total / 60_000 % 60, 2)):"
            + "\(padded(total / 1000 % 60, 2)),\(padded(total % 1000, 3))"
    }
}
