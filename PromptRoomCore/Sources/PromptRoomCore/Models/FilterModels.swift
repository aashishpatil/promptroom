import CoreGraphics
import Foundation

/// Represents a scalar parameter value (`Double`, `Int`, `Bool`, or `String` enum) returned by the fine-tuned Gemma 4 model.
public enum ScalarValue: Codable, Equatable, Sendable {
    case number(Double)
    case boolean(Bool)
    case string(String)

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let boolVal = try? container.decode(Bool.self) {
            self = .boolean(boolVal)
        } else if let doubleVal = try? container.decode(Double.self) {
            self = .number(doubleVal)
        } else if let strVal = try? container.decode(String.self) {
            self = .string(strVal)
        } else {
            throw DecodingError.typeMismatch(
                ScalarValue.self,
                DecodingError.Context(
                    codingPath: decoder.codingPath,
                    debugDescription: "Expected numeric, boolean, or string scalar value"
                )
            )
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .number(let d):
            try container.encode(d)
        case .boolean(let b):
            try container.encode(b)
        case .string(let s):
            try container.encode(s)
        }
    }

    public var doubleValue: Double? {
        switch self {
        case .number(let d): return d
        case .boolean, .string: return nil
        }
    }

    public var boolValue: Bool? {
        switch self {
        case .boolean(let b): return b
        case .number, .string: return nil
        }
    }

    public var stringValue: String? {
        switch self {
        case .string(let s): return s
        case .number, .boolean: return nil
        }
    }

    public var nsNumber: NSNumber {
        switch self {
        case .number(let d):
            return NSNumber(value: d)
        case .boolean(let b):
            return NSNumber(value: b)
        case .string:
            return NSNumber(value: 0)
        }
    }

    public var displayString: String {
        switch self {
        case .number(let d):
            if d.rounded() == d {
                return String(format: "%.0f", d)
            }
            return String(format: "%.2f", d)
        case .boolean(let b):
            return b ? "true" : "false"
        case .string(let s):
            return s
        }
    }
}

// MARK: - Normalized Geometry, Crop & Custom Region Masks

/// Top-left normalized point (`0.0...1.0` in both axes) independent of proxy vs. full-res pixel dimensions.
public struct NormalizedPoint: Codable, Equatable, Hashable, Sendable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    public func clamped() -> NormalizedPoint {
        NormalizedPoint(
            x: min(max(x, 0.0), 1.0),
            y: min(max(y, 0.0), 1.0)
        )
    }
}

/// Top-left normalized rectangle (`0.0...1.0`) for non-destructive cropping and custom shape masks.
public struct NormalizedRect: Codable, Equatable, Hashable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }

    public static let full = NormalizedRect(x: 0.0, y: 0.0, width: 1.0, height: 1.0)

    public var isFull: Bool {
        x <= 0.002 && y <= 0.002 && width >= 0.996 && height >= 0.996
    }

    public var minX: Double { x }
    public var minY: Double { y }
    public var maxX: Double { x + width }
    public var maxY: Double { y + height }
    public var midX: Double { x + width * 0.5 }
    public var midY: Double { y + height * 0.5 }

    public func clamped(minSize: Double = 0.04) -> NormalizedRect {
        let w = min(max(width, minSize), 1.0)
        let h = min(max(height, minSize), 1.0)
        let cx = min(max(x, 0.0), 1.0 - w)
        let cy = min(max(y, 0.0), 1.0 - h)
        return NormalizedRect(x: cx, y: cy, width: w, height: h)
    }

    /// Converts top-left normalized coordinates into bottom-left Core Image pixel coordinates inside `extent`.
    public func toCIImageRect(in extent: CGRect) -> CGRect {
        let clampedRect = clamped(minSize: 0.01)
        let ciX = extent.origin.x + CGFloat(clampedRect.x) * extent.width
        let ciW = CGFloat(clampedRect.width) * extent.width
        let ciH = CGFloat(clampedRect.height) * extent.height
        let ciY = extent.origin.y + CGFloat(1.0 - clampedRect.y - clampedRect.height) * extent.height
        return CGRect(x: ciX, y: ciY, width: max(1, ciW), height: max(1, ciH)).integral.intersection(extent)
    }
}

/// Aspect ratio presets for non-destructive image cropping.
public enum CropAspectPreset: String, CaseIterable, Identifiable, Sendable {
    case free = "Free"
    case original = "Original"
    case square = "1:1"
    case fourThree = "4:3"
    case threeTwo = "3:2"
    case sixteenNine = "16:9"
    case nineSixteen = "9:16"

    public var id: String { rawValue }

