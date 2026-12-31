import AVFoundation
import Foundation
import FoundationModels
import LocalCutCore
@testable import LocalCutPlatform
@testable import LocalCut_Studio
import Testing
import Translation

private struct FakeTranslator: CaptionTranslating {
    var result = LanguageAvailability.Status.installed
    var respond: @Sendable ([String]) async throws -> [String] = { $0.map { "<\($0)>" } }

    func languages() async -> [Locale.Language] { ["zh-Hans", "en"].map(Locale.Language.init(identifier:)) }
    func status(from source: Locale.Language, to target: Locale.Language) async -> LanguageAvailability.Status { result }
    func translate(_ texts: [String], from source: Locale.Language, to target: Locale.Language,
                   progress: @escaping @Sendable (Double) -> Void) async throws -> [String] {
        try await respond(texts)
    }
}

private struct FakeWriter: DraftWriting {
    var availability = SystemLanguageModel.Availability.available
    var respond: @Sendable ([String], [CGImage]) async throws -> PostDraft

    func write(captions: [String], pictures: [CGImage]) async throws -> PostDraft { try await respond(captions, pictures) }
}

private nonisolated struct Failure: LocalizedError {
    var errorDescription: String? { "It broke." }
}

@MainActor
@Suite("Language tools")
struct LanguageToolsTests {
    private func makeModel(_ translator: FakeTranslator = FakeTranslator(),
                           texts: [String] = ["Good morning, everyone.", "Welcome back to the kitchen."]) -> EditorModel {
        let model = EditorModel()
        model.project.captionTracks = [CaptionTrack(name: "Captions", lines: texts.enumerated().map { index, text in
            CaptionLine(range: CMTimeRange(start: CMTime(value: Int64(index), timescale: 1), duration: CMTime(value: 1, timescale: 1)),
                        text: text)
        })]
        model.languageTools.translator = translator
        return model
    }

    private func translate(_ model: EditorModel) async {
        model.languageTools.translate()
        await model.languageTools.translationTask?.value
    }

    @Test("A translation is a second track, added in one undo step")
    func translateAndUndo() async throws {
        let model = makeModel()
        await translate(model)
        #expect(model.project.captionTracks.count == 2)
        #expect(model.project.captionTracks[1].lines.map(\.text) == ["<Good morning, everyone.>", "<Welcome back to the kitchen.>"])
        #expect(model.languageTools.translationProgress == nil)
        model.history.undo()
        #expect(model.project.captionTracks.map(\.name) == ["Captions"])
        #expect(!model.history.canUndo)
    }

    @Test("English goes to Chinese, Chinese to English, and a choice wins")
    func languages() {
        let english = makeModel()
        #expect(english.languageTools.pair?.source.languageCode == .english)
        #expect(english.languageTools.pair?.target.languageCode == .chinese)
        english.languageTools.target = Locale.Language(identifier: "ja")
        #expect(english.languageTools.pair?.target.languageCode == .japanese)

        let chinese = makeModel(texts: ["大家早上好，欢迎回到我的厨房。"])
        #expect(chinese.languageTools.pair?.source.languageCode == .chinese)
        #expect(chinese.languageTools.pair?.target.languageCode == .english)

        let unclear = makeModel(texts: ["…"])
        #expect(unclear.languageTools.pair == nil)
    }

    @Test("Missing languages are downloaded once, and a refusal ends the translation")
    func download() async {
        let model = makeModel(FakeTranslator(result: .supported))
        await translate(model)
        #expect(model.languageTools.download != nil)
        #expect(model.languageTools.translationProgress != nil)
        model.languageTools.finishDownload(CancellationError())
        #expect(model.languageTools.translationProgress == nil)
        #expect(model.languageTools.download == nil)

        await translate(model)
        model.languageTools.finishDownload(nil)
        await model.languageTools.translationTask?.value
        #expect(model.languageTools.download == nil, "it doesn't ask again and again")
        #expect(model.languageTools.translationProgress == nil)

        await translate(model)
        model.languageTools.translator = FakeTranslator()
        model.languageTools.finishDownload(nil)
        await model.languageTools.translationTask?.value
        #expect(model.project.captionTracks.count == 2)
    }

    @Test("Unsupported languages, errors and changed captions add nothing and say so")
    func failures() async {
        let unsupported = makeModel(FakeTranslator(result: .unsupported))
        await translate(unsupported)
        #expect(unsupported.statusMessage.contains("can't translate"))

        let failing = makeModel(FakeTranslator(respond: { _ in throw Failure() }))
        await translate(failing)
        #expect(failing.statusMessage.contains("It broke."))

        let changed = makeModel()
        changed.languageTools.translate()
        changed.project.captionTracks[0].replaceLines([])
        await changed.languageTools.translationTask?.value
        #expect(changed.statusMessage.contains("changed"))
        for model in [unsupported, failing, changed] {
            #expect(model.project.captionTracks.count == 1)
            #expect(model.languageTools.translationProgress == nil)
        }
    }

