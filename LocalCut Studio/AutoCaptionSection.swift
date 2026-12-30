import SwiftUI
import LocalCutPlatform

/// Inspector controls that transcribe the selected clip.
struct AutoCaptionSection: View {
    @Bindable var model: EditorModel

    var body: some View {
        Section("Auto Captions") {
            if model.isAutoCaptioningAvailable {
                Picker("Language", selection: $model.autoCaptions.language) {
                    Text("Automatic").tag(Locale?.none)
                    ForEach(model.autoCaptions.languages, id: \.identifier) { locale in
                        Text(EditorModel.languageName(locale)).tag(Optional(locale))
                    }
                }
                .disabled(model.autoCaptions.progress != nil)
                .help("Automatic uses the language of the clip's audio track, or the system language.")

                if let progress = model.autoCaptions.progress {
                    progressRow(progress)
                } else {
                    Button("Transcribe Selected Clip") { model.startAutoCaptions() }
                        .disabled(!model.canStartAutoCaptions)
                        .help(model.canStartAutoCaptions
                              ? "Transcribe the clip on this Mac, then review the captions."
                              : "Select a timeline clip that has audio.")
                }
            } else {
                Text(ClipTranscriptionError.unavailable.localizedDescription)
                    .foregroundStyle(.secondary)
            }
        }
        .task { await model.loadAutoCaptionLanguages() }
    }

    private func progressRow(_ progress: ClipTranscriptionProgress) -> some View {
        HStack {
            switch progress {
            case .preparing:
                ProgressView { Text("Preparing…") }
                    .progressViewStyle(.linear)
            case .installingModel(let fraction):
                ProgressView(value: fraction) { Text("Downloading the speech model…") }
            case .transcribing(let fraction):
                ProgressView(value: fraction) { Text("Transcribing…") }
            }
            Button("Cancel") { model.cancelAutoCaptions() }
                .accessibilityLabel("Cancel transcription")
        }
        .font(.caption)
    }
}
