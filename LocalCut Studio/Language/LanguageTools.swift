import AVFoundation
import Foundation
import FoundationModels
import LocalCutCore
import LocalCutPlatform
import Translation

/// Translates captions and drafts texts for a post, both on this Mac.
@Observable
@MainActor
final class LanguageTools {
    @ObservationIgnored private unowned let editor: EditorModel

    // Translation
    var languages: [Locale.Language] = []
    /// The caption track to work on; nil uses the first one.
    var trackID: CaptionTrack.ID?
    /// Nil detects the language of the captions.
    var source: Locale.Language?
    /// Nil is Chinese, or English for Chinese captions.
    var target: Locale.Language?
    /// Set while a translation is running.
    var translationProgress: Double?
    /// Set when macOS has to ask the user to download languages first. Only a
    /// view can show that question.
    var download: TranslationSession.Configuration?

    // Drafts. They are not saved with the project.
    var draft: PostDraft?
    var isDrafting = false
    var draftAvailability = SystemLanguageModel.Availability.available

    @ObservationIgnored var translationTask: Task<Void, Never>?
    @ObservationIgnored var draftTask: Task<Void, Never>?
    /// Identifies the current translation, so a cancelled one can't report.
    @ObservationIgnored private var translationID: UUID?
    @ObservationIgnored private var draftID: UUID?
    /// Replaced in tests.
    @ObservationIgnored var translator: any CaptionTranslating = CaptionTranslator()
    @ObservationIgnored var writer: any DraftWriting = DraftWriter()

    init(editor: EditorModel) {
        self.editor = editor
    }

    isolated deinit {
        translationTask?.cancel()
        draftTask?.cancel()
    }

    var track: CaptionTrack? {
        let tracks = editor.project.captionTracks
        return tracks.first { $0.id == trackID } ?? tracks.first
    }

    /// Checks what this Mac can do. The user can change it in System Settings.
    func refresh() async {
        draftAvailability = writer.availability
        if languages.isEmpty {
            languages = await translator.languages().sorted {
                Self.name(of: $0).localizedStandardCompare(Self.name(of: $1)) == .orderedAscending
            }
        }
    }

    static func name(of language: Locale.Language) -> String {
        Locale.current.localizedString(forIdentifier: language.minimalIdentifier) ?? language.minimalIdentifier
    }

    /// Stops everything when the project is closed or replaced.
    func reset() {
        translationTask?.cancel()
        endTranslation()
        draftTask?.cancel()
        endDraft()
        draft = nil
        trackID = nil
    }

    // MARK: - Translation

    var canTranslate: Bool { translationProgress == nil && track?.lines.isEmpty == false }

    /// The languages to translate from and to, or nil if the captions' language
    /// can't be recognised.
    var pair: (source: Locale.Language, target: Locale.Language)? {
        guard let source = source ?? track.flatMap({ CaptionTranslator.language(of: $0.lines.map(\.text)) }) else { return nil }
        let fallback = Locale.Language(identifier: source.languageCode == .chinese ? "en" : "zh-Hans")
        return (source, target ?? fallback)
    }

    func translate() { translate(afterDownload: false) }

    private func translate(afterDownload: Bool) {
        guard canTranslate, let track else { return }
        guard let pair else {
            editor.statusMessage = "The language of the captions isn't clear. Choose it, then try again."
            return
        }
        guard !pair.source.isEquivalent(to: pair.target) else {
            editor.statusMessage = "The captions are already in \(Self.name(of: pair.target))."
            return
        }
        let id = UUID()
        translationID = id
        translationProgress = 0
        let translator = translator
        let texts = track.lines.map(\.text)
        translationTask = Task { [weak self] in
            switch await translator.status(from: pair.source, to: pair.target) {
            case .installed: break
            case .supported where afterDownload:
                self?.failTranslation(id, "The languages are not ready yet. Try again in a moment.")
                return
            case .supported:
                guard let self, self.translationID == id else { return }
                // `finishDownload` starts again.
                self.download = TranslationSession.Configuration(
                    source: pair.source, target: pair.target, preferredStrategy: .highFidelity)
                return
            case .unsupported:
                self?.failTranslation(id, "This Mac can't translate \(Self.name(of: pair.source)) to \(Self.name(of: pair.target)).")
                return
            @unknown default:
                self?.failTranslation(id, "This Mac can't translate these languages.")
                return
            }
            do {
                let result = try await translator.translate(texts, from: pair.source, to: pair.target) { [weak self] progress in
                    Task { @MainActor [weak self] in
                        guard let self, self.translationID == id else { return }
                        self.translationProgress = progress
                    }
                }
                self?.finishTranslation(id, of: track, texts: texts, translations: result, target: pair.target)
            } catch {
                self?.failTranslation(id, EditorModel.failureStatusMessage(
                    summary: "Translation failed", detail: error.localizedDescription))
            }
        }
    }

