import CoreMedia

extension CaptionTrack {
    /// A new track with the same timing. Its text goes next to the original's, so
    /// both can be on screen.
    ///
    /// - Parameter texts: One text for each line, in order.
    public func translated(to texts: [String], name: String) -> CaptionTrack {
        let lines = zip(lines, texts).map { line, text in
            // The word times belong to the original words.
            CaptionLine(range: line.range, text: text, style: line.style.map(Self.movedAside),
                        styleKeyframes: line.styleKeyframes)
        }
        let track = CaptionTrack(name: name, lines: lines)
        track.defaultStyle = Self.movedAside(defaultStyle)
        track.isMuted = isMuted
        return track
    }

    /// One line of text further from the edge of the canvas.
    private static func movedAside(_ style: CaptionStyle) -> CaptionStyle {
        var style = style
        if style.anchor == .middle {
            style.anchor = .bottom
        } else {
            style.verticalInset += style.fontSize * 1.3 + 2 * style.pill.paddingY
        }
        style.clamp()
        return style
    }
}
