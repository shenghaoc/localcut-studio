import AppKit
import AVFoundation
import SwiftUI
import LocalCutCore

/// Extracted view to isolate `@Observable` high-frequency updates (like `model.preview.currentTime`)
/// from the main `InspectorView.body`, preventing unnecessary re-renders of the entire form during playback.
struct CoverInspectorView: View {
    @Bindable var model: EditorModel
    @State private var coverPreviewImage: NSImage?
    @State private var coverPreviewIsLoading = false
    @State private var coverPreviewError: String?

    var body: some View {
        Section("Cover") {
            coverPreview
            LabeledContent("Time") {
                CoverTimeLabelView(model: model)
            }
            HStack {
                Button {
                    model.nudgeCoverFrame(byFrames: -1)
                } label: {
                    Label("Previous Frame", systemImage: "backward.frame")
                }
                .labelStyle(.iconOnly)
                .disabled(model.preview.totalDuration <= 0)
                .controlSize(.small)
                .help("Move cover frame back one frame")
                .accessibilityLabel("Move cover frame back one frame")

                Button("Set to Playhead") {
                    model.setCoverTimeToPlayhead()
                }
                .controlSize(.small)
                .help("Use the current playhead position as the cover frame time")
                .accessibilityLabel("Set cover frame to current playhead position")

                Button {
                    model.nudgeCoverFrame(byFrames: 1)
                } label: {
                    Label("Next Frame", systemImage: "forward.frame")
                }
                .labelStyle(.iconOnly)
                .disabled(model.preview.totalDuration <= 0)
                .controlSize(.small)
                .help("Move cover frame forward one frame")
                .accessibilityLabel("Move cover frame forward one frame")
                Spacer()
            }
            Picker("Format", selection: coverFormatBinding) {
                ForEach(CoverFormat.allCases) { format in
                    Text(format.displayName).tag(format)
                }
            }
            .help("Choose the cover image output format (PNG, JPEG, or HEIC)")
            .accessibilityLabel("Cover image output format")
            TextField("Title", text: coverTitleBinding)
                .help("Optional title text drawn onto the cover image")
                .accessibilityLabel("Cover title text")
                .onSubmit { model.history.commitCoalesced() }
            HStack {
                Button {
                    exportCoverTapped()
                } label: {
                    Label("Export Cover…", systemImage: "photo")
                }
                .help("Save the cover image to a file")
                .disabled(model.preview.totalDuration <= 0)
                .controlSize(.small)
                Spacer()
            }
        }
    }

    @ViewBuilder
    private var coverPreview: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6)
                .fill(Color.secondary.opacity(0.12))
                .frame(maxWidth: .infinity)
                .aspectRatio(coverPreviewAspectRatio, contentMode: .fit)
            if let coverPreviewImage {
                Image(nsImage: coverPreviewImage)
                    .resizable()
                    .scaledToFit()
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            } else if coverPreviewIsLoading {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Generating cover preview…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else if let coverPreviewError {
                Text(coverPreviewError)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(8)
            }
        }
        .frame(maxHeight: 180)
        .task(id: coverPreviewKey) {
            await refreshCoverPreview()
        }
    }

    private var coverPreviewAspectRatio: CGFloat {
        let size = model.project.renderSize
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else {
            return 16.0 / 9.0
        }
        return size.width / size.height
    }

    private var coverPreviewKey: String {
        let cover = model.project.coverFrame
        let title = cover?.title?.text ?? ""
        let isPlaying = model.preview.isPlaying
        let time = cover?.time.cmTime.sanitized.seconds ?? (isPlaying ? -1 : model.preview.currentTime)
        return [
            "\(CoverPreviewInvalidationKey.make(for: model.project))",
            "\(isPlaying)",
            "\(time)",
            cover?.format.rawValue ?? CoverFormat.png.rawValue,
            title,
            "\(model.project.renderSize.width)x\(model.project.renderSize.height)",
            model.project.workingColourSpace.rawValue,
        ].joined(separator: "|")
    }

    private func refreshCoverPreview() async {
        guard model.preview.totalDuration > 0, !model.preview.isPlaying else {
            if model.preview.totalDuration <= 0 {
                coverPreviewImage = nil
                coverPreviewError = nil
            }
            coverPreviewIsLoading = false
            return
        }
        coverPreviewIsLoading = true
        coverPreviewError = nil
        coverPreviewImage = nil
        do {
            let data = try await model.makeCoverImageData()
            guard !Task.isCancelled else {
                coverPreviewIsLoading = false
                return
            }
            coverPreviewImage = NSImage(data: data)
            coverPreviewError = coverPreviewImage == nil ? "Cover preview unavailable." : nil
        } catch {
            guard !Task.isCancelled else {
                coverPreviewIsLoading = false
                return
            }
            coverPreviewImage = nil
            coverPreviewError = "Cover preview unavailable."
        }
        coverPreviewIsLoading = false
    }

    private var coverFormatBinding: Binding<CoverFormat> {
        Binding(
            get: { model.project.coverFrame?.format ?? .png },
            set: { model.setCoverFormat($0) })
    }

    private var coverTitleBinding: Binding<String> {
        Binding(
            get: { model.project.coverFrame?.title?.text ?? "" },
            set: { model.setCoverTitle($0) })
    }

    private func exportCoverTapped() {
        let format = model.project.coverFrame?.format ?? .png
        let panel = NSSavePanel()
        if let type = UTType(filenameExtension: format.fileExtension) {
            panel.allowedContentTypes = [type]
        }
        panel.nameFieldStringValue = "\(model.project.name)-cover.\(format.fileExtension)"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { [weak model] in await model?.exportCover(to: url) }
    }
}

private struct CoverTimeLabelView: View {
    var model: EditorModel

    var body: some View {
        Text(coverTimeLabel)
            .foregroundStyle(.secondary)
            .monospacedDigit()
    }

    private var coverTimeLabel: String {
        let time = model.project.coverFrame?.time.cmTime.sanitized.seconds ?? model.preview.currentTime
        return TimeFormatting.timecode(time)
    }
}