    /// Continues after macOS asked about the download.
    func finishDownload(_ error: (any Error)?) {
        guard download != nil else { return }
        endTranslation()
        if let error {
            editor.statusMessage = error is CancellationError || (error as? CocoaError)?.code == .userCancelled
                ? "Translation cancelled." : EditorModel.failureStatusMessage(
                summary: "The languages could not be downloaded", detail: error.localizedDescription)
        } else {
            translate(afterDownload: true)
        }
    }

    private func finishTranslation(_ id: UUID, of track: CaptionTrack, texts: [String],
                                   translations: [String], target: Locale.Language) {
        guard translationID == id else { return }
        endTranslation()
        guard let index = editor.project.captionTracks.firstIndex(where: { $0.id == track.id }),
              track.lines.map(\.text) == texts, translations.count == texts.count else {
            editor.statusMessage = "The captions changed during the translation. Translate them again."
            return
        }
        editor.history.perform("Translate Captions") {
            editor.project.captionTracks.insert(
                track.translated(to: translations, name: "\(track.name) (\(Self.name(of: target)))"), at: index + 1)
            editor.scheduleRebuild()
        }
        editor.statusMessage = "Translated \(texts.count) caption line(s) to \(Self.name(of: target))."
    }

    private func failTranslation(_ id: UUID, _ message: String) {
        guard translationID == id else { return }
        endTranslation()
        editor.statusMessage = message
    }

    func cancelTranslation() {
        guard translationProgress != nil else { return }
        translationTask?.cancel()
        endTranslation()
        editor.statusMessage = "Translation cancelled."
    }

    private func endTranslation() {
        translationTask = nil
        translationID = nil
        translationProgress = nil
        download = nil
    }

    // MARK: - Drafts

    var canDraft: Bool {
        draftAvailability == .available && !isDrafting && editor.preview.player.currentItem != nil
    }

    func writeDraft() {
        guard canDraft else { return }
        let id = UUID()
        draftID = id
        isDrafting = true
        let writer = writer
        let captions = track?.lines.map(\.text).filter { !$0.allSatisfy(\.isWhitespace) } ?? []
        let item = editor.preview.player.currentItem
        draftTask = Task { [weak self] in
            do {
                let pictures = await Self.pictures(of: item)
                try Task.checkCancellation()
                let draft = try await writer.write(captions: captions, pictures: pictures)
                guard let self, self.draftID == id else { return }
                self.endDraft()
                self.draft = draft
                self.editor.statusMessage = "The drafts are ready to copy."
            } catch {
                guard let self, self.draftID == id else { return }
                self.endDraft()
                self.editor.statusMessage = EditorModel.failureStatusMessage(
                    summary: "Could not write drafts", detail: error.localizedDescription)
            }
        }
    }

    func cancelDraft() {
        guard isDrafting else { return }
        draftTask?.cancel()
        endDraft()
        editor.statusMessage = "Drafting cancelled."
    }

    private func endDraft() {
        draftTask = nil
        draftID = nil
        isDrafting = false
    }

    /// Three small pictures of the finished video. A frame that can't be drawn is
    /// left out.
    private static func pictures(of item: AVPlayerItem?) async -> [CGImage] {
        guard let item, let videoComposition = item.videoComposition,
              let duration = try? await item.asset.load(.duration), duration.isNumeric else { return [] }
        // Nothing else uses the generator.
        nonisolated(unsafe) let generator = AVAssetImageGenerator(asset: item.asset)
        generator.videoComposition = videoComposition
        generator.maximumSize = CGSize(width: 512, height: 512)
        var pictures: [CGImage] = []
        for share in [1.0 / 6, 1.0 / 2, 5.0 / 6] {
            if let picture = try? await generator.image(at: CMTimeMultiplyByFloat64(duration, multiplier: share)).image {
                pictures.append(picture)
            }
        }
        return pictures
    }
}
