import Foundation

// MARK: - Cache

/// Binary, versioned, SHA-keyed cache for `BeatAnalysis` blobs. The header is a
/// 4-byte magic (`LCBT`) + little-endian `UInt32` version followed by the JSON
/// payload, so a format change can reject stale blobs by bumping `version`.
public enum BeatAnalysisCache: Sendable {
    private static let magic = Data([0x4C, 0x43, 0x42, 0x54]) // "LCBT"
    // Bump when the detector changes, so its old results are analysed again.
    private static let version: UInt32 = 3
    public static let fileExtension = "beat"

    public static func fileName(for key: String) -> String {
        "\(key).\(fileExtension)"
    }

    public static func url(for key: String, in directory: URL) -> URL {
        directory.appendingPathComponent(fileName(for: key))
    }

    /// Reads a cached beat analysis from disk. Returns nil for cache misses,
    /// corrupt files, version mismatches, or decode failures. All failure modes
    /// are treated as cache misses so the caller re-analyses and overwrites.
    public static func read(key: String, in directory: URL) throws -> BeatAnalysis? {
        let fileURL = url(for: key, in: directory)
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
        let data = try Data(contentsOf: fileURL)
        return try? decode(data)
    }

    public static func write(_ analysis: BeatAnalysis, key: String, in directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let data = try encode(analysis)
        try data.write(to: url(for: key, in: directory), options: .atomic)
    }

    public static func encode(_ analysis: BeatAnalysis) throws -> Data {
        var data = Data()
        data.append(magic)
        appendUInt32(version, to: &data)
        let payload = try JSONEncoder().encode(analysis)
        data.append(payload)
        return data
    }

    public static func decode(_ data: Data) throws -> BeatAnalysis? {
        guard data.count >= magic.count + MemoryLayout<UInt32>.size,
              data.prefix(magic.count) == magic else { return nil }
        let encodedVersion = readUInt32(from: data, offset: magic.count)
        guard encodedVersion == version else { return nil }
        let payloadStart = magic.count + MemoryLayout<UInt32>.size
        let payload = data[payloadStart..<data.count]
        return try JSONDecoder().decode(BeatAnalysis.self, from: payload)
    }

    private static func appendUInt32(_ value: UInt32, to data: inout Data) {
        for shift in stride(from: 0, to: 32, by: 8) {
            data.append(UInt8(truncatingIfNeeded: value >> shift))
        }
    }

    private static func readUInt32(from data: Data, offset: Int) -> UInt32 {
        let start = data.startIndex + offset
        return data[start..<start + 4].reversed().reduce(0) { $0 << 8 | UInt32($1) }
    }
}
