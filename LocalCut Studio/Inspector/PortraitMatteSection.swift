import AppKit
import LocalCutCore
import SwiftUI

/// Inspector controls that separate people from the background.
struct PortraitMatteSection: View {
    let model: EditorModel

    private var effects: ClipEffects { model.effects }

    var body: some View {
        Section("Portrait Matte") {
            if effects.canFindPeople == false {
                Text("This Mac can't separate people from the background. A clip with this effect can't be played or exported here.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Picker("Background", selection: mode) {
                Text("Original").tag(PortraitMatteEffect.Mode?.none)
                Text("Remove").tag(PortraitMatteEffect.Mode?.some(.remove))
                Text("Replace").tag(PortraitMatteEffect.Mode?.some(.replace))
                Text("Blur").tag(PortraitMatteEffect.Mode?.some(.blur))
            }
            .disabled(effects.canFindPeople != true && effects.portraitMatte == nil)

            if let matte = effects.portraitMatte {
                switch matte.mode {
                case .remove:
                    caption("Shows the tracks below the clip.")
                case .replace:
                    replacement(matte)
                case .blur:
                    LabeledSliderRow(
                        label: "Blur", display: "\(Int(matte.blur * 100))%",
                        value: binding(matte, \.blur), range: 0...1)
                }
                Picker("Edges", selection: binding(matte, \.quality)) {
                    Text("Balanced").tag(PortraitMatteEffect.Quality.balanced)
                    Text("Accurate").tag(PortraitMatteEffect.Quality.accurate)
                }
                if matte.quality == .accurate {
                    caption("Accurate edges are too slow for smooth playback. Exports only take longer.")
                }
            }
        }
        .task { await effects.checkPersonMatte() }
    }

    @ViewBuilder
    private func replacement(_ matte: PortraitMatteEffect) -> some View {
        if let clip = effects.matteBackgroundClip {
            LabeledContent("Clip", value: model.project.media(for: clip.mediaID)?.name ?? "")
            Button("Use a Colour") {
                var matte = matte
                matte.backgroundClipID = nil
                effects.setPortraitMatte(matte)
            }
        } else if matte.backgroundClipID != nil {
            caption("The background clip was deleted. Choose another one, or a colour.")
            Button("Use a Colour") {
                var matte = matte
                matte.backgroundClipID = nil
                effects.setPortraitMatte(matte)
            }
        } else {
            ColorPicker("Colour", selection: colour(matte), supportsOpacity: false)
        }
        Menu("Place a Clip Behind…") {
            ForEach(model.project.mediaItems.filter(\.hasVideo)) { media in
                Button(media.name) { effects.placeMatteBackground(media) }
            }
        }
        .help("Adds the media to the track below this clip.")
    }

    private func caption(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(.caption)
            .foregroundStyle(.secondary)
    }

    private var mode: Binding<PortraitMatteEffect.Mode?> {
        Binding(
            get: { effects.portraitMatte?.mode },
            set: { mode in
                guard let mode else { return effects.setPortraitMatte(nil) }
                var matte = effects.portraitMatte ?? PortraitMatteEffect()
                matte.mode = mode
                effects.setPortraitMatte(matte)
            })
    }

    private func binding<Value>(_ matte: PortraitMatteEffect,
                                _ keyPath: WritableKeyPath<PortraitMatteEffect, Value>) -> Binding<Value> {
        Binding(
            get: { matte[keyPath: keyPath] },
            set: { value in
                var matte = matte
                matte[keyPath: keyPath] = value
                effects.setPortraitMatte(matte)
            })
    }

    private func colour(_ matte: PortraitMatteEffect) -> Binding<Color> {
        Binding(
            get: { Color(cgColor: matte.colour.cgColor) },
            set: { colour in
                guard let colour = NSColor(colour).usingColorSpace(.sRGB) else { return }
                var matte = matte
                matte.colour = RGBAColour(red: Float(colour.redComponent), green: Float(colour.greenComponent),
                                          blue: Float(colour.blueComponent))
                effects.setPortraitMatte(matte)
            })
    }
}
