import Foundation
import AVFoundation
import CoreGraphics
import Observation
import LocalCutCore
import LocalCutPlatform

/// The open project, the selection and the view state of one editor window.
///
/// Work with state of its own, such as recording or beat analysis, lives in the
/// owners listed below. A property is `@ObservationIgnored` when no view reads it.
@Observable
@MainActor
final class EditorModel {

    let project = Project()

    /// Runtime audio master bus (P16). Owns the live + offline `AVAudioEngine`
    /// graphs and the peak/RMS meter snapshot; persistent parameters live on
    /// `project`. Created here so the inspector can bind to a stable instance
    /// for the editor's lifetime; live graph startup stays lazy so opening a
    /// project does not start audio hardware until metering or cleanup needs it.
    let audioBus = AudioMasterBus()

    /// Shared encoder budget for all hardware encoder consumers
    /// (export, capture, Program Mode). Created once per editor lifetime.
    let encoderBudget = EncoderBudget(
        maxConcurrent: Capabilities.current.maxVideoEncodeSessions)

    /// The active Program Mode session. It belongs to the model, not to a
    /// panel, so it keeps running while the user works in another tab.
    var programSession: ProgramSession? {
        didSet {
            // A live stream needs a Program session, so this covers it too.
            keepAwake = programSession == nil ? nil : KeepAwake(
                "Recording a live program", includesDisplay: programPanel.recordsScreen)
        }
    }
    @ObservationIgnored private(set) var keepAwake: KeepAwake?

    /// State behind the Program and Publish panels. Kept here because a panel
    /// view is destroyed whenever another tab is selected.
    let programPanel = ProgramPanelState()
    let publishPanel = PublishPanelState()

    // Each owner keeps its own state and reaches the project through the editor.
    // An owner's async method holds the editor until it returns, because only
    // the editor keeps the owner's `unowned` reference valid.
    @ObservationIgnored private(set) lazy var document = DocumentController(editor: self)
    @ObservationIgnored private(set) lazy var history = EditHistory(editor: self)
    @ObservationIgnored private(set) lazy var preview = PreviewPlayer(editor: self)
    @ObservationIgnored private(set) lazy var timeline = TimelineEditor(editor: self)
    @ObservationIgnored private(set) lazy var effects = ClipEffects(editor: self)
    @ObservationIgnored private(set) lazy var recorder = Recorder(editor: self)
    @ObservationIgnored private(set) lazy var take = RecordedTake(editor: self)
    @ObservationIgnored private(set) lazy var replay = ReplayBuffer(editor: self)
    @ObservationIgnored private(set) lazy var publishing = Publishing(editor: self)
    @ObservationIgnored private(set) lazy var audio = AudioEditing(editor: self)
    @ObservationIgnored private(set) lazy var beats = BeatTools(editor: self)
    @ObservationIgnored private(set) lazy var silence = SilenceRemoval(editor: self)
    @ObservationIgnored private(set) lazy var autoCaptions = AutoCaptions(editor: self)
    @ObservationIgnored private(set) lazy var languageTools = LanguageTools(editor: self)
    @ObservationIgnored private(set) lazy var reframe = SmartReframe(editor: self)

    // Selection
    var selectedClipID: Clip.ID?
    var selectedMediaID: MediaItem.ID?
    /// The trailing clip of the selected transition.
    var selectedTransitionClipID: Clip.ID?
    /// The marker currently highlighted on the timeline ruler / inspector.
    /// `Delete` only removes a marker when this is set, so the existing
    /// clip / transition delete shortcut keeps working unchanged.
    var selectedMarkerID: TimelineMarker.ID?
    var selectedOverlayID: OverlayClip.ID?
    var selectedCalloutID: CalloutClip.ID?
    /// Phase 43 auto-zoom proposals from the event log.
    var autoZoomProposals: [ZoomPanProposal] = []

    /// Whether newly imported media should be copied into `.lcbundle` saves.
    /// Shared between the Media Bin toggle and the File ▸ Import… menu command
    /// so the user's preference is respected from either entry point.
    var copyImportsIntoBundle: Bool = true

