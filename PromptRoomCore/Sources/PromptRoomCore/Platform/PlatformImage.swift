import CoreGraphics
import CoreImage
import Foundation
import ImageIO
import UniformTypeIdentifiers

#if canImport(AppKit)
import AppKit
public typealias PlatformImage = NSImage
#elseif canImport(UIKit)
import UIKit
public typealias PlatformImage = UIImage
#endif

public extension CGImage {
    /// Converts a `CGImage` into the native platform display image (`NSImage` on macOS, `UIImage` on iOS).
    var platformImage: PlatformImage {
        #if canImport(AppKit)
        return NSImage(cgImage: self, size: NSSize(width: width, height: height))
        #elseif canImport(UIKit)
        return UIImage(cgImage: self)
        #endif
    }
}

/// Cross-platform `ImageIO` encoder for exporting full-resolution `CGImage` / `CIImage` outputs as JPEG, HEIC, or PNG.
public enum ImageExportEncoder {
    private static let exportContext = CIContext(options: [
        .workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB) as Any,
        .cacheIntermediates: false
    ])

    /// Renders a `CIImage` to an integral full-resolution `CGImage` in sRGB.
    public static func renderFullResCGImage(from ciImage: CIImage) -> CGImage? {
        let ext = ciImage.extent.integral
        guard !ext.isEmpty, ext.width > 0, ext.height > 0 else { return nil }
        return exportContext.createCGImage(ciImage, from: ext)
    }

    /// Encodes a `CGImage` into JPEG, HEIC, or PNG bytes with bounded compression quality (`0.3...1.0`).
    public static func encode(
        _ cgImage: CGImage,
        format: ImageExportFormat,
        quality: Double = 0.92
    ) -> Data? {
        let utType: UTType = switch format {
        case .jpeg: .jpeg
        case .heic: .heic
        case .png: .png
        }

        let mutable = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            mutable as CFMutableData,
            utType.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }

        var options: [CFString: Any] = [:]
        if format.supportsQuality {
            options[kCGImageDestinationLossyCompressionQuality] = max(0.3, min(1.0, quality))
        }
        CGImageDestinationAddImage(dest, cgImage, options as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return mutable as Data
    }

    /// Convenience helper combining full-res `CIImage` rendering and format encoding.
    public static func encode(
        _ ciImage: CIImage,
        format: ImageExportFormat,
        quality: Double = 0.92
    ) -> Data? {
        guard let cgImage = renderFullResCGImage(from: ciImage) else { return nil }
        return encode(cgImage, format: format, quality: quality)
    }
}