    @Test("A cancelled translation adds nothing")
    func cancel() async {
        let model = makeModel(FakeTranslator(respond: { texts in
            try? await Task.sleep(for: .seconds(60))
            return texts
        }))
        model.languageTools.translate()
        let task = model.languageTools.translationTask
        model.languageTools.cancelTranslation()
        await task?.value
        #expect(model.project.captionTracks.count == 1)
        #expect(model.statusMessage == "Translation cancelled.")
    }

    @Test("Drafts never change the project, and closing it removes them")
    func drafts() async {
        let model = makeModel()
        let expected = PostDraft(titles: ["A"], hashtags: ["#b"], chineseCopy: "好")
        model.languageTools.writer = FakeWriter(respond: { captions, _ in
            #expect(captions.count == 2)
            return expected
        })
        model.languageTools.writeDraft()
        #expect(!model.languageTools.isDrafting, "there is no video yet")
        model.preview.player.replaceCurrentItem(with: AVPlayerItem(asset: AVMutableComposition()))
        model.languageTools.writeDraft()
        await model.languageTools.draftTask?.value
        #expect(model.languageTools.draft == expected)
        #expect(!model.history.canUndo)

        model.languageTools.writer = FakeWriter(respond: { _, _ in throw Failure() })
        model.languageTools.writeDraft()
        await model.languageTools.draftTask?.value
        #expect(model.statusMessage.contains("It broke."))
        #expect(model.languageTools.draft == expected, "an error keeps the last drafts")
        model.languageTools.reset()
        #expect(model.languageTools.draft == nil)
    }

    @Test("The writer gets three small pictures of the finished video, also without captions")
    func pictures() async throws {
        let movie = try await makeVideoFixture(seconds: 1, fps: 10, size: CGSize(width: 1280, height: 720),
                                               codec: .proRes422) { context, size in
            context.setFillColor(red: 0, green: 1, blue: 0, alpha: 1)
            context.fill(CGRect(origin: .zero, size: size))
        }
        let media = try await loadedMedia(from: movie)
        let model = makeModel(texts: [])
        model.project.mediaItems = [media]
        model.project.videoTracks[0].clips = [
            Clip(mediaID: media.id, sourceStart: .zero, duration: CMTime(value: 1, timescale: 1), timelineStart: .zero),
        ]
        await model.rebuild()
        model.languageTools.writer = FakeWriter(respond: { captions, pictures in
            #expect(captions.isEmpty)
            #expect(pictures.count == 3)
            #expect(pictures.allSatisfy { max($0.width, $0.height) <= 512 })
            return PostDraft(titles: [], hashtags: [], chineseCopy: "")
        })
        model.languageTools.writeDraft()
        await model.languageTools.draftTask?.value
        #expect(model.languageTools.draft != nil)
    }

    @Test("Without the language model, drafts are off and translation still works")
    func modelUnavailable() async {
        let model = makeModel()
        model.languageTools.writer = FakeWriter(availability: .unavailable(.appleIntelligenceNotEnabled), respond: { _, _ in throw Failure() })
        await model.languageTools.refresh()
        model.preview.player.replaceCurrentItem(with: AVPlayerItem(asset: AVMutableComposition()))
        #expect(!model.languageTools.canDraft)
        #expect(model.languageTools.canTranslate)
        #expect(model.languageTools.languages.count == 2)
    }

    @Test("This Mac translates in order and keeps empty lines",
          .enabled("English and Chinese are installed") { await CaptionTranslator().status(
            from: Locale.Language(identifier: "en"), to: Locale.Language(identifier: "zh-Hans")) == .installed })
    func realTranslation() async throws {
        let result = try await CaptionTranslator().translate(
            ["One apple.", "", "Two dogs."], from: Locale.Language(identifier: "en"),
            to: Locale.Language(identifier: "zh-Hans")) { _ in }
        #expect(result.count == 3)
        #expect(result[0].contains("苹果"))
        #expect(result[1].isEmpty)
        #expect(result[2].contains("狗"))
    }

    @Test("This Mac writes drafts in the captions' language and in Chinese",
          .enabled("The language model is available") { SystemLanguageModel.default.isAvailable })
    func realDrafts() async throws {
        let draft = try await DraftWriter().write(
            captions: ["Today I repair a broken bicycle chain.", "First, clean the chain.",
                       "Then push the pin out, remove the damaged link and join the ends."],
            pictures: [])
        #expect(draft.titles.count == 3)
        #expect((5...10).contains(draft.hashtags.count))
        #expect(draft.hashtags.allSatisfy { $0.hasPrefix("#") && !$0.contains(" ") })
        #expect(CaptionTranslator.language(of: draft.titles)?.languageCode == .english)
        #expect(CaptionTranslator.language(of: [draft.chineseCopy])?.languageCode == .chinese)
    }
}
