import CoreMedia
import SwiftUI
import LocalCutCore

struct OverlayListInspectorView: View {
    let model: EditorModel
    @State private var showOverlayImporter = false
    @State private var pendingOverlayType: OverlaySourceType = .animatedImage

    var body: some View {
        Group {
            if model.project.overlays.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    Text("No overlays. Add an animated image, alpha video, or Lottie overlay to the project.")
                        .font(.body)
                        .foregroundStyle(.secondary)
                    addOverlayMenu
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                }
            } else {
                HStack {
                    addOverlayMenu
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    Spacer()
                }

                ForEach(model.project.overlays) { overlay in
                    HStack {
                        Circle()
                            .fill(model.selectedOverlayID == overlay.id ? Color.lcAccent : Color.clear)
                            .frame(width: 8, height: 8)
                            .accessibilityHidden(true)
                        Text(overlay.sourceType.displayName)
                        Spacer()
                        Text(TimeFormatting.timecode(overlay.timelineStart.seconds))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                    .onTapGesture {
                        model.selectOverlay(overlay.id)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityAddTraits(model.selectedOverlayID == overlay.id ? [.isButton, .isSelected] : .isButton)
                    .accessibilityLabel("\(overlay.sourceType.displayName) overlay at \(TimeFormatting.timecode(overlay.timelineStart.seconds))")
                }
                .onDelete { indexSet in
                    // Remove in descending order so earlier removals don't shift
                    // the indices of later entries.
                    for index in indexSet.sorted().reversed() {
                        model.removeOverlay(id: model.project.overlays[index].id)
                    }
                }
            }
        }
        .fileImporter(
            isPresented: $showOverlayImporter,
            allowedContentTypes: pendingOverlayType.allowedContentTypes,
            allowsMultipleSelection: false
        ) { [weak model] result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                Task { [weak model] in
                    await model?.importOverlay(from: url, sourceType: pendingOverlayType)
                }
            case .failure(let error):
                guard let message = FileImporterErrorPresentation.statusMessage(
                    summary: "Could not open overlay",
                    error: error,
                    recoverySuggestion: "Choose a readable overlay file and try again.")
                else { return }
                model?.statusMessage = message
            }
        }
    }

    private var addOverlayMenu: some View {
        Menu {
            Button("Animated Image (GIF/WebP/APNG)") {
                pendingOverlayType = .animatedImage
                showOverlayImporter = true
            }
            Button("Alpha Video") {
                pendingOverlayType = .alphaVideo
                showOverlayImporter = true
            }
            Button("Lottie") {
                pendingOverlayType = .lottie
                showOverlayImporter = true
            }
        } label: {
            Label("Add Overlay", systemImage: "plus")
        }
    }
}
