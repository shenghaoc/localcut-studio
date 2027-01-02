import CoreMedia
import Foundation
import LocalCutCore
import LocalCutPlatform

extension ClipEffects {
    var portraitMatte: PortraitMatteEffect? { editor.selectedClip?.effects.portraitMatte }

    /// Turns the matte of the selected clip on or off, or changes how it looks.
    func setPortraitMatte(_ matte: PortraitMatteEffect?) {
        guard let id = editor.selectedVideoClipID, matte != portraitMatte else { return }
        editor.history.performCoalesced(matte == nil ? "Remove Portrait Matte" : "Adjust Portrait Matte",
                                        target: id, rebuild: .debounced) {
            editor.timeline.updateClip(id) { $0.effects.portraitMatte = matte }
        }
    }

    /// The clip that was placed behind the selected one, while it still exists.
    var matteBackgroundClip: Clip? {
        portraitMatte?.backgroundClipID.flatMap(editor.timeline.clip(for:))
    }

    /// Places a media item behind the people in the selected clip, on the track
    /// below. It replaces the one that was placed there before.
    func placeMatteBackground(_ media: MediaItem) {
        guard let id = editor.selectedVideoClipID, let clip = editor.timeline.clip(for: id),
              var matte = portraitMatte, media.hasVideo, media.duration > .zero,
              let position = editor.project.videoTracks.firstIndex(where: { $0.clips.contains { $0.id == id } }) else { return }

        let picture = CGRect(origin: .zero, size: media.naturalSize).applying(media.preferredTransform)
        let fill = ReframePath(source: picture.size, canvas: editor.project.renderSize).fillScale
        var background = Clip(mediaID: media.id, sourceStart: .zero,
                              duration: CMTimeMinimum(media.duration, clip.outputDuration),
                              timelineStart: clip.timelineStart)
        if fill > 1.001 {
            background.transformKeyframes = Keyframed(
                keyframes: [Keyframe(time: .zero, value: Transform2D(translateX: 0, translateY: 0,
                                                                     scale: Float(fill), rotation: 0))],
                defaultValue: .identity)
        }

        editor.history.perform("Replace Background") {
            if let previous = matteBackgroundClip {
                editor.timeline.track(for: previous.id)?.clips.removeAll { $0.id == previous.id }
            }
            let below = position > 0 ? editor.project.videoTracks[position - 1] : nil
            if let below, !below.clips.contains(where: {
                $0.timelineStart < background.timelineEnd && background.timelineStart < $0.timelineEnd
            }) {
                below.clips.append(background)
            } else {
                let track = Track(name: "Background", kind: .video)
                track.clips = [background]
                editor.project.videoTracks.insert(track, at: position)
            }
            matte.mode = .replace
            matte.backgroundClipID = background.id
            editor.timeline.updateClip(id) { $0.effects.portraitMatte = matte }
            editor.timeline.sanitizeTransitions()
            editor.scheduleRebuild()
        }
        editor.statusMessage = background.duration < clip.outputDuration
            ? "Placed \(media.name) behind the clip. It is shorter than the clip, so the end has a black background."
            : "Placed \(media.name) behind the clip."
    }

    /// Asks once per session whether this Mac can find people in a picture.
    func checkPersonMatte() async {
        guard canFindPeople == nil else { return }
        canFindPeople = await PersonMatte.isAvailable()
    }
}