    /// Returns target `width / height` ratio in pixel space, or `nil` for unconstrained freeform cropping.
    public func pixelRatio(forImageSize size: CGSize) -> Double? {
        switch self {
        case .free: return nil
        case .original:
            guard size.height > 0 else { return nil }
            return Double(size.width / size.height)
        case .square: return 1.0
        case .fourThree: return 4.0 / 3.0
        case .threeTwo: return 3.0 / 2.0
        case .sixteenNine: return 16.0 / 9.0
        case .nineSixteen: return 9.0 / 16.0
        }
    }

    public func targetAspectRatio(originalImageAspect: Double) -> Double? {
        pixelRatio(forImageSize: CGSize(width: max(0.05, originalImageAspect), height: 1.0))
    }
}

/// Supported user-drawn geometric and freehand custom mask shapes.
public enum CustomMaskShape: String, CaseIterable, Identifiable, Codable, Equatable, Hashable, Sendable {
    case circle = "Circle"
    case oval = "Oval"
    case square = "Square"
    case rectangle = "Rectangle"
    case lasso = "Lasso"

    public var id: String { rawValue }
    public var displayName: String { rawValue }
    public var systemImage: String { symbolName }

    public var symbolName: String {
        switch self {
        case .circle: return "circle"
        case .oval: return "oval"
        case .square: return "square"
        case .rectangle: return "rectangle"
        case .lasso: return "lasso"
        }
    }

    public var shortBadgeLabel: String {
        switch self {
        case .circle: return "CIRCLE"
        case .oval: return "OVAL"
        case .square: return "SQUARE"
        case .rectangle: return "RECT"
        case .lasso: return "LASSO"
        }
    }

    public var isAspectLocked: Bool {
        self == .circle || self == .square
    }

    public var isLasso: Bool {
        self == .lasso
    }
}

/// User-drawn shape or freehand lasso mask stored in normalized `0.0...1.0` image coordinates.
public struct CustomMaskRegion: Codable, Equatable, Hashable, Sendable {
    public var shape: CustomMaskShape
    public var rect: NormalizedRect
    public var lassoPoints: [NormalizedPoint]
    public var feather: Double // 0.0 (crisp edge) ... 1.0 (soft darkroom feather)
    public var isInverted: Bool

    public init(
        shape: CustomMaskShape = .oval,
        rect: NormalizedRect = NormalizedRect(x: 0.25, y: 0.20, width: 0.50, height: 0.60),
        lassoPoints: [NormalizedPoint] = [],
        feather: Double = 0.22,
        isInverted: Bool = false
    ) {
        self.shape = shape
        self.rect = rect
        self.lassoPoints = lassoPoints
        self.feather = min(max(feather, 0.0), 1.0)
        self.isInverted = isInverted
    }

    public var isValid: Bool {
        if shape.isLasso {
            return lassoPoints.count >= 3
        }
        return rect.width >= 0.02 && rect.height >= 0.02
    }

    public var badgeLabel: String {
        isInverted ? "OUTSIDE \(shape.shortBadgeLabel)" : shape.shortBadgeLabel
    }

    /// Creates a centered default shape region respecting image aspect ratio for `Circle` / `Square`.
    public static func defaultRegion(for shape: CustomMaskShape, imageAspect: Double) -> CustomMaskRegion {
        if shape.isLasso {
            return CustomMaskRegion(shape: .lasso, rect: .full, lassoPoints: [], feather: 0.20, isInverted: false)
        }
        let safeAspect = max(0.25, min(4.0, imageAspect))
        if shape.isAspectLocked {
            let h = 0.54
            let w = min(0.84, h / safeAspect)
            let actualH = min(0.84, w * safeAspect)
            return CustomMaskRegion(
                shape: shape,
                rect: NormalizedRect(x: (1.0 - w) * 0.5, y: (1.0 - actualH) * 0.5, width: w, height: actualH),
                lassoPoints: [],
                feather: 0.22,
                isInverted: false
            )
        }
        return CustomMaskRegion(
            shape: shape,
            rect: NormalizedRect(x: 0.24, y: 0.20, width: 0.52, height: 0.60),
            lassoPoints: [],
            feather: 0.22,
            isInverted: false
        )
    }
}

/// Interactive canvas tool mode (normal viewing, non-destructive crop, custom shape mask, NB3 depth layers, or NB3 object layers).
public enum CanvasToolMode: Equatable, Sendable {
    case none
    case crop
    case mask
    case depth
    case objects
}

/// A detected semantic object layer extracted once from Nano Banana 3 segmentation.
public struct DetectedObjectLayer: Identifiable, Codable, Equatable, Hashable, Sendable {
    public let id: String          // e.g. "object:trench_coat"
    public let label: String       // e.g. "Trench Coat"
    public let hexColor: String    // Palette swatch hex, e.g. "#00FF00"
    public let coverageFraction: Double

