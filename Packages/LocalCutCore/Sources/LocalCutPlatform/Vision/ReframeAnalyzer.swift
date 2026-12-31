import AVFoundation
import CoreGraphics
import LocalCutCore
import Vision

/// What a Smart Reframe run found in a clip.
public struct ReframeAnalysis: Hashable, Sendable {
    public var samples: [ReframeSample]
    /// The first frame of each new shot, in seconds from the start of the clip.
    public var cuts: [Double]
    public var framesWithFace = 0
    public var framesWithSaliency = 0

    public init(samples: [ReframeSample], cuts: [Double], framesWithFace: Int = 0, framesWithSaliency: Int = 0) {
        self.samples = samples
        self.cuts = cuts
        self.framesWithFace = framesWithFace
        self.framesWithSaliency = framesWithSaliency
    }
}

public enum ReframeError: LocalizedError {
    case noFrames, noSubject, onlyFaces

    public var errorDescription: String? {
        switch self {
        case .noFrames: "The clip has no readable video frames."
        case .noSubject: "No face or other subject was found."
        case .onlyFaces: "This Mac can only follow faces, and a part of the clip has none."
        }
    }
}

/// Looks for the subject in a few frames per second of a clip.
public struct ReframeAnalyzer: Sendable {
    public typealias Detector = @Sendable (CGImage) async throws -> [DetectedSubject]

    private let detect: Detector
    private let cutDetector = ShotBoundaryDetector()

    public init(detect: @escaping Detector = ReframeAnalyzer.detectSubjects) {
        self.detect = detect
    }

    @concurrent
    public func analyze(_ asset: AVAsset, range: CMTimeRange, sampleRate: Double,
                        progress: @Sendable (Double) -> Void) async throws -> ReframeAnalysis {
        // The generator turns and scales the frames. Vision and the colour
        // comparison don't need more than this.
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 640, height: 640)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero

        let duration = range.duration.seconds
        let count = max(1, Int((duration * sampleRate).rounded(.up)))
        let times = (0..<count).map {
            range.start + CMTime(seconds: Double($0) / sampleRate, preferredTimescale: 60_000)
        }
        var frameDuration = 1.0 / 30
        if let track = try await asset.loadTracks(withMediaType: .video).first,
           case let rate = try await track.load(.nominalFrameRate), rate > 0 {
            frameDuration = 1 / Double(rate)
        }

        var analysis = ReframeAnalysis(samples: [], cuts: [])
        var tracker = SubjectTracker()
        var previous: (seconds: Double, colours: ShotBoundaryDetector.Histogram)?
        for await result in generator.images(for: times) {
            try Task.checkCancellation()
            // A time without a frame, such as one after the last, is left out.
            guard case .success(let requested, let image, _) = result else { continue }
            let seconds = (requested - range.start).seconds
            let colours = Self.colours(of: image)
            if let previous, cutDetector.isCut(from: previous.colours, to: colours),
               let cut = try await firstFrame(after: previous, before: (seconds, colours), start: range.start,
                                              frameDuration: frameDuration, generator: generator) {
                analysis.cuts.append(cut)
                tracker = SubjectTracker()
            }
            previous = (seconds, colours)

            let subjects = try await detect(image)
            if subjects.contains(where: \.isFace) {
                analysis.framesWithFace += 1
            } else if !subjects.isEmpty {
                analysis.framesWithSaliency += 1
            }
            analysis.samples.append(ReframeSample(seconds: seconds, centre: tracker.update(subjects, at: seconds)))
            progress(Double(analysis.samples.count) / Double(count))
        }
        try Task.checkCancellation()
        guard !analysis.samples.isEmpty else { throw ReframeError.noFrames }
        guard analysis.samples.contains(where: { $0.centre != nil }) else { throw ReframeError.noSubject }
        return analysis
    }

    /// Halves the time between two samples until it finds the new shot's first
    /// frame. Returns nil if the colours changed gradually, which is not a cut.
    private func firstFrame(after before: (seconds: Double, colours: ShotBoundaryDetector.Histogram),
                            before after: (seconds: Double, colours: ShotBoundaryDetector.Histogram),
                            start: CMTime, frameDuration: Double,
                            generator: AVAssetImageGenerator) async throws -> Double? {
        var (low, high) = (before, after)
        while high.seconds - low.seconds > frameDuration * 1.5 {
            try Task.checkCancellation()
            let time = CMTime(seconds: (low.seconds + high.seconds) / 2, preferredTimescale: 60_000)
            let (image, actual) = try await generator.image(at: start + time)
            let middle = (seconds: (actual - start).seconds, colours: Self.colours(of: image))
            // The frame at this time can start earlier than asked for.
            guard middle.seconds > low.seconds, middle.seconds < high.seconds else { break }
            if low.colours.distance(to: middle.colours) < middle.colours.distance(to: high.colours) {
                low = middle
            } else {
                high = middle
            }
        }
        return cutDetector.isCut(from: low.colours, to: high.colours) ? high.seconds : nil
    }

    private static func colours(of image: CGImage) -> ShotBoundaryDetector.Histogram {
        let side = 64
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(
            data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
            space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return .init(rgbx: []) }
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard let data = context.data else { return .init(rgbx: []) }
        return .init(rgbx: [UInt8](UnsafeRawBufferPointer(start: data, count: side * side * 4)))
    }

    /// Faces, or the most noticeable things in a frame without faces.
    @Sendable
    public static func detectSubjects(in image: CGImage) async throws -> [DetectedSubject] {
        let faces = try await DetectFaceRectanglesRequest().perform(on: image)
        if !faces.isEmpty {
            return faces.map { subject($0.boundingBox, confidence: $0.confidence, isFace: true) }
        }
        let saliency: SaliencyImageObservation
        do {
            saliency = try await GenerateAttentionBasedSaliencyImageRequest().perform(on: image)
        } catch {
            try Task.checkCancellation()
            // This request needs the Neural Engine, which a virtual machine lacks.
            throw ReframeError.onlyFaces
        }
        return saliency.salientObjects.map { subject($0.boundingBox, confidence: $0.confidence, isFace: false) }
    }

    /// Vision counts up from the bottom.
    private static func subject(_ box: NormalizedRect, confidence: Float, isFace: Bool) -> DetectedSubject {
        DetectedSubject(box: box.verticallyFlipped().cgRect, confidence: confidence, isFace: isFace)
    }
}
