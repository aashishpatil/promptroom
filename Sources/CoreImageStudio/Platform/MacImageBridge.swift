import AppKit
import CoreImage
import Foundation
import PromptRoomCore

extension CoreImageProcessor.RenderResult {
    /// macOS AppKit display bridge for `PromptRoomCore`'s platform-neutral `cgImage`.
    var nsImage: NSImage? {
        cgImage?.platformImage
    }
}

extension CoreImageProcessor {
    /// macOS convenience wrapper around `renderCGImage(from:)`.
    func renderNSImage(from ciImage: CIImage) -> NSImage? {
        renderCGImage(from: ciImage)?.platformImage
    }

    /// macOS convenience wrapper around `renderMaskOverlayCGImage(...)`.
    func renderMaskOverlayImage(
        for target: String,
        over displayImage: CIImage,
        maskSourceID: UUID? = nil,
        maskSourceImage: CIImage? = nil,
        cropRect: NormalizedRect? = nil,
        customMask: CustomMaskRegion? = nil,
        depthMask: DepthRangeMask? = nil,
        objectMask: ObjectLayerMask? = nil,
        showDepthHeatmap: Bool = false
    ) -> NSImage? {
        renderMaskOverlayCGImage(
            for: target,
            over: displayImage,
            maskSourceID: maskSourceID,
            maskSourceImage: maskSourceImage,
            cropRect: cropRect,
            customMask: customMask,
            depthMask: depthMask,
            objectMask: objectMask,
            showDepthHeatmap: showDepthHeatmap
        )?.platformImage
    }
}