    public init(id: String, label: String, hexColor: String, coverageFraction: Double) {
        self.id = id
        self.label = label
        self.hexColor = hexColor
        self.coverageFraction = coverageFraction
    }
}

/// Per-step or active reference to a cached Nano Banana 3 object mask.
public struct ObjectLayerMask: Codable, Equatable, Hashable, Sendable {
    public let objectID: String
    public let label: String
    public let hexColor: String
    public var feather: Double
    public var isInverted: Bool

    public init(
        objectID: String,
        label: String,
        hexColor: String = "#4F84E8",
        feather: Double = 0.08,
        isInverted: Bool = false
    ) {
        self.objectID = objectID
        self.label = label
        self.hexColor = hexColor
        self.feather = min(max(feather, 0.0), 1.0)
        self.isInverted = isInverted
    }

    public init(layer: DetectedObjectLayer, feather: Double = 0.08, isInverted: Bool = false) {
        self.init(
            objectID: layer.id,
            label: layer.label,
            hexColor: layer.hexColor,
            feather: feather,
            isInverted: isInverted
        )
    }

    public var isValid: Bool {
        !objectID.isEmpty && !label.isEmpty
    }

    public var badgeLabel: String {
        let upper = label.uppercased()
        return isInverted ? "OUTSIDE \(upper)" : upper
    }

    public var displayLabel: String {
        isInverted ? "Outside \(label)" : label
    }
}

/// Quick preset bands for slicing a Nano Banana 3 depth map (`0.0` = near foreground ... `1.0` = far background).
public enum DepthLayerPreset: String, CaseIterable, Identifiable, Codable, Equatable, Hashable, Sendable {
    case near = "Near"
    case mid = "Mid"
    case far = "Far"
    case custom = "Custom"

    public var id: String { rawValue }
    public var displayName: String { rawValue }

    public var defaultRange: (min: Double, max: Double, feather: Double) {
        switch self {
        case .near:   return (0.00, 0.34, 0.08)
        case .mid:    return (0.30, 0.68, 0.10)
        case .far:    return (0.64, 1.00, 0.10)
        case .custom: return (0.20, 0.55, 0.09)
        }
    }
}

/// Parametric depth-band mask driven by a cached Nano Banana 3 depth map (`0.0` = closest near ... `1.0` = farthest sky).
public struct DepthRangeMask: Codable, Equatable, Hashable, Sendable {
    public var minDepth: Double
    public var maxDepth: Double
    public var feather: Double
    public var isInverted: Bool

    public init(
        minDepth: Double = 0.0,
        maxDepth: Double = 0.34,
        feather: Double = 0.08,
        isInverted: Bool = false
    ) {
        let lo = min(max(minDepth, 0.0), 1.0)
        let hi = min(max(maxDepth, 0.0), 1.0)
        self.minDepth = min(lo, hi)
        self.maxDepth = max(lo, hi)
        self.feather = min(max(feather, 0.01), 0.45)
        self.isInverted = isInverted
    }

    public static let near = DepthRangeMask(minDepth: 0.00, maxDepth: 0.34, feather: 0.08, isInverted: false)
    public static let mid  = DepthRangeMask(minDepth: 0.30, maxDepth: 0.68, feather: 0.10, isInverted: false)
    public static let far  = DepthRangeMask(minDepth: 0.64, maxDepth: 1.00, feather: 0.10, isInverted: false)

    public static func forPreset(_ preset: DepthLayerPreset) -> DepthRangeMask {
        let spec = preset.defaultRange
        return DepthRangeMask(minDepth: spec.min, maxDepth: spec.max, feather: spec.feather, isInverted: false)
    }

    public static func centered(at depth: Double, width: Double = 0.28, feather: Double = 0.08) -> DepthRangeMask {
        let half = max(0.06, width * 0.5)
        let lo = max(0.0, depth - half)
        let hi = min(1.0, depth + half)
        return DepthRangeMask(minDepth: lo, maxDepth: max(hi, min(1.0, lo + 0.08)), feather: feather, isInverted: false)
    }

    public var isValid: Bool {
        (maxDepth - minDepth) >= 0.02
    }

    public var matchedPreset: DepthLayerPreset {
        if !isInverted {
            if abs(minDepth - 0.00) < 0.03 && abs(maxDepth - 0.34) < 0.04 { return .near }
            if abs(minDepth - 0.30) < 0.04 && abs(maxDepth - 0.68) < 0.04 { return .mid }
            if abs(minDepth - 0.64) < 0.04 && abs(maxDepth - 1.00) < 0.03 { return .far }
        }
        return .custom
    }

