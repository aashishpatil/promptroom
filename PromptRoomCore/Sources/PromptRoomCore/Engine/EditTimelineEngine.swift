import CoreGraphics
import CoreImage
import Foundation

/// Pure cross-platform timeline evaluation and proxy image utilities shared between macOS and iOS apps.
public enum EditTimelineEngine {
    /// Immutable render specification for a single evaluated timeline segment.
    public struct Segment: @unchecked Sendable {
        public let baseImage: CIImage
        public let maskSourceID: UUID
        public let maskSourceImage: CIImage
        public let cropRect: NormalizedRect?
        public let steps: [FilterStep]

        public init(
            baseImage: CIImage,
            maskSourceID: UUID,
            maskSourceImage: CIImage,
            cropRect: NormalizedRect?,
            steps: [FilterStep]
        ) {
            self.baseImage = baseImage
            self.maskSourceID = maskSourceID
            self.maskSourceImage = maskSourceImage
            self.cropRect = cropRect
            self.steps = steps
        }
    }

    /// Downscales a `CIImage` proportionally so its longest edge is at most `maxDimension` for 60–120Hz interactive scrubbing.
    public static func makeProxyCIImage(from image: CIImage, maxDimension: CGFloat = 1280) -> CIImage {
        let ext = image.extent
        guard !ext.isEmpty, ext.width.isFinite, ext.height.isFinite else { return image }
        let maxSide = max(ext.width, ext.height)
        guard maxSide > maxDimension else { return image }
        let scale = maxDimension / maxSide
        return image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
    }

    /// Evaluates a compiled timeline segment through `CoreImageProcessor` and returns `(CIImage, CGImage?)`.
    public static func evaluate(
        segments: [Segment],
        fallbackBase: CIImage,
        processor: CoreImageProcessor = .shared
    ) async throws -> (image: CIImage, cgImage: CGImage?) {
        guard let seg = segments.first else {
            let cg = await processor.renderCGImage(from: fallbackBase)
            return (fallbackBase, cg)
        }

        if seg.steps.isEmpty {
            let cg = await processor.renderCGImage(from: seg.baseImage)
            return (seg.baseImage, cg)
        }

        let result = try await processor.applyAndRender(
            steps: seg.steps,
            to: seg.baseImage,
            maskSourceID: seg.maskSourceID,
            maskSourceImage: seg.maskSourceImage,
            cropRect: seg.cropRect
        )
        return (result.image, result.cgImage)
    }
}
