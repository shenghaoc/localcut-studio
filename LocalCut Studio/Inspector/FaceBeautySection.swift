import LocalCutCore
import SwiftUI

/// Inspector controls that reshape the faces in the selected clip.
struct FaceBeautySection: View {
    let model: EditorModel
    @State private var keyframedFeature = FaceBeautyEffect.Feature.jaw

    private var effects: ClipEffects { model.effects }

    var body: some View {
        let beauty = effects.faceBeauty
        Section("Face Shape") {
            if effects.canFindFaces == false {
                Text("This Mac can't find faces. A clip with this effect can't be played or exported here.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Group {
                ForEach(FaceBeautyEffect.Feature.allCases, id: \.self) { feature in
                    LabeledSliderRow(
                        label: feature.title,
                        display: percent(beauty[feature].defaultValue, of: feature),
                        value: Binding(
                            get: { effects.faceBeauty[feature].defaultValue },
                            set: { value in effects.updateFaceBeauty { $0[feature].defaultValue = value } }),
                        range: feature.range,
                        resetAction: {
                            effects.updateFaceBeauty { $0[feature].defaultValue = 0 }
                            model.history.commitCoalesced()
                        })
                }
                Toggle("Smooth Skin Only on Faces", isOn: Binding(
                    get: { effects.faceBeauty.smoothsOnlyFaces },
                    set: { value in effects.updateFaceBeauty { $0.smoothsOnlyFaces = value } }))
                    .toggleStyle(.checkbox)
                    .help("Keeps the Beauty section's smoothing away from skin-coloured things that are not a face.")
            }
            .disabled(effects.canFindFaces != true)

            keyframes(of: keyframedFeature)

            Text("Changes up to four faces, the largest first. The effect fades when a face turns away. Where the faces are is never saved.")
                .font(.caption)
                .foregroundStyle(.secondary)
            Button("Reset") { effects.resetFaceBeauty() }
                .controlSize(.small)
                .disabled(model.selectedClip?.effects.faceBeauty == nil)
        }
        .task { await effects.checkFaceFinder() }
    }

    @ViewBuilder
    private func keyframes(of feature: FaceBeautyEffect.Feature) -> some View {
        let track = effects.faceBeauty[feature]
        let time = model.timeline.sourceTimeAtPlayhead
        Picker("Keyframes For", selection: $keyframedFeature) {
            ForEach(FaceBeautyEffect.Feature.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        KeyframeTrackGroup(
            title: "Face Shape Keyframes",
            timeTitle: "Clip Time",
            localTime: time,
            valueTitle: "Value",
            value: percent(time.map(track.bezierValue(at:)) ?? track.defaultValue, of: feature),
            count: track.keyframes.count,
            navigation: KeyframeNavBar(
                keyframeKind: "face shape",
                canGoToPrevious: effects.previousFaceKeyframe(feature) != nil,
                canAddOrUpdate: time != nil,
                canRemove: effects.faceKeyframeAtPlayhead(feature) != nil,
                canGoToNext: effects.nextFaceKeyframe(feature) != nil,
                hasKeyframeAtPlayhead: effects.faceKeyframeAtPlayhead(feature) != nil,
                onPrevious: { effects.seek(to: effects.previousFaceKeyframe(feature)) },
                onAddOrUpdate: { effects.addOrUpdateFaceKeyframe(feature) },
                onRemove: { effects.removeFaceKeyframe(feature) },
                onNext: { effects.seek(to: effects.nextFaceKeyframe(feature)) }))
    }

    private func percent(_ value: Float, of feature: FaceBeautyEffect.Feature) -> String {
        let number = Int((value * 100).rounded())
        return feature.range.lowerBound < 0 && number > 0 ? "+\(number)%" : "\(number)%"
    }
}

private extension FaceBeautyEffect.Feature {
    var title: String {
        switch self {
        case .jaw: String(localized: "Slim Jaw")
        case .eyes: String(localized: "Enlarge Eyes")
        case .nose: String(localized: "Nose Width")
        case .mouth: String(localized: "Mouth Size")
        }
    }
}