    public var badgeLabel: String {
        let prefix = isInverted ? "OUTSIDE " : ""
        switch matchedPreset {
        case .near: return "\(prefix)DEPTH:NEAR"
        case .mid:  return "\(prefix)DEPTH:MID"
        case .far:  return "\(prefix)DEPTH:FAR"
        case .custom:
            let loPct = Int((minDepth * 100.0).rounded())
            let hiPct = Int((maxDepth * 100.0).rounded())
            return "\(prefix)DEPTH \(loPct)–\(hiPct)%"
        }
    }

    public var shortPresetLabel: String {
        switch matchedPreset {
        case .near: return isInverted ? "Outside Near" : "Near Layer"
        case .mid:  return isInverted ? "Outside Mid" : "Mid Layer"
        case .far:  return isInverted ? "Outside Far" : "Far Layer"
        case .custom:
            let loPct = Int((minDepth * 100.0).rounded())
            let hiPct = Int((maxDepth * 100.0).rounded())
            return isInverted ? "Outside \(loPct)–\(hiPct)%" : "Depth \(loPct)–\(hiPct)%"
        }
    }
}

/// A single Core Image filter dictionary decoded from the fine-tuned Gemma 4 JSON response.
public struct FilterStep: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public let filterName: String
    public var target: String // "full", "subject", "background", "face", "top", "region", "depth:*", "object:*", or GPU mask target
    public var parameters: [String: ScalarValue]
    public var isEnabled: Bool
    public var customMask: CustomMaskRegion?
    public var depthMask: DepthRangeMask?
    public var objectMask: ObjectLayerMask?

    enum CodingKeys: String, CodingKey {
        case filterName
        case target
        case parameters
        case isEnabled
        case customMask
        case depthMask
        case objectMask
    }

    public init(
        id: UUID = UUID(),
        filterName: String,
        target: String = "full",
        parameters: [String: ScalarValue],
        isEnabled: Bool = true,
        customMask: CustomMaskRegion? = nil,
        depthMask: DepthRangeMask? = nil,
        objectMask: ObjectLayerMask? = nil
    ) {
        self.id = id
        self.filterName = filterName
        self.target = target
        self.parameters = parameters
        self.isEnabled = isEnabled
        self.customMask = customMask
        self.depthMask = depthMask
        self.objectMask = objectMask
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = UUID()
        self.filterName = try container.decode(String.self, forKey: .filterName)
        self.target = (try? container.decode(String.self, forKey: .target)) ?? "full"
        self.parameters = (try? container.decode([String: ScalarValue].self, forKey: .parameters)) ?? [:]
        self.isEnabled = (try? container.decode(Bool.self, forKey: .isEnabled)) ?? true
        self.customMask = try? container.decodeIfPresent(CustomMaskRegion.self, forKey: .customMask)
        self.depthMask = try? container.decodeIfPresent(DepthRangeMask.self, forKey: .depthMask)
        self.objectMask = try? container.decodeIfPresent(ObjectLayerMask.self, forKey: .objectMask)
    }

    /// Returns a copy with a fresh `UUID` (used when instantiating steps from a saved look recipe).
    public func clonedWithNewID() -> FilterStep {
        FilterStep(
            id: UUID(),
            filterName: filterName,
            target: target,
            parameters: parameters,
            isEnabled: isEnabled,
            customMask: customMask,
            depthMask: depthMask,
            objectMask: objectMask
        )
    }

    /// Splits an optional leading `"!"` negative-mask prefix from a canonical target string.
    public static func unwrapInvertedTarget(_ rawTarget: String) -> (baseTarget: String, isInverted: Bool) {
        if rawTarget.hasPrefix("!") {
            return (String(rawTarget.dropFirst()), true)
        }
        return (rawTarget, false)
    }

    /// Returns the inverted counterpart of a target scope (`subject` ↔ `background`, `x` ↔ `!x`, `full` unchanged).
    public static func toggledInvertedTarget(_ rawTarget: String) -> String {
        switch rawTarget {
        case "full":
            return "full"
        case "subject":
            return "background"
        case "background":
            return "subject"
        default:
            if rawTarget.hasPrefix("!") {
                return String(rawTarget.dropFirst())
            }
            return "!\(rawTarget)"
        }
    }

    /// Whether this step targets a maskable region that can be inverted.
    public var canInvertMask: Bool {
        objectMask != nil || depthMask != nil || customMask != nil || target != "full"
    }

    /// Whether this step's mask is currently acting as a negative (outside) mask.
    public var isMaskInverted: Bool {
        if let om = objectMask { return om.isInverted }
        if let dm = depthMask { return dm.isInverted }
        if let cm = customMask { return cm.isInverted }
        return target.hasPrefix("!")
    }
}

