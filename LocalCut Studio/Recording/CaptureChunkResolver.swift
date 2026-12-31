import Foundation
import LocalCutCore
import LocalCutPlatform

nonisolated struct CaptureLandingChunk: Equatable, Sendable {
    var url: URL
    var ended: CaptureSourceEndedRecord?
    var chunkIndex: Int
}

nonisolated enum CaptureChunkResolver {
    static func chunks(for source: CaptureRecoveredSource,
                       result: CaptureSessionResult,
                       fileExists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }) -> [CaptureLandingChunk] {
        let endedRecords = result.manifest.endedRecordsBySourceID[source.id] ?? []
        var chunks = endedRecords.compactMap { ended -> CaptureLandingChunk? in
            let chunkIndex = resumeCount(beforeOrAt: ended.atUs, in: result.manifest)
            let url = chunkURL(
                directoryURL: result.directoryURL,
                baseRelativePath: source.descriptor.relativePath,
                chunkIndex: chunkIndex)
            guard fileExists(url) else { return nil }
            return CaptureLandingChunk(url: url, ended: ended, chunkIndex: chunkIndex)
        }

        if chunks.isEmpty {
            let baseURL = chunkURL(
                directoryURL: result.directoryURL,
                baseRelativePath: source.descriptor.relativePath,
                chunkIndex: 0)
            if fileExists(baseURL) {
                chunks.append(CaptureLandingChunk(url: baseURL, ended: nil, chunkIndex: 0))
            }
        }

        if !result.manifest.isFinalized {
            let openChunkIndex = resumeCount(in: result.manifest)
            let openURL = chunkURL(
                directoryURL: result.directoryURL,
                baseRelativePath: source.descriptor.relativePath,
                chunkIndex: openChunkIndex)
            if fileExists(openURL), !chunks.contains(where: { $0.url == openURL }) {
                chunks.append(CaptureLandingChunk(url: openURL, ended: nil, chunkIndex: openChunkIndex))
            }
        }

        return chunks.sorted { $0.chunkIndex < $1.chunkIndex }
    }

    static func chunkURL(directoryURL: URL, baseRelativePath: String, chunkIndex: Int) -> URL {
        let baseURL = URL(filePath: baseRelativePath)
        let ext = baseURL.pathExtension
        let stem = baseURL.deletingPathExtension().lastPathComponent
        let filename = chunkIndex == 0 ? "\(stem).\(ext)" : "\(stem)-\(chunkIndex).\(ext)"
        return directoryURL.appendingPathComponent(filename)
    }

    private static func resumeCount(in manifest: CaptureManifest) -> Int {
        manifest.records.reduce(0) { count, record in
            if case .resume = record { return count + 1 }
            return count
        }
    }

    private static func resumeCount(beforeOrAt atUs: Int64, in manifest: CaptureManifest) -> Int {
        manifest.records.reduce(0) { count, record in
            if case .resume(let resume) = record, resume.atUs <= atUs {
                return count + 1
            }
            return count
        }
    }
}
