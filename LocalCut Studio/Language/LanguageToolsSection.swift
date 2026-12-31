import AppKit
import FoundationModels
import LocalCutCore
import LocalCutPlatform
import SwiftUI
import Translation

/// Inspector controls that translate captions and draft texts for a post.
struct LanguageToolsSection: View {
    let model: EditorModel
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        translation
            .translationTask(model.languageTools.download) { session in
                // SwiftUI made it for this closure only.
                nonisolated(unsafe) let session = session
                do {
                    try await session.prepareTranslation()
                    model.languageTools.finishDownload(nil)
                } catch {
                    model.languageTools.finishDownload(error)
                }
            }
            .task(id: scenePhase) { await model.languageTools.refresh() }
        drafts
    }

    // MARK: - Translation

    private var translation: some View {
        @Bindable var tools = model.languageTools
        return Section("Translate Captions") {
            if let track = tools.track {
                if model.project.captionTracks.count > 1 {
                    Picker("Captions", selection: Binding(get: { track.id }, set: { tools.trackID = $0 })) {
                        ForEach(model.project.captionTracks) { Text($0.name).tag($0.id) }
                    }
                }
                Group {
                    Picker("From", selection: $tools.source) {
                        Text("Automatic").tag(Locale.Language?.none)
                        languageOptions
                    }
                    Picker("To", selection: $tools.target) {
                        Text("Chinese or English").tag(Locale.Language?.none)
                        languageOptions
                    }
                    .help("Without a choice, captions are translated to Chinese, and Chinese captions to English.")
                }
                .disabled(tools.translationProgress != nil)
                if let progress = tools.translationProgress {
                    HStack {
                        ProgressView(value: progress) { Text("Translating…") }
                        Button("Cancel") { tools.cancelTranslation() }
                            .accessibilityLabel("Cancel translation")
                    }
                    .font(.caption)
                } else {
                    Button("Translate") { tools.translate() }
                        .disabled(!tools.canTranslate)
                        .help("Adds a second caption track with the same timing.")
                }
            } else {
                Text("Add captions first.")
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var languageOptions: some View {
        ForEach(model.languageTools.languages, id: \.minimalIdentifier) { language in
            Text(LanguageTools.name(of: language)).tag(Optional(language))
        }
    }

    // MARK: - Drafts

    private var drafts: some View {
        let tools = model.languageTools
        return Section("Post Drafts") {
            if let reason = unavailableReason {
                Text(reason)
                    .foregroundStyle(.secondary)
            } else if tools.isDrafting {
                HStack {
                    ProgressView { Text("Writing…") }
                        .progressViewStyle(.linear)
                    Button("Cancel") { tools.cancelDraft() }
                        .accessibilityLabel("Cancel drafting")
                }
                .font(.caption)
            } else {
                Button(tools.draft == nil ? "Write Drafts" : "Write New Drafts") { tools.writeDraft() }
                    .disabled(!tools.canDraft)
                    .help("Uses the captions and three pictures from the video.")
            }
            if let draft = tools.draft {
                ForEach(Array(draft.titles.enumerated()), id: \.offset) { index, title in
                    copyRow("Title \(index + 1)", title)
                }
                copyRow("Hashtags", draft.hashtags.joined(separator: " "))
                copyRow("文案", draft.chineseCopy)
            }
            Text("Written on this Mac, and never sent anywhere. Check the facts before you post. The drafts are not saved with the project.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func copyRow(_ label: String, _ text: String) -> some View {
        LabeledContent(label) {
            HStack(alignment: .firstTextBaseline) {
                Text(text)
                    .textSelection(.enabled)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button("Copy", systemImage: "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("Copy \(label)")
                .accessibilityLabel("Copy \(label)")
            }
        }
    }

    private var unavailableReason: String? {
        switch model.languageTools.draftAvailability {
        case .available: nil
        case .unavailable(.deviceNotEligible): "This Mac doesn't support Apple Intelligence."
        case .unavailable(.appleIntelligenceNotEnabled): "Turn on Apple Intelligence in System Settings to write drafts."
        case .unavailable(.modelNotReady): "macOS is still preparing the language model. Try again later."
        case .unavailable: "The language model isn't available on this Mac."
        }
    }
}