/// Live download telemetry for first-run Gemma 4 E4B model acquisition.
public struct ModelDownloadProgress: Equatable, Sendable {
    public let fraction: Double
    public let completedBytes: Int64?
    public let totalBytes: Int64?
    public let bytesPerSecond: Double?
    public let estimatedSecondsRemaining: Double?

    public init(
        fraction: Double,
        completedBytes: Int64?,
        totalBytes: Int64?,
        bytesPerSecond: Double?,
        estimatedSecondsRemaining: Double?
    ) {
        self.fraction = fraction
        self.completedBytes = completedBytes
        self.totalBytes = totalBytes
        self.bytesPerSecond = bytesPerSecond
        self.estimatedSecondsRemaining = estimatedSecondsRemaining
    }

    public var percentInt: Int {
        Int((max(0.0, min(1.0, fraction)) * 100.0).rounded())
    }

    public var formattedBytes: String {
        let fmt = ByteCountFormatter()
        fmt.countStyle = .file
        fmt.allowedUnits = [.useGB, .useMB]
        if let done = completedBytes, let total = totalBytes, total > 10_000_000 {
            return "\(fmt.string(fromByteCount: done)) / \(fmt.string(fromByteCount: total))"
        }
        let estTotal: Int64 = 5_150_000_000
        let estDone = Int64(Double(estTotal) * max(0.0, min(1.0, fraction)))
        return "\(fmt.string(fromByteCount: estDone)) / ~5.1 GB"
    }

    public var formattedSpeedAndETA: String? {
        var parts: [String] = []
        if let bps = bytesPerSecond, bps > 100_000 {
            let mbps = bps / 1_000_000.0
            parts.append(mbps >= 10 ? String(format: "%.0f MB/s", mbps) : String(format: "%.1f MB/s", mbps))
        }
        if let eta = estimatedSecondsRemaining, eta.isFinite, eta >= 1.0, eta < 36000 {
            let secs = Int(eta.rounded())
            if secs < 60 {
                parts.append("~\(secs)s left")
            } else {
                let mins = secs / 60
                let rem = secs % 60
                parts.append(rem >= 10 ? "~\(mins)m \(rem)s left" : "~\(mins)m left")
            }
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// Lifecycle state for the on-device MLX Metal model & LoRA adapter.
public enum ModelLoadState: Equatable, Sendable {
    case idle
    case paused(reason: String, isLowDisk: Bool, availableBytes: Int64?)
    case downloading(ModelDownloadProgress)
    case loading(message: String, step: Int)
    case ready(source: String)
    case failed(String)

    public var isReady: Bool {
        if case .ready = self { return true }
        return false
    }

    public var isDownloadingOrLoading: Bool {
        switch self {
        case .downloading, .loading: return true
        default: return false
        }
    }
}

/// Controls how user prompts are routed between local Core Image filters and cloud Gemini Nano Banana image editing.
public enum EditRoutingMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case auto = "Auto"
    case filtersOnly = "Filters"
    case aiEdit = "AI Edit"

    public var id: String { rawValue }

    public var shortLabel: String { rawValue }

    public var helpText: String {
        switch self {
        case .auto:
            return "Auto Route: Uses local Core Image filters for lighting/color/blur, and Gemini Nano Banana only when pixel synthesis/removal is needed."
        case .filtersOnly:
            return "Filters Only: 100% local Core Image on Metal (zero cloud calls, full native resolution)."
        case .aiEdit:
            return "AI Edit: Sends the prompt directly to Gemini Nano Banana for generative pixel editing."
        }
    }
}

/// Supported Gemini Nano Banana generative image-editing model (BYOK REST API).
public enum GeminiImageModel: String, CaseIterable, Identifiable, Codable, Sendable {
    case nanoBanana3 = "gemini-nano-banana-3"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .nanoBanana3: return "Nano Banana 3 (gemini-nano-banana-3)"
        }
    }

    public var shortBadge: String {
        switch self {
        case .nanoBanana3: return "Nano Banana 3"
        }
    }
}

/// Metadata for a cloud generative image edit checkpoint inside a `PromptTurn`.
/// The rendered `CIImage` raster is stored in-memory by `turn.id` so `PromptTurn` stays lightweight & `Sendable`.
public struct GenerativeEditInfo: Codable, Equatable, Sendable {
    public let editPrompt: String
    public let modelName: String
    public let outputWidth: Int
    public let outputHeight: Int
    public let responseText: String?
    public var isEnabled: Bool
    public var customMask: CustomMaskRegion?
    public var enforceMaskBlend: Bool

