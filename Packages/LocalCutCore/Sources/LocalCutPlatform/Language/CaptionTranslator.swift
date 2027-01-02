import Foundation
import NaturalLanguage
import Translation

public protocol CaptionTranslating: Sendable {
    func languages() async -> [Locale.Language]
    func status(from source: Locale.Language, to target: Locale.Language) async -> LanguageAvailability.Status
    /// One translation for each text, in the same order. An empty text stays empty.
    func translate(_ texts: [String], from source: Locale.Language, to target: Locale.Language,
                   progress: @escaping @Sendable (Double) -> Void) async throws -> [String]
}

/// Translates on this Mac. With Apple Intelligence the system uses its language
/// model, and otherwise the models of the Translate app.
public struct CaptionTranslator: CaptionTranslating {
    public init() {}

    @concurrent
    public func languages() async -> [Locale.Language] {
        await LanguageAvailability(preferredStrategy: .highFidelity).supportedLanguages
    }

    @concurrent
    public func status(from source: Locale.Language, to target: Locale.Language) async -> LanguageAvailability.Status {
        await LanguageAvailability(preferredStrategy: .highFidelity).status(from: source, to: target)
    }

    @concurrent
    public func translate(_ texts: [String], from source: Locale.Language, to target: Locale.Language,
                          progress: @escaping @Sendable (Double) -> Void) async throws -> [String] {
        let requests = texts.enumerated().compactMap { index, text in
            text.allSatisfy(\.isWhitespace) ? nil
                : TranslationSession.Request(sourceText: text, clientIdentifier: String(index))
        }
        var result = texts
        guard !requests.isEmpty else { return result }
        let session = TranslationSession(installedSource: source, target: target, preferredStrategy: .highFidelity)
        var count = 0
        for try await response in session.translate(batch: requests) {
            try Task.checkCancellation()
            guard let index = response.clientIdentifier.flatMap({ Int($0) }), result.indices.contains(index) else { continue }
            result[index] = response.targetText
            count += 1
            progress(Double(count) / Double(requests.count))
        }
        try Task.checkCancellation()
        guard count == requests.count else { throw TranslationError.internalError }
        return result
    }

    /// The language that most of the text is in.
    public static func language(of texts: [String]) -> Locale.Language? {
        NLLanguageRecognizer.dominantLanguage(for: texts.joined(separator: "\n"))
            .flatMap { $0 == .undetermined ? nil : Locale.Language(identifier: $0.rawValue) }
    }
}
