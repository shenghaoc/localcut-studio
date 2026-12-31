import AVFoundation
import LocalCutCore
import LocalCutPlatform

extension CompositionBuilder {
    /// Splits clips at cuts and places each piece on its own composition
    /// track so rippled overlaps mix instead of corrupting one track, then
    /// crossfades the overlaps so transitions stay smooth and in sync.
    ///
    /// When the bus or per-clip envelopes contribute
    /// anything beyond defaults, ramps and baselines are multiplied through
    /// the master/track gain and per-clip envelope. A default project (master
    /// gain 1, empty track inputs, empty envelopes) gets no
    /// audio mix unless a crossfade is present.
    static func addAudio(of project: Project, cuts: [TransitionLayout.Cut],
                         to composition: AVMutableComposition,
                         includeLoudnessGain: Bool) async throws -> AVAudioMix? {
        var audioMixParameters: [AVMutableAudioMixInputParameters] = []
        var hasAudioCrossfade = false
        var hasBusContribution = false
        var hasTimePitchContribution = false
        // Loudness normalisation gain is a linear multiplier applied to all
        // audio tracks. Keep it in the audio mix only when no DSP insert owns
        // the offline/live cleanup path; otherwise VoiceCleanupDSP applies it
        // after denoise/gate/compression and before the limiter. Measurement
        // builds also opt out so a previously-applied gain does not bias the
        // next analysis pass.
        let appliesLoudnessInAudioMix = includeLoudnessGain
            && !project.voiceCleanup.requiresOfflineProcessing
        let loudnessGain = appliesLoudnessInAudioMix
            ? project.voiceCleanup.loudnessGainLinear
            : 1.0
        for projectTrack in project.audioTracks where !projectTrack.isMuted {
            let trackInput = project.trackInputs.first(where: { $0.id == projectTrack.id })
            let baseline = AudioBusMixing.baselineVolume(masterGain: project.masterGain,
                                                         trackInput: trackInput,
                                                         loudnessGain: loudnessGain)
            if baseline != 1 { hasBusContribution = true }

            var placed: [(track: AVMutableCompositionTrack, clip: Clip,
                          piece: TransitionLayout.Piece)] = []
            let ordered = projectTrack.clips.sorted { $0.timelineStart < $1.timelineStart }
            for clip in ordered {
                guard let media = project.media(for: clip.mediaID), media.hasAudio else { continue }
                let sourceTracks = try await media.asset.loadTracks(withMediaType: .audio)
                guard let sourceTrack = sourceTracks.first else { continue }
                let sourceSampleDuration = await media.audioRetimingSampleDuration()
                if !clip.volumeEnvelope.isEmpty { hasBusContribution = true }
                for piece in TransitionLayout.pieces(for: clip, overlap: .zero, cuts: cuts) {
                    guard let compTrack = composition.addMutableTrack(
                        withMediaType: .audio,
                        preferredTrackID: kCMPersistentTrackID_Invalid) else { continue }
                    _ = try insertRetimedPiece(
                        clip: clip,
                        piece: piece,
                        sourceTrack: sourceTrack,
                        sourceSampleDuration: sourceSampleDuration,
                        into: compTrack)
                    placed.append((compTrack, clip, piece))
                }
            }

            placed.sort { $0.piece.effectiveStart < $1.piece.effectiveStart }
            for index in placed.indices {
                let piece = placed[index].piece
                let clip = placed[index].clip
                let params = AVMutableAudioMixInputParameters(track: placed[index].track)
                if clip.hasTimeRemap {
                    // Pitch-preserving stretch uses the chosen spectral/time-domain
                    // algorithm; with preservation off we force `.varispeed` so the
                    // audio bends with the speed (chipmunk / slow-mo). Either way a
                    // retimed clip needs an audio mix, so flag the contribution.
                    params.audioTimePitchAlgorithm = clip.preservePitch
                        ? clip.pitchAlgorithm.avFoundationAlgorithm
                        : .varispeed
                    hasTimePitchContribution = true
                }
                let leadOverlap = index > 0
                    ? CMTimeMaximum(.zero, placed[index - 1].piece.effectiveEnd - piece.effectiveStart) : .zero
                let trailOverlap = index < placed.count - 1
                    ? CMTimeMaximum(.zero, piece.effectiveEnd - placed[index + 1].piece.effectiveStart) : .zero
                // A clip can be split into multiple pieces by another track's
                // transition cut. Fades only apply at the clip's actual head /
                // tail (not at every internal split), so flag the first / last
                // piece of each clip.
                let isFirstPieceOfClip = index == 0
                    || placed[index - 1].clip.id != clip.id
                let isLastPieceOfClip = index == placed.count - 1
                    || placed[index + 1].clip.id != clip.id

                // Transition crossfades are written first, baseline-multiplied,
                // so a default project (baseline = 1) produces the exact same
                // ramp values as before. The R6.5 regression test guards this.
                if leadOverlap > .zero {
                    params.setVolumeRamp(fromStartVolume: 0, toEndVolume: baseline,
                                         timeRange: CMTimeRange(start: piece.effectiveStart, duration: leadOverlap))
                    hasAudioCrossfade = true
                } else {
                    params.setVolume(baseline, at: piece.effectiveStart)
                }
                if trailOverlap > .zero {
                    params.setVolumeRamp(fromStartVolume: baseline, toEndVolume: 0,
                                         timeRange: CMTimeRange(start: piece.effectiveEnd - trailOverlap, duration: trailOverlap))
                    hasAudioCrossfade = true
                }

                applyVolumeEnvelope(clip.volumeEnvelope,
                                    on: params,
                                    clip: clip,
                                    piece: piece,
                                    isFirstPieceOfClip: isFirstPieceOfClip,
                                    isLastPieceOfClip: isLastPieceOfClip,
                                    leadOverlap: leadOverlap,
                                    trailOverlap: trailOverlap,
                                    baseline: baseline)

                audioMixParameters.append(params)
            }
        }

        guard hasAudioCrossfade || hasBusContribution || hasTimePitchContribution else { return nil }
        let mix = AVMutableAudioMix()
        mix.inputParameters = audioMixParameters
        return mix
    }
}