    enum CodingKeys: String, CodingKey {
        case editPrompt
        case modelName
        case outputWidth
        case outputHeight
        case responseText
        case isEnabled
        case customMask
        case enforceMaskBlend
    }

    public init(
        editPrompt: String,
        modelName: String,
        outputWidth: Int,
        outputHeight: Int,
        responseText: String? = nil,
        isEnabled: Bool = true,
        customMask: CustomMaskRegion? = nil,
        enforceMaskBlend: Bool = true
    ) {
        self.editPrompt = editPrompt
        self.modelName = modelName
        self.outputWidth = outputWidth
        self.outputHeight = outputHeight
        self.responseText = responseText
        self.isEnabled = isEnabled
        self.customMask = customMask
        self.enforceMaskBlend = enforceMaskBlend
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        editPrompt = try container.decode(String.self, forKey: .editPrompt)
        modelName = try container.decode(String.self, forKey: .modelName)
        outputWidth = try container.decode(Int.self, forKey: .outputWidth)
        outputHeight = try container.decode(Int.self, forKey: .outputHeight)
        responseText = try container.decodeIfPresent(String.self, forKey: .responseText)
        isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        customMask = try container.decodeIfPresent(CustomMaskRegion.self, forKey: .customMask)
        enforceMaskBlend = try container.decodeIfPresent(Bool.self, forKey: .enforceMaskBlend) ?? true
    }

    public var resolutionBadge: String {
        "\(outputWidth)×\(outputHeight)"
    }
}

/// Route badge stored on a `PromptTurn` for transparent UI inspection.
public enum TurnRouteKind: String, Codable, Equatable, Sendable {
    case filters
    case generative
    case hybrid
    case savedLook
    case manual

    public var badgeTitle: String {
        switch self {
        case .filters: return "Core Image · Full Res"
        case .generative: return "Gemini AI Edit"
        case .hybrid: return "Hybrid · Gemini + Core Image"
        case .savedLook: return "Saved Look"
        case .manual: return "Manual CIFilter"
        }
    }
}

/// Bundled real sample photographs so first-time users can immediately test Vision, masks, Bokeh, and Gemini edits.
public enum BundledSamplePhoto: String, CaseIterable, Identifiable, Sendable {
    case portraitStreet = "portrait_street"
    case harborSunset = "harbor_sunset"
    case parkRetriever = "park_retriever"
    case backlitCafe = "backlit_cafe"
    case hazyDesert = "hazy_desert"
    case leaningFacade = "leaning_facade"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .portraitStreet: return "Street Portrait"
        case .harborSunset: return "Harbor Sunset"
        case .parkRetriever: return "Park Retriever"
        case .backlitCafe: return "Backlit Cafe"
        case .hazyDesert: return "Hazy Desert"
        case .leaningFacade: return "Leaning Facade"
        }
    }

    public var subtitle: String {
        switch self {
        case .portraitStreet: return "Face, Subject & Background masks"
        case .harborSunset: return "Sky GND, Infrared & Color Grading"
        case .parkRetriever: return "Pet Face, Bokeh & AI Object Edits"
        case .backlitCafe: return "Dark backlit shadows & bright window highlights"
        case .hazyDesert: return "Heavy haze, flat contrast & pale sky (Dehaze)"
        case .leaningFacade: return "Leaning verticals & flat overcast light"
        }
    }

    public var fileName: String { "\(rawValue).jpg" }
}

/// Supported image export formats with compression controls.
public enum ImageExportFormat: String, CaseIterable, Identifiable, Sendable {
    case jpeg = "JPEG"
    case heic = "HEIC"
    case png = "PNG"

    public var id: String { rawValue }

    public var fileExtension: String {
        switch self {
        case .jpeg: return "jpg"
        case .heic: return "heic"
        case .png: return "png"
        }
    }

    public var supportsQuality: Bool {
        self != .png
    }
}

