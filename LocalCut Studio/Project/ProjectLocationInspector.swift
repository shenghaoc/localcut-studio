import Foundation
import LocalCutCore

/// How a LocalCut project is stored on the local filesystem.
///
/// Stored inside `ProjectSessionLocation` after a successful open or Save As so
/// later Save routing never re-sniffs the path with loose heuristics.
nonisolated enum ProjectStorageKind: Equatable, Sendable {
    /// A single regular file with the `.lcstudio` extension.
    case singleFile
    /// A directory package (canonical `.lcbundle` or a validated extensionless
    /// LocalCut bundle directory).
    case bundle
}

/// A document session is either unsaved or has one inseparable URL/storage
/// pairing. Modeling the pair as one value prevents Save and queued-export
/// routing from observing a URL without its representation (or vice versa).
nonisolated enum ProjectSessionLocation: Equatable, Sendable {
    case unsaved
    case saved(url: URL, storageKind: ProjectStorageKind)

    var url: URL? {
        guard case .saved(let url, _) = self else { return nil }
        return url
    }

    var storageKind: ProjectStorageKind? {
        guard case .saved(_, let storageKind) = self else { return nil }
        return storageKind
    }
}

/// Result of classifying a user-selected local filesystem URL as a LocalCut
/// project location. Produced by `ProjectLocationInspector` and consumed by
/// Open and Open Recent after their cheap panel/menu candidate checks.
nonisolated struct ProjectOpenDescriptor: Equatable, Sendable {
    /// Local filesystem URL selected by the user (file or directory package).
    let url: URL
    let storageKind: ProjectStorageKind
}

/// Tells the two storage kinds apart by what is on disk: a `.lcstudio` project
/// is a file, a bundle is a directory with a `project.json`. The project itself
/// is decoded by Open, which reports one that it cannot read.
nonisolated enum ProjectLocationInspector {
    /// Classifies `url` as a LocalCut project location, or returns `nil` when
    /// the path has the wrong shape or its metadata isn't a JSON object.
    static func inspect(_ url: URL) -> ProjectOpenDescriptor? {
        var isDirectory = ObjCBool(false)
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            return nil
        }

        if isDirectory.boolValue {
            let projectJSON = url.appendingPathComponent(ProjectBundleLayout.projectJSON)
            guard looksLikeProjectMetadata(at: projectJSON) else { return nil }
            return ProjectOpenDescriptor(url: url, storageKind: .bundle)
        }
        // A regular file with an `.lcbundle` suffix is not a package.
        guard url.pathExtension.lowercased() == ProjectDocument.fileExtension,
              looksLikeProjectMetadata(at: url) else {
            return nil
        }
        return ProjectOpenDescriptor(url: url, storageKind: .singleFile)
    }

    /// Identifies a URL that can be displayed in Open Recent without touching
    /// the filesystem. The recent-document controller is populated only after
    /// a successful Open or Save, and `DocumentController.open` revalidates a
    /// selected candidate before loading it. Extensionless URLs are retained
    /// for validated synced bundle projects.
    static func isRecentProjectCandidate(_ url: URL) -> Bool {
        switch url.pathExtension.lowercased() {
        case ProjectDocument.fileExtension, ProjectBundleLayout.fileExtension, "":
            true
        default:
            false
        }
    }

    /// Storage kind implied by a Save As destination filename extension.
    /// Does not inspect disk contents. Content-type selection in the save
    /// panel is reflected in the returned URL's extension via the panel
    /// type delegate.
    static func storageKindForSaveDestination(url: URL) -> ProjectStorageKind? {
        switch url.pathExtension.lowercased() {
        case ProjectBundleLayout.fileExtension:
            return .bundle
        case ProjectDocument.fileExtension:
            return .singleFile
        default:
            return nil
        }
    }

    // MARK: - Private

    /// Whether `url` is a regular file whose first visible byte opens a JSON
    /// object. That turns away a renamed movie without reading it. Size says
    /// nothing: a long project is large, and whatever Save writes must open.
    /// Nothing but white space says nothing either; the decoder decides then.
    private static func looksLikeProjectMetadata(at url: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey]),
              values.isRegularFile == true,
              let handle = try? FileHandle(forReadingFrom: url) else {
            return false
        }
        defer { try? handle.close() }
        guard let prefix = try? handle.read(upToCount: 4096), !prefix.isEmpty else { return false }
        let whitespace: Set<UInt8> = [0x20, 0x09, 0x0A, 0x0D]
        guard let visible = prefix.first(where: { !whitespace.contains($0) }) else { return true }
        return visible == UInt8(ascii: "{")
    }
}
