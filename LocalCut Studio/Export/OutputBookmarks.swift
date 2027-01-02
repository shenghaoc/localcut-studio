import Foundation

nonisolated struct BookmarkResolution: Equatable, Sendable {
    let url: URL
    let refreshedBookmark: Data?
}

extension RenderQueue {
    nonisolated static func resolveSecurityScopedBookmark(_ bookmark: Data) -> BookmarkResolution? {
        guard !bookmark.isEmpty else { return nil }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: bookmark,
                                 options: [.withSecurityScope],
                                 relativeTo: nil,
                                 bookmarkDataIsStale: &stale) else { return nil }
        let refreshed = stale ? securityScopedBookmark(for: url) : nil
        return BookmarkResolution(url: url, refreshedBookmark: refreshed)
    }

    struct PreparedOutputBookmark {
        let data: Data
        let placeholderURL: URL?

        nonisolated func discardPlaceholder() {
            guard let placeholderURL else { return }
            try? FileManager.default.removeItem(at: placeholderURL)
        }
    }

    nonisolated static func prepareOutputBookmark(for outputURL: URL) -> PreparedOutputBookmark? {
        let didStartOutput = outputURL.startAccessingSecurityScopedResource()
        defer { if didStartOutput { outputURL.stopAccessingSecurityScopedResource() } }

        if let bookmark = rawSecurityScopedBookmark(for: outputURL) {
            return PreparedOutputBookmark(data: bookmark, placeholderURL: nil)
        }

        // A Save-panel URL can be authorized before it exists on disk. Create
        // an exclusive zero-byte reservation so Foundation can encode a file
        // bookmark; the queue replaces it when encoding begins. The caller
        // removes the reservation if enqueueing is rejected.
        let createdPlaceholder: Bool
        do {
            try Data().write(to: outputURL, options: .withoutOverwriting)
            createdPlaceholder = true
        } catch {
            createdPlaceholder = false
        }
        if let bookmark = rawSecurityScopedBookmark(for: outputURL) {
            return PreparedOutputBookmark(
                data: bookmark,
                placeholderURL: createdPlaceholder ? outputURL : nil)
        }
        if createdPlaceholder {
            try? FileManager.default.removeItem(at: outputURL)
        }

        // Fall back to the directory, for a caller that has access to it.
        guard let bookmark = securityScopedBookmark(for: outputURL.deletingLastPathComponent()) else {
            return nil
        }
        return PreparedOutputBookmark(data: bookmark, placeholderURL: nil)
    }

    nonisolated static func outputBookmark(
        for outputURL: URL,
        bookmarkData: (URL) -> Data?
    ) -> Data? {
        // NSSavePanel grants the sandbox extension for the selected output
        // file, not for its parent directory. Bookmark that exact URL first
        // so a freshly selected destination can be queued in a sandboxed app.
        // `outputDestinationURL` accepts file and directory bookmarks.
        if let bookmark = bookmarkData(outputURL) {
            return bookmark
        }

        // Fall back to the directory, for a caller that has access to it.
        return bookmarkData(outputURL.deletingLastPathComponent())
    }

    private nonisolated static func securityScopedBookmark(for url: URL) -> Data? {
        let didStart = url.startAccessingSecurityScopedResource()
        defer { if didStart { url.stopAccessingSecurityScopedResource() } }
        return rawSecurityScopedBookmark(for: url)
    }

    nonisolated static func rawSecurityScopedBookmark(for url: URL) -> Data? {
        try? url.bookmarkData(options: .withSecurityScope,
                              includingResourceValuesForKeys: nil,
                              relativeTo: nil)
    }

    nonisolated static func outputDestinationURL(
        resolvedURL: URL,
        displayName: String
    ) -> URL {
        guard resolvedURL.hasDirectoryPath else { return resolvedURL }
        return resolvedURL.appendingPathComponent(displayName, isDirectory: false)
    }
}