/// Represents one user prompt turn—either local Core Image filters, a Gemini generative edit, or a hybrid of both.
public struct PromptTurn: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let userPrompt: String
    public let modelPrompt: String
    public let plannedTasks: [String]
    public let translatedIntent: String?
    public let rawJSON: String
    public var filterSteps: [FilterStep]
    public var generativeEdit: GenerativeEditInfo?
    public let routeKind: TurnRouteKind
    public let latencySec: Double?
    public let llmLatencySec: Double?
    public let visionLatencySec: Double?
    public let gpuLatencySec: Double?
    public let promptTokens: Int?
    public let completionTokens: Int?
    public let wasReset: Bool
    public let statusNote: String?
    public let timestamp: Date

    public init(
        id: UUID = UUID(),
        userPrompt: String,
        modelPrompt: String? = nil,
        plannedTasks: [String] = [],
        translatedIntent: String? = nil,
        rawJSON: String,
        filterSteps: [FilterStep],
        generativeEdit: GenerativeEditInfo? = nil,
        routeKind: TurnRouteKind = .filters,
        latencySec: Double? = nil,
        llmLatencySec: Double? = nil,
        visionLatencySec: Double? = nil,
        gpuLatencySec: Double? = nil,
        promptTokens: Int? = nil,
        completionTokens: Int? = nil,
        wasReset: Bool = false,
        statusNote: String? = nil,
        timestamp: Date = Date()
    ) {
        self.id = id
        self.userPrompt = userPrompt
        self.modelPrompt = modelPrompt ?? userPrompt
        self.plannedTasks = plannedTasks
        self.translatedIntent = translatedIntent
        self.rawJSON = rawJSON
        self.filterSteps = filterSteps
        self.generativeEdit = generativeEdit
        self.routeKind = routeKind
        self.latencySec = latencySec
        self.llmLatencySec = llmLatencySec
        self.visionLatencySec = visionLatencySec
        self.gpuLatencySec = gpuLatencySec
        self.promptTokens = promptTokens
        self.completionTokens = completionTokens
        self.wasReset = wasReset
        self.statusNote = statusNote
        self.timestamp = timestamp
    }

    public var hasAnyWork: Bool {
        generativeEdit != nil || !filterSteps.isEmpty
    }

    public var isAnyEnabled: Bool {
        (generativeEdit?.isEnabled ?? false) || filterSteps.contains(where: \.isEnabled)
    }

    public var isAllEnabled: Bool {
        guard hasAnyWork else { return false }
        let genOK = generativeEdit?.isEnabled ?? true
        let stepsOK = filterSteps.allSatisfy(\.isEnabled)
        return genOK && stepsOK
    }

    public var totalTokens: Int? {
        if let p = promptTokens, let c = completionTokens { return p + c }
        return completionTokens ?? promptTokens
    }

    public var shortExecutionBadge: String {
        switch routeKind {
        case .filters: return "LOCAL · GEMMA 4"
        case .generative: return "CLOUD · GEMINI"
        case .hybrid: return "HYBRID · GEMMA + GEMINI"
        case .savedLook: return "SAVED LOOK"
        case .manual: return "MANUAL · METAL"
        }
    }

    private static func formatDuration(_ sec: Double) -> String {
        if sec < 1.0 {
            return "\(max(1, Int((sec * 1000).rounded())))ms"
        }
        return String(format: "%.1fs", sec)
    }

    public var formattedLatency: String? {
        guard let latencySec else { return nil }
        return Self.formatDuration(latencySec)
    }

    /// Honest split latency attribution for engineering observability (e.g. `LLM 1.4s · GPU 18ms`).
    public var formattedLatencyBreakdown: String? {
        var parts: [String] = []
        switch routeKind {
        case .generative, .hybrid:
            if let llm = llmLatencySec, llm >= 0.01 {
                parts.append("Route \(Self.formatDuration(llm))")
            }
            if let total = latencySec {
                let cloudEst = max(0.05, total - (gpuLatencySec ?? 0))
                parts.append("Cloud \(Self.formatDuration(cloudEst))")
            }
            if let gpu = gpuLatencySec, gpu >= 0.001 {
                parts.append("GPU \(Self.formatDuration(gpu))")
            }
        case .filters:
            if let llm = llmLatencySec, llm >= 0.005 {
                parts.append("LLM \(Self.formatDuration(llm))")
            }
            if let vis = visionLatencySec, vis >= 0.005 {
                parts.append("Vision \(Self.formatDuration(vis))")
            }
            if let gpu = gpuLatencySec, gpu >= 0.0005 {
                parts.append("GPU \(Self.formatDuration(gpu))")
            }
        case .savedLook, .manual:
            if let vis = visionLatencySec, vis >= 0.005 {
                parts.append("Vision \(Self.formatDuration(vis))")
            }
            if let gpu = gpuLatencySec, gpu >= 0.0005 {
                parts.append("GPU \(Self.formatDuration(gpu))")
            } else if let total = latencySec {
                parts.append("GPU \(Self.formatDuration(total))")
            }
        }
        if !parts.isEmpty {
            return parts.joined(separator: " · ")
        }
        return formattedLatency
    }
}

