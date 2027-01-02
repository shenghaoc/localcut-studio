import Foundation
import CoreGraphics

// MARK: - Scene source reference

/// Identifies which capture source backs a scene layer. The reference is
/// stable across sessions; the physical device binding (e.g. which webcam
/// serial number backs `sourceRef`) lives in app-local settings, NOT in
/// `ProjectDocument`.
public enum SceneSourceRef: Hashable, Codable, Sendable {
    /// References a capture source by its stable UUID (from the capture
    /// header's `CaptureSourceDescriptor.id`).
    case captureSource(UUID)
    /// A still image or title card embedded in the project.
    case still(UUID)
    /// A solid colour layer (useful for backgrounds).
    case colour(hex: String)
}

// MARK: - Scene layer

/// A single visual layer within a scene. Layers are composited bottom-to-top
/// sorted by `zIndex`.
public struct SceneLayer: Hashable, Codable, Sendable, Identifiable {
    public var id: UUID
    public var sourceRef: SceneSourceRef
    /// Normalised transform (origin at centre, coordinates in ±0.5 range
    /// matching the existing `Transform2D` convention).
    public var transform: Transform2D
    /// Whether this layer is visible. Invisible layers are excluded from
    /// compositing but retained in the definition so the user can toggle
    /// them back without re-adding.
    public var visible: Bool
    /// Compositing order: lower values are behind higher values.
    public var zIndex: Int
    /// Per-layer opacity (0…1). Used for fade transitions and manual
    /// adjustment.
    public var opacity: Float

    public init(id: UUID = UUID(),
                sourceRef: SceneSourceRef,
                transform: Transform2D = .identity,
                visible: Bool = true,
                zIndex: Int = 0,
                opacity: Float = 1) {
        self.id = id
        self.sourceRef = sourceRef
        self.transform = transform
        self.visible = visible
        self.zIndex = zIndex
        self.opacity = opacity
    }
}

// MARK: - Scene definition

/// A named arrangement of layers with an optional hotkey for quick switching.
public struct SceneDefinition: Hashable, Codable, Sendable, Identifiable {
    public var id: UUID
    /// Human-readable scene name (e.g. "Full screen", "PiP corner").
    public var name: String
    /// Keyboard hotkey character (e.g. "1", "a"). Nil means no hotkey.
    public var hotkey: String?
    /// The layers that make up this scene, sorted by `zIndex` on use.
    public var layers: [SceneLayer]

    public init(id: UUID = UUID(),
                name: String,
                hotkey: String? = nil,
                layers: [SceneLayer] = []) {
        self.id = id
        self.name = name
        self.hotkey = hotkey
        self.layers = layers
    }
}

// MARK: - Scene document

/// The scene definitions persisted in `ProjectDocument`.
public struct SceneDoc: Hashable, Codable, Sendable {
    public var scenes: [SceneDefinition]

    public init(scenes: [SceneDefinition] = []) {
        self.scenes = scenes
    }
}

// MARK: - Hotkey conflict detection

/// Returns an array of hotkey strings that appear in more than one scene.
/// Empty array means no conflicts.
public func detectHotkeyConflicts(in scenes: [SceneDefinition]) -> [String] {
    var seen: [String: Int] = [:]
    for scene in scenes {
        guard let hotkey = scene.hotkey else { continue }
        seen[hotkey, default: 0] += 1
    }
    return seen.filter { $0.value > 1 }.map(\.key).sorted()
}

// MARK: - Scene resolver

/// Pure function: resolves a scene at a given time by returning the layers
/// sorted by z-index, excluding invisible layers. Does NOT access devices,
/// settings, UI, or capture sessions.
///
/// - Parameters:
///   - scenes: The full scene list.
///   - sceneId: The scene to resolve.
/// - Returns: Layers sorted by `zIndex`, invisible layers excluded. Returns
///   an empty array if the scene ID is not found.
public func resolveSceneAt(scenes: [SceneDefinition],
                           sceneId: UUID) -> [SceneLayer] {
    guard let scene = scenes.first(where: { $0.id == sceneId }) else {
        return []
    }
    return scene.layers
        .filter { $0.visible }
        .sorted { $0.zIndex < $1.zIndex }
}

/// Resolves the first scene in the list (used as the default when no scene
/// has been selected yet). Returns nil if the list is empty.
public func resolveDefaultScene(scenes: [SceneDefinition]) -> SceneDefinition? {
    scenes.first
}