extension CompositionBuilder {
    /// Writes the clip's `VolumeEnvelope` ramps into `params`, baseline-multiplied
    /// so master/track gain still apply. Handles four awkward shapes:
    ///
    /// - **Clip-relative ramps.** `VolumeEnvelope.Ramp.range` is in clip-relative
    ///   time (so the automation moves with the clip on drag/trim); we project it
    ///   to effective time via each piece's clip-relative offset.
    /// - **Multi-piece clips.** A clip spanning another track's transition cut is
    ///   split into multiple pieces by `TransitionLayout.pieces`. Each piece only
    ///   covers a sub-range of clip-relative time, so we intersect ramps with that
    ///   sub-range and emit partial ramps. Fades go on the first / last piece only.
    /// - **Render-time fade clamp.** `fadeIn + fadeOut > clipDuration` ⇒ each fade
    ///   reduces to `clipDuration / 2` (see `VolumeEnvelope.clampedFades`).
    /// - **Transition crossfade conflicts.** Where a transition ramp already
    ///   occupies the head / tail of a piece, envelope writes inside that window
    ///   would overlap the crossfade, for which AVFoundation raises an
    ///   exception. We restrict envelope writes to the
    ///   non-transition portion of each piece so transitions remain authoritative
    ///   at the cut.
    private static func applyVolumeEnvelope(_ envelope: VolumeEnvelope,
                                            on params: AVMutableAudioMixInputParameters,
                                            clip: Clip,
                                            piece: TransitionLayout.Piece,
                                            isFirstPieceOfClip: Bool,
                                            isLastPieceOfClip: Bool,
                                            leadOverlap: CMTime,
                                            trailOverlap: CMTime,
                                            baseline: Float) {
        guard !envelope.isEmpty else { return }

        // Clip-relative offset of this piece in output time. Volume envelopes
        // are timeline gestures, so they follow the retimed clip length instead
        // of the raw source span.
        let pieceClipRelOffset = piece.outputOffset
        let pieceClipRelRange = CMTimeRange(start: pieceClipRelOffset, duration: piece.duration)

        // Envelope ramps to write, in clip-relative coordinates with their final
        // (baseline-multiplied) endpoint volumes. Fades degrade to no-op when a
        // transition crossfade already covers the same boundary.
        let envelopeRamps = envelope.segments(
            clipDuration: clip.outputDuration,
            crossfades: TransitionLayout.Crossfades(
                head: !isFirstPieceOfClip || leadOverlap > .zero,
                tail: !isLastPieceOfClip || trailOverlap > .zero)
        ).map { (range: $0.range, fromVolume: $0.fromVolume * baseline, toVolume: $0.toVolume * baseline) }

        for er in envelopeRamps {
            // Intersect with this piece's clip-relative range so we only emit
            // the portion that actually plays out of this piece.
            let inPiece = er.range.intersection(pieceClipRelRange)
            guard inPiece.duration > .zero else { continue }

            // Avoid overwriting the transition crossfade ramps written above.
            // Trim envelope writes that fall inside [pieceStart, pieceStart+leadOverlap]
            // or [pieceEnd-trailOverlap, pieceEnd] (in clip-relative coordinates).
            var trimmed = inPiece
            if leadOverlap > .zero {
                let leadEndCR = pieceClipRelRange.start + leadOverlap
                if trimmed.start < leadEndCR {
                    let cut = CMTimeMinimum(leadEndCR - trimmed.start, trimmed.duration)
                    trimmed = CMTimeRange(start: trimmed.start + cut,
                                          duration: trimmed.duration - cut)
                }
            }
            if trailOverlap > .zero {
                let trailStartCR = pieceClipRelRange.end - trailOverlap
                if trimmed.end > trailStartCR {
                    let cut = CMTimeMinimum(trimmed.end - trailStartCR, trimmed.duration)
                    trimmed = CMTimeRange(start: trimmed.start,
                                          duration: trimmed.duration - cut)
                }
            }
            guard trimmed.duration > .zero else { continue }

            // Project clip-relative time back to this piece's effective time.
            let effStart = piece.effectiveStart + (trimmed.start - pieceClipRelOffset)
            let effRange = CMTimeRange(start: effStart, duration: trimmed.duration)
            let (from, to) = subRampVolumes(
                fullRange: er.range,
                fullFrom: er.fromVolume,
                fullTo: er.toVolume,
                subRange: trimmed)
            params.setVolumeRamp(fromStartVolume: from, toEndVolume: to, timeRange: effRange)
        }
    }
}