/// Pending confirmation when Auto routing selects Gemini AI Edit and the user enabled cloud-edit confirmation.
public struct PendingCloudEdit: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let displayPrompt: String
    public let modelPrompt: String
    public let plannedTasks: [String]
    public let generativePrompt: String
    public let followUpFilterSteps: [FilterStep]
    public let rawJSON: String
    public let translatedIntent: String?
    public let wasResetFirst: Bool
    public let customMask: CustomMaskRegion?
    public let llmLatencySec: Double?
    public let promptTokens: Int?
    public let completionTokens: Int?

    public init(
        id: UUID = UUID(),
        displayPrompt: String,
        modelPrompt: String,
        plannedTasks: [String] = [],
        generativePrompt: String,
        followUpFilterSteps: [FilterStep],
        rawJSON: String,
        translatedIntent: String?,
        wasResetFirst: Bool,
        customMask: CustomMaskRegion? = nil,
        llmLatencySec: Double? = nil,
        promptTokens: Int? = nil,
        completionTokens: Int? = nil
    ) {
        self.id = id
        self.displayPrompt = displayPrompt
        self.modelPrompt = modelPrompt
        self.plannedTasks = plannedTasks
        self.generativePrompt = generativePrompt
        self.followUpFilterSteps = followUpFilterSteps
        self.rawJSON = rawJSON
        self.translatedIntent = translatedIntent
        self.wasResetFirst = wasResetFirst
        self.customMask = customMask
        self.llmLatencySec = llmLatencySec
        self.promptTokens = promptTokens
        self.completionTokens = completionTokens
    }

    public var isHybrid: Bool {
        !followUpFilterSteps.isEmpty
    }
}

// MARK: - Saved Look Recipes (Cross-Platform Portable JSON)

/// One ordered node inside a reusable saved look recipe.
public enum SavedLookNode: Identifiable, Codable, Equatable, Sendable {
    case filters(id: UUID, steps: [FilterStep])
    case generativePrompt(id: UUID, prompt: String)

    public var id: UUID {
        switch self {
        case .filters(let id, _): return id
        case .generativePrompt(let id, _): return id
        }
    }

    private enum CodingKeys: String, CodingKey {
        case type
        case id
        case steps
        case prompt
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let type = try container.decode(String.self, forKey: .type)
        let id = (try? container.decode(UUID.self, forKey: .id)) ?? UUID()
        switch type {
        case "generativePrompt":
            let prompt = try container.decode(String.self, forKey: .prompt)
            self = .generativePrompt(id: id, prompt: prompt)
        default:
            let steps = try container.decode([FilterStep].self, forKey: .steps)
            self = .filters(id: id, steps: steps)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .filters(let id, let steps):
            try container.encode("filters", forKey: .type)
            try container.encode(id, forKey: .id)
            try container.encode(steps, forKey: .steps)
        case .generativePrompt(let id, let prompt):
            try container.encode("generativePrompt", forKey: .type)
            try container.encode(id, forKey: .id)
            try container.encode(prompt, forKey: .prompt)
        }
    }
}

/// A reusable user-saved filter or hybrid AI+filter recipe persisted as portable JSON.
public struct SavedLookRecipe: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var name: String
    public var notes: String
    public var nodes: [SavedLookNode]
    public let createdAt: Date
    public var schemaVersion: Int

    public init(
        id: UUID = UUID(),
        name: String,
        notes: String = "",
        nodes: [SavedLookNode],
        createdAt: Date = Date(),
        schemaVersion: Int = 1
    ) {
        self.id = id
        self.name = name
        self.notes = notes
        self.nodes = nodes
        self.createdAt = createdAt
        self.schemaVersion = schemaVersion
    }

    public var includesGenerativeEdit: Bool {
        nodes.contains {
            if case .generativePrompt = $0 { return true }
            return false
        }
    }

    public var totalFilterCount: Int {
        nodes.reduce(0) { acc, node in
            if case .filters(_, let steps) = node { return acc + steps.count }
            return acc
        }
    }

    public var generativePromptCount: Int {
        nodes.reduce(0) { acc, node in
            if case .generativePrompt = node { return acc + 1 }
            return acc
        }
    }

    public var allFilterStepsCloned: [FilterStep] {
        nodes.flatMap { node -> [FilterStep] in
            if case .filters(_, let steps) = node {
                return steps.map { $0.clonedWithNewID() }
            }
            return []
        }
    }

    public var summaryText: String {
        var parts: [String] = []
        if generativePromptCount > 0 {
            parts.append("\(generativePromptCount) AI edit\(generativePromptCount == 1 ? "" : "s")")
        }
        if totalFilterCount > 0 {
            parts.append("\(totalFilterCount) filter\(totalFilterCount == 1 ? "" : "s")")
        }
        return parts.isEmpty ? "Empty look" : parts.joined(separator: " + ")
    }
}