    // Scopes panel (colour-management feature) — session-only UI flag, not persisted.
    var showScopes: Bool = false
    var showSafeZones: Bool = false
    var selectedSafeZoneProfileID: String = SafeZoneLibrary.defaultProfileID

    // Status / export
    var statusMessage = "Import media to begin."

    /// Builds a user-visible failure message while keeping an underlying error
    /// and its recovery suggestion as separate sentences. Localized error
    /// descriptions are inconsistent about trailing punctuation, so callers
    /// should use this instead of interpolating an unconditional period.
    nonisolated static func failureStatusMessage(summary: String,
                                                  detail: String,
                                                  recoverySuggestion: String? = nil) -> String {
        let summary = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        let detail = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        var message = detail.isEmpty ? summary : "\(summary): \(detail)"

        guard let recoverySuggestion else { return message }
        let recovery = recoverySuggestion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !recovery.isEmpty else { return message }
        if let finalCharacter = message.last,
           !".!?…".contains(finalCharacter) {
            message.append(".")
        }
        message += " \(recovery)"
        return message
    }

    /// Serial render queue, owned for the lifetime of the editor. Loaded once
    /// during init so a queue saved by the previous session resumes cleanly.
    /// Replaces the legacy `isExporting` / `exportProgress` fields — progress
    /// now lives on `renderQueue.totalProgress` and the per-job rows.
    let renderQueue: RenderQueue

    // Diagnostics
    /// Drives whether the diagnostics overlay is on screen and whether the
    /// `DiagnosticsAgent`'s 1 Hz timer is sampling. Hidden by default so a
    /// long-running export doesn't pay the probe cost.
    var isDiagnosticsVisible = false {
        didSet { syncDiagnosticsLifecycle() }
    }
    @ObservationIgnored private(set) lazy var diagnostics: DiagnosticsAgent = {
        let project = project
        let player = preview.player
        return DiagnosticsAgent(
            frameDuration: { 1.0 / max(1, project.frameRate) },
            droppedFramesProvider: {
                let log = player.currentItem?.accessLog()
                return log?.events.last?.numberOfDroppedVideoFrames ?? 0
            })
    }()

    init() {
        // Initialise the render queue first — it's the one `let` without an
        // inline default, so it must be set before any other access on self.
        self.renderQueue = RenderQueue()
        renderQueue.encoderBudget = encoderBudget
        let audioBus = self.audioBus
        renderQueue.setOfflineMeterSink(
            audioBus.offlineMeterSnapshotPublisher,
            activity: { active in
                audioBus.setOfflineMeteringActive(active)
            })

        renderQueue.onStatusMessage = { [weak self] in self?.statusMessage = $0 }

        // Restore any jobs persisted from the previous session and resume the
        // runner (running jobs are rewound to queued; stale bookmarks flip to
        // failed — see RenderQueue.reconcile).
        renderQueue.load()
    }

    /// Starts or stops the diagnostics agent to match the panel's visibility.
    private func syncDiagnosticsLifecycle() {
        if isDiagnosticsVisible { diagnostics.start() } else { diagnostics.stop() }
    }

    // MARK: - Rebuilding

    /// Starts a preview rebuild, cancelling any rebuild already in flight so the
    /// most recent project state is the one that reaches the player.
    ///
    /// Every clip-geometry change (trim, move, split, delete, cut/align, undo,
    /// redo, persistence reload) funnels through here, so this is also the
    /// single chokepoint that drops the projected-beat memo when the timeline
    /// layout the beats project through changes.
    func scheduleRebuild() {
        timeline.rebuildIndex()
        beats.invalidateProjection()
        preview.scheduleRebuild()
    }

    /// Rebuilds the preview composition from the current project state, keeping
    /// the playhead where it was and resuming playback if still active.
    func rebuild() async {
        timeline.rebuildIndex()
        await preview.rebuild()
    }
}
