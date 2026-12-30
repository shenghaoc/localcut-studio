import Foundation
import CoreMedia
import NaturalLanguage

/// Turns recogniser output into caption lines.
///
/// The recogniser times English by word but Chinese by character, and one result
/// can hold several sentences.
public enum TranscriptLineBuilder: Sendable {
    /// Widest line, in columns. A Chinese or other wide character takes two.
    public static let maximumColumns = 42

    /// Builds the lines for a list of recogniser results. Each result is a list
    /// of timed pieces of text; a line never spans two results.
    public static func lines(from results: [[TranscribedWord]],
                             maximumColumns: Int = maximumColumns) -> [CaptionProposalLine] {
        results
            .flatMap { sentences(in: $0) }
            .flatMap { split($0, maximumColumns: maximumColumns) }
            .map { CaptionProposalLine(words: $0) }
    }

    /// The language `text` is written in, when that is clearly not `expected`.
    static func suspectedLanguage(of text: String, expected: Locale) -> Locale.Language? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard let guess = recognizer.languageHypotheses(withMaximum: 1).first,
              guess.value > 0.9 else { return nil }
        let language = Locale.Language(identifier: guess.key.rawValue)
        // The recogniser reports written Cantonese as Chinese.
        let written = expected.language.languageCode == "yue" ? "zh" : expected.language.languageCode
        return language.languageCode == written ? nil : language
    }

    // MARK: - Words

    /// Joins the pieces that form one word, and groups the words by sentence.
    private static func sentences(in pieces: [TranscribedWord]) -> [[TranscribedWord]] {
        let text = pieces.map(\.text).joined()
        let wordTokenizer = NLTokenizer(unit: .word)
        wordTokenizer.string = text
        let sentenceTokenizer = NLTokenizer(unit: .sentence)
        sentenceTokenizer.string = text

        var sentences: [[TranscribedWord]] = []
        var sentenceEnd = text.startIndex
        var utf16Offset = 0
        for piece in pieces {
            let leading = piece.text.prefix(while: \.isWhitespace).utf16.count
            let start = String.Index(utf16Offset: utf16Offset + leading, in: text)
            utf16Offset += piece.text.utf16.count
            guard leading < piece.text.utf16.count else { continue }

            if let sentence = sentences.indices.last, let word = sentences[sentence].indices.last {
                if !piece.text.contains(where: { $0.isLetter || $0.isNumber }) {
                    // Punctuation is timed as the pause after the word, so it
                    // adds text but no duration.
                    sentences[sentence][word].text += piece.text.droppingSpaceBeforeWidePunctuation
                    continue
                }
                if leading == 0, wordTokenizer.tokenRange(at: start).lowerBound < start {
                    let range = sentences[sentence][word].range
                    sentences[sentence][word].text += piece.text
                    sentences[sentence][word].range = range.union(piece.range)
                    continue
                }
            }
            if start >= sentenceEnd {
                sentences.append([])
                sentenceEnd = sentenceTokenizer.tokenRange(at: start).upperBound
            }
            sentences[sentences.count - 1].append(piece)
        }
        return sentences.filter { sentence in
            sentence.contains { $0.text.contains { $0.isLetter || $0.isNumber } }
        }
    }

    // MARK: - Line length

    /// Splits a sentence into lines of similar width, at clause punctuation when
    /// some lies near the wanted width.
    private static func split(_ sentence: [TranscribedWord],
                              maximumColumns: Int) -> [[TranscribedWord]] {
        var lines: [[TranscribedWord]] = []
        var rest = sentence[...]
        while !rest.isEmpty {
            let total = rest.reduce(0) { $0 + $1.text.columns }
            guard total > maximumColumns else {
                lines.append(Array(rest))
                break
            }
            let lineCount = (total + maximumColumns - 1) / maximumColumns
            let target = total / lineCount

            var columns = 0
            var best = rest.startIndex
            var bestDistance = Int.max
            var clause: Int?
            for index in rest.indices {
                columns += rest[index].text.columns
                guard columns <= maximumColumns else { break }
                let distance = abs(columns - target)
                if distance <= bestDistance {
                    best = index
                    bestDistance = distance
                }
                if columns * 2 >= target, rest[index].text.endsClause { clause = index }
            }
            let end = clause ?? best
            lines.append(Array(rest[...end]))
            rest = rest[(end + 1)...]
        }
        return lines
    }
}

private extension String {
    var columns: Int { reduce(0) { $0 + ($1.isWide ? 2 : 1) } }

    var endsClause: Bool {
        last.map { ",;:，、；：".contains($0) } ?? false
    }

    var droppingSpaceBeforeWidePunctuation: String {
        let trimmed = drop(while: \.isWhitespace)
        return trimmed.first?.isWide == true ? String(trimmed) : self
    }
}

private extension Character {
    /// Whether the character takes the width of two Latin letters.
    var isWide: Bool {
        guard let scalar = unicodeScalars.first else { return false }
        switch scalar.value {
        case 0x1100...0x11FF, 0x3000...0x30FF, 0xAC00...0xD7AF, 0xFF00...0xFF60: return true
        default: return scalar.properties.isIdeographic
        }
    }
}
