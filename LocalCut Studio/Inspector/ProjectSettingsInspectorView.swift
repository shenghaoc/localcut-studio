import SwiftUI
import LocalCutCore

struct ProjectSettingsInspectorView: View {
    @Bindable var model: EditorModel
    @ScaledMetric(relativeTo: .body) private var canvasFieldWidth: CGFloat = 80

    var body: some View {
        Group {
            inspectorSubsectionHeading("Canvas")
            Picker("Aspect", selection: aspectBinding) {
                ForEach(ProjectAspect.builtIns) { aspect in
                    Text(aspect.displayName).tag(aspect)
                }
                Text("Custom").tag(ProjectAspect.custom)
            }
            .help("Choose the project canvas aspect ratio for preview and export")
            .accessibilityLabel("Project canvas aspect ratio")
            if model.project.aspect == .custom {
                LabeledContent("Width") {
                    TextField("Width", value: customWidthBinding, format: .number)
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                        .frame(width: canvasFieldWidth)
                        .help("Enter a custom canvas width in pixels")
                        .accessibilityLabel("Custom canvas width in pixels")
                }
                LabeledContent("Height") {
                    TextField("Height", value: customHeightBinding, format: .number)
                        .labelsHidden()
                        .multilineTextAlignment(.trailing)
                        .frame(width: canvasFieldWidth)
                        .help("Enter a custom canvas height in pixels")
                        .accessibilityLabel("Custom canvas height in pixels")
                }
            } else {
                LabeledContent("Canvas") {
                    Text("\(Int(model.project.renderSize.width))×\(Int(model.project.renderSize.height))")
                        .foregroundStyle(.secondary)
                }
            }
            Picker("Frame Rate", selection: frameRateBinding) {
                Text("24 fps").tag(24.0)
                Text("30 fps").tag(30.0)
                Text("60 fps").tag(60.0)
            }
            .help("Choose the project frame rate in frames per second")
            .accessibilityLabel("Project frame rate")

            Divider()
            inspectorSubsectionHeading("Safe Zones")
            Toggle("Show Safe Zones", isOn: $model.showSafeZones)
                .help("Overlay platform-specific safe-zone guides on the preview canvas")
                .onChange(of: model.showSafeZones) { _, newValue in
                    if newValue { model.surfaceSafeZoneLoadErrors() }
                }
            Picker("Platform", selection: $model.selectedSafeZoneProfileID) {
                ForEach(SafeZoneLibrary.builtInProfiles) { profile in
                    Text(profile.displayName).tag(profile.platformID)
                }
            }
            .help("Choose a platform safe-zone profile (TikTok, YouTube Shorts, Instagram Reels, etc.)")
            .accessibilityLabel("Safe zone platform profile")
            if let profile = model.selectedSafeZoneProfile,
               !SafeZoneLibrary.isProfile(
                profile,
                compatibleWith: model.project.aspect,
                renderSize: model.project.renderSize) {
                Text("Switch the project aspect to \(profile.aspect.displayName) to show this overlay.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Divider()
            inspectorSubsectionHeading("Colour")
            Picker("Working Space", selection: workingColourSpaceBinding) {
                ForEach(WorkingColourSpace.allCases) { space in
                    Text(space.displayName).tag(space)
                }
            }
            .help("sRGB is the safe default. Display P3 / Rec.2020 are advanced — verify on a calibrated reference monitor.")

            if model.project.workingColourSpace != .sRGB {
                Text("Wide-gamut working space — verify on a calibrated reference monitor.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Toggle("Show scopes", isOn: $model.showScopes)
                .help("Show waveform and vectorscope panels beside the preview")
        }
    }

    private func inspectorSubsectionHeading(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
            .accessibilityAddTraits(.isHeader)
    }

    private var aspectBinding: Binding<ProjectAspect> {
        Binding(
            get: { model.project.aspect },
            set: { model.setProjectAspect($0) })
    }

    private var customWidthBinding: Binding<Double> {
        Binding(
            get: { model.project.renderSize.width },
            set: { newValue in
                model.setRenderSize(CGSize(width: newValue, height: model.project.renderSize.height))
            })
    }

    private var customHeightBinding: Binding<Double> {
        Binding(
            get: { model.project.renderSize.height },
            set: { newValue in
                model.setRenderSize(CGSize(width: model.project.renderSize.width, height: newValue))
            })
    }

    private var frameRateBinding: Binding<Double> {
        Binding(
            get: { model.project.frameRate },
            set: { model.setFrameRate($0) })
    }

    private var workingColourSpaceBinding: Binding<WorkingColourSpace> {
        Binding(
            get: { model.project.workingColourSpace },
            set: { model.setWorkingColourSpace($0) })
    }
}
