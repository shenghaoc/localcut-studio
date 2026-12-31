/// Shortens a transcript that is too long for a language model.
public struct TranscriptCondenser {
    /// The number of tokens that the transcript may use.
    public let limit: Int
    public let countTokens: (String) async throws -> Int
    public let summarize: (String) async throws -> String

    public init(limit: Int, countTokens: @escaping (String) async throws -> Int,
                summarize: @escaping (String) async throws -> String) {
        self.limit = limit
        self.countTokens = countTokens
        self.summarize = summarize
    }

    /// The transcript itself if it fits. Otherwise the summaries of its parts,
    /// which are shortened again until they fit.
    public nonisolated(nonsending) func condense(_ lines: [String]) async throws -> String {
        var lines = lines
        while true {
            let text = lines.joined(separator: "\n")
            if try await countTokens(text) <= limit { return text }
            try Task.checkCancellation()
            var summaries: [String] = []
            for part in try await parts(of: lines) {
                try Task.checkCancellation()
                summaries.append(try await summarize(part))
            }
            // A summary that isn't shorter would go on forever.
            guard summaries.joined(separator: "\n").count < text.count else { return String(text.prefix(limit)) }
            lines = summaries
        }
    }

    private nonisolated(nonsending) func parts(of lines: [String]) async throws -> [String] {
        let text = lines.joined(separator: "\n")
        if text.count < 2 { return [text] }
        if try await countTokens(text) <= limit { return [text] }
        let halves: [[String]]
        if lines.count > 1 {
            halves = [Array(lines.prefix(lines.count / 2)), Array(lines.suffix(from: lines.count / 2))]
        } else {
            let middle = text.index(text.startIndex, offsetBy: text.count / 2)
            halves = [[String(text[..<middle])], [String(text[middle...])]]
        }
        return try await parts(of: halves[0]) + parts(of: halves[1])
    }
}
