import SwiftUI
import AppKit
import AVFoundation
import UniformTypeIdentifiers
import LocalCutCore

/// Context-sensitive properties for the current selection plus project-wide
/// render settings.
struct InspectorView: View {
    @Bindable var model: EditorModel
    @State private var showLUTImporter = false
    @State private var showLookImporter = false
    @State private var showProjectSettings = false
    @State private var showOverlayList = false
    @State private var showScreencastTools = false
    @State private var showTutorialFinishing = false

    var body: some View {
        // The side rail's segmented switcher (EditorSideRailView) is the sole
        // heading for the Inspector pane — adding an EditorPanelHeader here
        // would duplicate the tab label and create a VoiceOver header echo.
        // Sibling Audio/Captions panes already comply (audit P2).
        Form {
            if let transition = model.selectedTransition {
                TransitionInspectorSection(model: model, transition: transition)
            } else if let overlay = model.selectedOverlay {
                OverlayInspectorSection(model: model, overlay: overlay)
            } else if let clip = model.selectedClip {
                ClipInspectorSection(model: model, clip: clip)
                SpeedInspectorSection(model: model, clip: clip)
                if clipIsVideo(clip) {
                    ColourInspectorSection(model: model, showLUTImporter: $showLUTImporter)
                    LooksInspectorSection(model: model, showLookImporter: $showLookImporter)
                    BeautyInspectorSection(model: model)
                    FaceBeautySection(model: model)
                    PortraitMatteSection(model: model)
                    SmartReframeSection(model: model, clip: clip)
                } else {
                    AudioClipFadesInspectorView(model: model, clip: clip)
                }
            } else if let media = model.selectedMedia {
                MediaInspectorSection(media: media)
            } else {
                Section {
                    Text("Select a clip or media item.")
                        .foregroundStyle(.secondary)
                }
            }

            CoverInspectorView(model: model)

            Section("Project Settings", isExpanded: $showProjectSettings) {
                ProjectSettingsInspectorView(model: model)
            }

            Section("Overlays", isExpanded: $showOverlayList) {
                OverlayListInspectorView(model: model)
            }

            Section("Screencast Tools", isExpanded: $showScreencastTools) {
                ScreencastInspectorView(model: model)
            }

            Section("Tutorial Finishing", isExpanded: $showTutorialFinishing) {
                TutorialFinishingInspectorView(model: model)
            }
        }
        .formStyle(.grouped)
        .fileImporter(
            isPresented: $showLUTImporter,
            allowedContentTypes: [UTType(filenameExtension: "cube") ?? .data],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                model.effects.importLUT(url: url)
            case .failure(let error):
                guard let message = FileImporterErrorPresentation.statusMessage(
                    summary: "Could not open LUT",
                    error: error,
                    recoverySuggestion: "Choose a readable .cube LUT and try again.")
                else { return }
                model.statusMessage = message
            }
        }
        .fileImporter(
            isPresented: $showLookImporter,
            allowedContentTypes: [.localCutLookPreset],
            allowsMultipleSelection: false
        ) { [weak model] result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                Task { [weak model] in
                    await model?.effects.importLookPreset(url: url)
                }
            case .failure(let error):
                guard let message = FileImporterErrorPresentation.statusMessage(
                    summary: "Could not open look preset",
                    error: error,
                    recoverySuggestion: "Choose a readable LocalCut look preset and try again.")
                else { return }
                model?.statusMessage = message
            }
        }
    }

    private func clipIsVideo(_ clip: Clip) -> Bool {
        model.timeline.track(for: clip.id)?.kind == .video
    }
}
