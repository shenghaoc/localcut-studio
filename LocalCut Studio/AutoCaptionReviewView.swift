import SwiftUI
import CoreMedia
import LocalCutCore
import LocalCutDomain

/// Sheet for reviewing transcribed lines before they are added to the project.
struct AutoCaptionReviewView: View {
    @Bindable var model: EditorModel

    var body: some View {
        VStack(spacing: 0) {
            if let proposal = model.autoCaptions.proposal {
                header(proposal)
                Divider()
                if let language = proposal.suspectedLanguage {
                    languageWarning(language)
                    Divider()
                }
                let replaced = model.replacedAutoCaptionLines.count
                if replaced > 0 {
                    replacementNote(replaced)
                    Divider()
                }
                let mapper = model.autoCaptionMapper
                List(proposal.lines) { line in
                    row(line, range: mapper.flatMap { line.captionLine(using: $0) }?.range)
                }
                Divider()
                footer(proposal)
            }
        }
        .frame(minWidth: 500, minHeight: 400)
    }

    private func header(_ proposal: CaptionTranscriptionProposal) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text("Review Auto Captions")
                    .font(.headline)
                Text("Language: \(EditorModel.languageName(proposal.locale))")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text("\(proposal.acceptedCount) of \(proposal.lines.count) selected")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .padding()
    }

    private func languageWarning(_ language: Locale.Language) -> some View {
        let name = Locale.current.localizedString(forIdentifier: language.minimalIdentifier)
            ?? language.minimalIdentifier
        return Label("The text looks like \(name). If it is wrong, cancel and choose another language.",
                     systemImage: "exclamationmark.triangle.fill")
            .font(.subheadline)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
    }

    private func replacementNote(_ count: Int) -> some View {
        Label("This replaces \(count) earlier auto caption(s) of the clip, with any changes you made to them.",
              systemImage: "arrow.triangle.2.circlepath")
            .font(.subheadline)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
    }

    private func row(_ line: CaptionProposalLine, range: CMTimeRange?) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Toggle(isOn: Binding(
                get: { line.isAccepted },
                set: { model.setAutoCaptionLine(line.id, accepted: $0) })) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(line.text)
                        .foregroundStyle(line.isAccepted ? .primary : .secondary)
                    Text(range.map(timecodes) ?? "No longer in the clip")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.checkbox)
            Spacer()
            Button {
                if let range { model.seek(toSeconds: range.start.seconds) }
            } label: {
                Image(systemName: "play.circle")
            }
            .buttonStyle(.borderless)
            .disabled(range == nil)
            .help("Move the playhead to this line")
            .accessibilityLabel("Move the playhead to: \(line.text)")
        }
    }

    private func footer(_ proposal: CaptionTranscriptionProposal) -> some View {
        HStack {
            Button("Cancel", role: .cancel) { model.isAutoCaptionReviewPresented = false }
                .keyboardShortcut(.cancelAction)
            Spacer()
            Button("Select All") { model.setAllAutoCaptionLines(accepted: true) }
                .disabled(proposal.acceptedCount == proposal.lines.count)
            Button("Select None") { model.setAllAutoCaptionLines(accepted: false) }
                .disabled(proposal.acceptedCount == 0)
            Button("Add Captions") { model.applyAutoCaptions() }
                .keyboardShortcut(.defaultAction)
                .disabled(proposal.acceptedCount == 0)
        }
        .padding()
    }

    private func timecodes(_ range: CMTimeRange) -> String {
        "\(TimeFormatting.timecode(range.start.seconds)) – \(TimeFormatting.timecode(range.end.seconds))"
    }
}
