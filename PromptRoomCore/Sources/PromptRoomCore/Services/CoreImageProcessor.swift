import CoreGraphics
import CoreImage
import Foundation
import Vision

/// Dedicated serial `actor` for Core Image filter application, Vision segmentation masking,
/// and GPU-to-`CGImage` rendering off the main thread with cooperative cancellation and per-image mask caching.
public actor CoreImageProcessor {
    public static let shared = CoreImageProcessor()
    public static let validFilterNames: Set<String> = Set(CIFilter.filterNames(inCategory: nil))

    public struct RenderResult: @unchecked Sendable {
        public let image: CIImage
        public let cgImage: CGImage?
        public let appliedNames: [String]
        public let skippedNames: [String]
        public let visionLatencySec: Double
        public let gpuLatencySec: Double

        public init(
            image: CIImage,
            cgImage: CGImage?,
            appliedNames: [String],
            skippedNames: [String],
            visionLatencySec: Double,
            gpuLatencySec: Double
        ) {
            self.image = image
            self.cgImage = cgImage
            self.appliedNames = appliedNames
            self.skippedNames = skippedNames
            self.visionLatencySec = visionLatencySec
            self.gpuLatencySec = gpuLatencySec
        }
    }

    private let context: CIContext
    private let telemetryCIContext: CIContext
    private let rawLinearCIContext: CIContext

    private nonisolated static let sharedTelemetryCIContext: CIContext = {
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        return CIContext(options: [
            .workingColorSpace: colorSpace,
            .outputColorSpace: colorSpace,
            .useSoftwareRenderer: false,
            .cacheIntermediates: false
        ])
    }()

    // Cached Vision masks for the current base photo + crop so proxy/full-res and slider edits never re-run Vision
    private var cachedMaskSourceID: UUID?
    private var cachedMaskCropRect: NormalizedRect?
    private var cachedSubjectMask: CIImage?
    private var cachedFaceMask: CIImage?

    // Cached Nano Banana 3 normalized depth map (`0.0 = near ... 1.0 = far`), guided to full-res edges
    private var cachedDepthSourceID: UUID?
    private var cachedDepthRegisteredCrop: NormalizedRect?
    private var cachedNormalizedDepthMap: CIImage?

    // Cached Nano Banana 3 object masks keyed by canonical object ID (e.g. "object:trench_coat")
    private var cachedObjectSourceID: UUID?
    private var cachedObjectRegisteredCrop: NormalizedRect?
    private var cachedObjectMasks: [String: CIImage] = [:]

    public init() {
        self.context = CIContext(options: [
            .useSoftwareRenderer: false,
            .highQualityDownsample: true
        ])
        self.telemetryCIContext = Self.sharedTelemetryCIContext
        self.rawLinearCIContext = CIContext(options: [
            .workingColorSpace: NSNull(),
            .outputColorSpace: NSNull(),
            .useSoftwareRenderer: false,
            .cacheIntermediates: false
        ])
        _ = Self.schemaCache
    }

    /// Clears cached Vision subject/face masks, NB3 depth maps, and NB3 object masks when the user loads a different base photo.
    public func invalidateMaskCache() {
        cachedMaskSourceID = nil
        cachedMaskCropRect = nil
        cachedSubjectMask = nil
        cachedFaceMask = nil
        cachedDepthSourceID = nil
        cachedDepthRegisteredCrop = nil
        cachedNormalizedDepthMap = nil
        cachedObjectSourceID = nil
        cachedObjectRegisteredCrop = nil
        cachedObjectMasks.removeAll()
    }

    /// Stores a Nano Banana 3 (or imported) raw depth map, normalizing to `0.0 = near ... 1.0 = far`,
    /// auto-stretching the active scene depth (`p2...p98 -> 0.0...1.0`), and snapping depth boundaries
    /// to full-resolution photo edges via `CIGuidedFilter`.
    public func setDepthMap(
        rawDepth: CIImage,
        guideImage: CIImage,
        sourceID: UUID,
        whiteIsNear: Bool = true,
        registeredCropRect: NormalizedRect? = nil
    ) -> Bool {
        let extent = guideImage.extent
        guard !extent.isEmpty,
              var refined = MetalFilterEngine.shared.normalizeAndRefineDepthMap(
                  rawDepth,
                  guideImage: guideImage,
                  extent: extent,
                  whiteIsNear: whiteIsNear
              ) else {
            return false
        }

        let rawCtx = rawLinearCIContext

        // Auto-stretch scene depth percentiles (p2..p98 -> 0.0..1.0) so Near / Mid / Far always span
        // the real depth distribution of the photo (even indoor portraits without infinite sky).
        let sampleW = 64
        let sampleH = 64
        let sx = CGFloat(sampleW) / max(extent.width, 1.0)
        let sy = CGFloat(sampleH) / max(extent.height, 1.0)
        let thumb = refined
            .transformed(by: CGAffineTransform(translationX: -extent.origin.x, y: -extent.origin.y))
            .transformed(by: CGAffineTransform(scaleX: sx, y: sy))
        var thumbBytes = [UInt8](repeating: 0, count: sampleW * sampleH * 4)
        rawCtx.render(
            thumb,
            toBitmap: &thumbBytes,
            rowBytes: sampleW * 4,
            bounds: CGRect(x: 0, y: 0, width: sampleW, height: sampleH),
            format: .RGBA8,
            colorSpace: nil
        )
        var depthVals: [Double] = []
        depthVals.reserveCapacity(sampleW * sampleH)
        for i in stride(from: 0, to: thumbBytes.count, by: 4) {
            depthVals.append(Double(thumbBytes[i]) / 255.0)
        }
        depthVals.sort()
        let p2 = depthVals[max(0, Int(Double(depthVals.count - 1) * 0.02))]
        let p98 = depthVals[min(depthVals.count - 1, Int(Double(depthVals.count - 1) * 0.98))]
        let span = p98 - p2
        if span > 0.04 && (p2 > 0.03 || p98 < 0.97) {
            let gain = 1.0 / span
            let bias = -p2 * gain
            if let stretched = CIFilter(name: "CIColorMatrix", parameters: [
                kCIInputImageKey: refined,
                "inputRVector": CIVector(x: gain, y: 0, z: 0, w: 0),
                "inputGVector": CIVector(x: 0, y: gain, z: 0, w: 0),
                "inputBVector": CIVector(x: 0, y: 0, z: gain, w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
                "inputBiasVector": CIVector(x: bias, y: bias, z: bias, w: 0)
            ])?.outputImage?.cropped(to: extent) {
                refined = stretched
            }
        }

        // Rasterize once into an unmanaged float CGImage-backed CIImage so every 60fps scrub reads instantaneously
        if let cg = rawCtx.createCGImage(refined, from: extent, format: .RGBAh, colorSpace: nil) {
            cachedNormalizedDepthMap = CIImage(cgImage: cg, options: [.colorSpace: NSNull()])
        } else {
            cachedNormalizedDepthMap = refined
        }
        cachedDepthSourceID = sourceID
        cachedDepthRegisteredCrop = (registeredCropRect?.isFull == false) ? registeredCropRect : nil
        return true
    }

    /// Flips the cached depth map polarity (`near <-> far`, i.e., `z' = 1 - z`) in place.
    public func flipDepthMapPolarity(sourceID: UUID) -> Bool {
        guard cachedDepthSourceID == sourceID,
              let current = cachedNormalizedDepthMap else {
            return false
        }
        let extent = current.extent
        guard let inverted = CIFilter(name: "CIColorMatrix", parameters: [
            kCIInputImageKey: current,
            "inputRVector": CIVector(x: -1, y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: -1, z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: -1, w: 0),
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1),
            "inputBiasVector": CIVector(x: 1, y: 1, z: 1, w: 0)
        ])?.outputImage?.cropped(to: extent) else {
            return false
        }
        if let cg = rawLinearCIContext.createCGImage(inverted, from: extent, format: .RGBAh, colorSpace: nil) {
            cachedNormalizedDepthMap = CIImage(cgImage: cg, options: [.colorSpace: NSNull()])
        } else {
            cachedNormalizedDepthMap = inverted
        }
        return true
    }

    public func hasDepthMap(for sourceID: UUID) -> Bool {
        cachedDepthSourceID == sourceID && cachedNormalizedDepthMap != nil
    }

    public func clearDepthMap() {
        cachedDepthSourceID = nil
        cachedDepthRegisteredCrop = nil
        cachedNormalizedDepthMap = nil
    }

    /// Extracts, edge-snaps (`CIGuidedFilter`), filters out empty ghost colors, and caches per-object masks
    /// from a 1-call Nano Banana 3 flat-color segmentation map.
    public func registerObjectLayers(
        rawSegImage: CIImage,
        entries: [ObjectSegmentationEntry],
        guideImage: CIImage,
        sourceID: UUID,
        registeredCropRect: NormalizedRect? = nil,
        preservingIDs: Set<String> = []
    ) -> [DetectedObjectLayer] {
        let extent = guideImage.extent
        guard !extent.isEmpty else { return [] }

        let normalizedCrop = (registeredCropRect?.isFull == false) ? registeredCropRect : nil
        if cachedObjectSourceID != sourceID || cachedObjectRegisteredCrop != normalizedCrop {
            cachedObjectSourceID = sourceID
            cachedObjectRegisteredCrop = normalizedCrop
            cachedObjectMasks.removeAll()
        }

        let rawCtx = rawLinearCIContext

        var usedIDs = preservingIDs
        var verified: [DetectedObjectLayer] = []
        for entry in entries {
            guard let refined = MetalFilterEngine.shared.extractAndRefineObjectMask(
                from: rawSegImage,
                targetRGB: (entry.r, entry.g, entry.b),
                guideImage: guideImage,
                extent: extent,
                tolerance: 0.36
            ) else {
                continue
            }

            let coverage = measureMaskCoverage(refined, extent: extent, context: rawCtx)
            // Ignore empty/phantom palette entries (< 0.25% of frame)
            guard coverage >= 0.0025 else { continue }

            var resolvedID = entry.id
            if usedIDs.contains(resolvedID) {
                var suffix = 2
                while usedIDs.contains("\(entry.id)_\(suffix)") {
                    suffix += 1
                }
                resolvedID = "\(entry.id)_\(suffix)"
            }
            usedIDs.insert(resolvedID)

            if let cg = rawCtx.createCGImage(refined, from: extent, format: .RGBA8, colorSpace: nil) {
                cachedObjectMasks[resolvedID] = CIImage(cgImage: cg, options: [.colorSpace: NSNull()])
            } else {
                cachedObjectMasks[resolvedID] = refined
            }

            verified.append(DetectedObjectLayer(
                id: resolvedID,
                label: entry.label,
                hexColor: entry.hexColor,
                coverageFraction: coverage
            ))
        }

        // Sort largest-to-smallest (or keep clean semantic order with non-empty verified masks)
        return verified.sorted { $0.coverageFraction > $1.coverageFraction }
    }

    /// Extracts and caches a single referring-segmentation white-on-black object mask from NB3.
    public func registerSingleObjectMask(
        rawMaskImage: CIImage,
        id: String,
        label: String,
        hexColor: String,
        guideImage: CIImage,
        sourceID: UUID,
        registeredCropRect: NormalizedRect? = nil
    ) -> DetectedObjectLayer? {
        let extent = guideImage.extent
        guard !extent.isEmpty else { return nil }

        let normalizedCrop = (registeredCropRect?.isFull == false) ? registeredCropRect : nil
        if cachedObjectSourceID != sourceID || cachedObjectRegisteredCrop != normalizedCrop {
            cachedObjectSourceID = sourceID
            cachedObjectRegisteredCrop = normalizedCrop
            cachedObjectMasks.removeAll()
        }

        guard let refined = MetalFilterEngine.shared.extractAndRefineObjectMask(
            from: rawMaskImage,
            targetRGB: nil,
            guideImage: guideImage,
            extent: extent
        ) else {
            return nil
        }

        let rawCtx = rawLinearCIContext
        let coverage = measureMaskCoverage(refined, extent: extent, context: rawCtx)
        guard coverage >= 0.0008 else { return nil }

        if let cg = rawCtx.createCGImage(refined, from: extent, format: .RGBA8, colorSpace: nil) {
            cachedObjectMasks[id] = CIImage(cgImage: cg, options: [.colorSpace: NSNull()])
        } else {
            cachedObjectMasks[id] = refined
        }

        return DetectedObjectLayer(
            id: id,
            label: label,
            hexColor: hexColor,
            coverageFraction: coverage
        )
    }

    public func clearObjectMasks() {
        cachedObjectSourceID = nil
        cachedObjectRegisteredCrop = nil
        cachedObjectMasks.removeAll()
    }

    private func measureMaskCoverage(_ mask: CIImage, extent: CGRect, context rawCtx: CIContext) -> Double {
        let sampleW = 64
        let sampleH = 64
        let sx = CGFloat(sampleW) / max(extent.width, 1.0)
        let sy = CGFloat(sampleH) / max(extent.height, 1.0)
        let thumb = mask
            .transformed(by: CGAffineTransform(translationX: -extent.origin.x, y: -extent.origin.y))
            .transformed(by: CGAffineTransform(scaleX: sx, y: sy))
        var bytes = [UInt8](repeating: 0, count: sampleW * sampleH * 4)
        rawCtx.render(
            thumb,
            toBitmap: &bytes,
            rowBytes: sampleW * 4,
            bounds: CGRect(x: 0, y: 0, width: sampleW, height: sampleH),
            format: .RGBA8,
            colorSpace: nil
        )
        var sum: Double = 0
        let count = sampleW * sampleH
        for i in stride(from: 0, to: bytes.count, by: 4) {
            sum += Double(bytes[i]) / 255.0
        }
        return sum / Double(max(1, count))
    }

    /// Prepares a cached NB3 object mask for a target `extent` with optional feathering and inversion.
    private func prepareObjectMask(
        baseMask: CIImage,
        feather: Double,
        isInverted: Bool,
        extent: CGRect
    ) -> CIImage {
        var mask = MetalFilterEngine.shared.alignImage(baseMask, to: extent)
        let f = min(max(feather, 0.0), 1.0)
        if f > 0.01 {
            let maxRadius = max(extent.width, extent.height) * 0.018
            let radius = f * maxRadius
            if radius > 0.4,
               let blurred = CIFilter(name: "CIGaussianBlur", parameters: [
                   kCIInputImageKey: mask.clampedToExtent(),
                   kCIInputRadiusKey: radius
               ])?.outputImage?.cropped(to: extent) {
                mask = blurred
            }
        }
        if isInverted,
           let inverted = CIFilter(name: "CIColorInvert", parameters: [
               kCIInputImageKey: mask
           ])?.outputImage?.cropped(to: extent) {
            mask = inverted
        }
        return mask
    }

    private func resolvedDepthMap(for sourceID: UUID?, cropRect: NormalizedRect?) -> CIImage? {
        guard let sourceID,
              cachedDepthSourceID == sourceID,
              let depthMap = cachedNormalizedDepthMap else {
            return nil
        }
        if let cropRect, !cropRect.isFull, cachedDepthRegisteredCrop != cropRect {
            return applyCrop(cropRect, to: depthMap)
        }
        return depthMap
    }

    private func resolvedObjectMask(id: String, sourceID: UUID?, cropRect: NormalizedRect?) -> CIImage? {
        guard let sourceID,
              cachedObjectSourceID == sourceID,
              let objMask = cachedObjectMasks[id] else {
            return nil
        }
        if let cropRect, !cropRect.isFull, cachedObjectRegisteredCrop != cropRect {
            return applyCrop(cropRect, to: objMask)
        }
        return objMask
    }

    /// Samples the normalized depth (`0.0 = near ... 1.0 = far`) at a top-left normalized canvas point for click-to-focus.
    public func sampleNormalizedDepth(
        at point: NormalizedPoint,
        sourceID: UUID,
        cropRect: NormalizedRect? = nil
    ) -> Double? {
        guard let depthMap = resolvedDepthMap(for: sourceID, cropRect: cropRect) else {
            return nil
        }
        let ext = depthMap.extent
        guard ext.width > 1, ext.height > 1 else { return nil }
        let clamped = point.clamped()
        let px = floor(ext.origin.x + CGFloat(clamped.x) * (ext.width - 1))
        let py = floor(ext.origin.y + CGFloat(1.0 - clamped.y) * (ext.height - 1))
        let sampleRect = CGRect(x: px, y: py, width: 1, height: 1)

        var pixel = [UInt8](repeating: 0, count: 4)
        rawLinearCIContext.render(
            depthMap,
            toBitmap: &pixel,
            rowBytes: 4,
            bounds: sampleRect,
            format: .RGBA8,
            colorSpace: nil
        )
        return Double(pixel[0]) / 255.0
    }

    /// Helper to resolve a step's effective `DepthRangeMask` from either explicit `step.depthMask` or `"depth:near|mid|far"` (optionally prefixed with `"!"`).
    private nonisolated static func resolvedDepthMask(for target: String, explicit: DepthRangeMask?) -> DepthRangeMask? {
        if let explicit, explicit.isValid { return explicit }
        let (baseTarget, isInverted) = FilterStep.unwrapInvertedTarget(target.lowercased())
        var resolved: DepthRangeMask
        switch baseTarget {
        case "depth:near": resolved = .near
        case "depth:mid":  resolved = .mid
        case "depth:far":  resolved = .far
        default:           return nil
        }
        resolved.isInverted = isInverted
        return resolved
    }

    private nonisolated func invertGrayscaleMask(_ mask: CIImage, extent: CGRect) -> CIImage {
        CIFilter(name: "CIColorInvert", parameters: [
            kCIInputImageKey: mask
        ])?.outputImage?.cropped(to: extent) ?? mask
    }

    /// Composites `filtered` over `currentImage` through `mask` (white = apply filter, black = preserve original).
    /// When `isNegativeMask` is true and the filter is a spatial blur, uses `CIMaskedVariableBlur` (for Gaussian)
    /// or transparent foreground cutout (for Bokeh/Disc/Box/Motion blurs) so protected foreground pixels never bleed outward.
    private func compositeFiltered(
        _ filtered: CIImage,
        over currentImage: CIImage,
        mask: CIImage,
        canonicalName: String,
        ciParams: [String: Any],
        extent: CGRect,
        isNegativeMask: Bool
    ) -> CIImage? {
        if canonicalName == "CIGaussianBlur",
           let radiusVal = (ciParams[kCIInputRadiusKey] as? NSNumber)?.doubleValue,
           let varBlur = CIFilter(name: "CIMaskedVariableBlur", parameters: [
               kCIInputImageKey: currentImage.clampedToExtent(),
               "inputMask": mask,
               kCIInputRadiusKey: radiusVal
           ])?.outputImage?.cropped(to: extent) {
            return varBlur
        }

        var effectiveFiltered = filtered
        if isNegativeMask && canonicalName.contains("Blur") {
            let protectedMask = invertGrayscaleMask(mask, extent: extent)
            let clear = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0)).cropped(to: extent)
            if let outsideOnly = CIFilter(name: "CIBlendWithMask", parameters: [
                kCIInputImageKey: clear,
                kCIInputBackgroundImageKey: currentImage,
                kCIInputMaskImageKey: protectedMask
            ])?.outputImage?.cropped(to: extent) {
                let blurredOutside = outsideOnly.clampedToExtent()
                    .applyingFilter(canonicalName, parameters: ciParams)
                    .cropped(to: extent)
                effectiveFiltered = blurredOutside.composited(over: filtered).cropped(to: extent)
            }
        }

        return CIFilter(name: "CIBlendWithMask", parameters: [
            kCIInputImageKey: effectiveFiltered,
            kCIInputBackgroundImageKey: currentImage,
            kCIInputMaskImageKey: mask
        ])?.outputImage?.cropped(to: extent)
    }

    // MARK: - Precomputed Filter Schema Cache (Eliminates per-call CIFilter allocations)

    private struct CachedFilterSchema: Sendable {
        let canonicalName: String
        let takesInputImage: Bool
        let hasInputColor: Bool
        let hasInputCenter: Bool
        let defaultParameters: [String: ScalarValue]
        let parameterInfoByLowerKey: [String: ParameterInfo]
        let validKeys: [String]
        let validLookupByLower: [String: String]
        let cleanNamesJoined: String
        let inputKeyByLower: [String: String]
    }

    private struct FilterSchemaCache: Sendable {
        let schemasByCanonical: [String: CachedFilterSchema]
        let canonicalByLower: [String: String]

        static func build() -> FilterSchemaCache {
            var schemas: [String: CachedFilterSchema] = [:]
            var byLower: [String: String] = [:]

            for customName in MetalFilterEngine.customFilterNames {
                byLower[customName.lowercased()] = customName
            }

            let allNames = CIFilter.filterNames(inCategory: nil)
            schemas.reserveCapacity(allNames.count)
            byLower.reserveCapacity(allNames.count + MetalFilterEngine.customFilterNames.count)

            for name in allNames {
                guard let filter = CIFilter(name: name) else { continue }
                let inputKeys = filter.inputKeys
                let takesInput = inputKeys.contains(kCIInputImageKey)
                let hasColor = inputKeys.contains("inputColor")
                let hasCenter = inputKeys.contains(kCIInputCenterKey)

                var inputKeyLookup: [String: String] = [:]
                for ik in inputKeys {
                    inputKeyLookup[ik.lowercased()] = ik
                }

                byLower[name.lowercased()] = name

                if name == "CITemperatureAndTint" {
                    let tempInfo = ParameterInfo(displayName: "Temperature (K)", sliderMin: 3000.0, sliderMax: 10000.0, defaultValue: 6500.0)
                    let tintInfo = ParameterInfo(displayName: "Tint", sliderMin: -100.0, sliderMax: 100.0, defaultValue: 0.0)
                    let opacityInfo = ParameterInfo(displayName: "Opacity", sliderMin: 0.0, sliderMax: 1.0, defaultValue: 1.0)
                    schemas[name] = CachedFilterSchema(
                        canonicalName: name,
                        takesInputImage: takesInput,
                        hasInputColor: hasColor,
                        hasInputCenter: hasCenter,
                        defaultParameters: [
                            "temperature": .number(6500.0),
                            "tint": .number(0.0)
                        ],
                        parameterInfoByLowerKey: [
                            "temperature": tempInfo,
                            "inputtemperature": tempInfo,
                            "tint": tintInfo,
                            "inputtint": tintInfo,
                            "opacity": opacityInfo,
                            "inputopacity": opacityInfo
                        ],
                        validKeys: ["temperature", "tint", "opacity"],
                        validLookupByLower: [
                            "temperature": "temperature",
                            "inputtemperature": "temperature",
                            "tint": "tint",
                            "inputtint": "tint",
                            "opacity": "opacity",
                            "inputopacity": "opacity"
                        ],
                        cleanNamesJoined: "temperature, tint, opacity",
                        inputKeyByLower: inputKeyLookup
                    )
                    continue
                }

                var defaults: [String: ScalarValue] = [:]
                var infoMap: [String: ParameterInfo] = [
                    "opacity": ParameterInfo(displayName: "Opacity", sliderMin: 0.0, sliderMax: 1.0, defaultValue: 1.0),
                    "inputopacity": ParameterInfo(displayName: "Opacity", sliderMin: 0.0, sliderMax: 1.0, defaultValue: 1.0)
                ]
                var validKeysList: [String] = []
                var validLookup: [String: String] = [
                    "opacity": "opacity",
                    "inputopacity": "opacity"
                ]
                var cleanNames: [String] = []

                let isMono = (name == "CIColorMonochrome")
                if hasColor {
                    let defR = isMono ? 0.6 : 1.0
                    let defG = isMono ? 0.45 : 1.0
                    let defB = isMono ? 0.3 : 1.0
                    defaults["red"] = .number(defR)
                    defaults["green"] = .number(defG)
                    defaults["blue"] = .number(defB)
                    validKeysList.append(contentsOf: ["red", "green", "blue"])

                    let rInfo = ParameterInfo(displayName: "Red", sliderMin: 0.0, sliderMax: 1.0, defaultValue: defR)
                    let gInfo = ParameterInfo(displayName: "Green", sliderMin: 0.0, sliderMax: 1.0, defaultValue: defG)
                    let bInfo = ParameterInfo(displayName: "Blue", sliderMin: 0.0, sliderMax: 1.0, defaultValue: defB)
                    infoMap["red"] = rInfo; infoMap["inputred"] = rInfo
                    infoMap["green"] = gInfo; infoMap["inputgreen"] = gInfo
                    infoMap["blue"] = bInfo; infoMap["inputblue"] = bInfo

                    for cKey in ["red", "green", "blue"] {
                        validLookup[cKey] = cKey
                        validLookup["input" + cKey] = cKey
                        cleanNames.append(cKey)
                    }
                }

                let attributes = filter.attributes
                for inputKey in inputKeys where inputKey != kCIInputImageKey {
                    let lowerInput = inputKey.lowercased()
                    validLookup[lowerInput] = inputKey

                    let cleanKey: String
                    if inputKey == "inputEV" {
                        cleanKey = "eV"
                    } else if inputKey.hasPrefix("input") && inputKey.count > 5 {
                        let dropped = inputKey.dropFirst(5)
                        cleanKey = dropped.prefix(1).lowercased() + dropped.dropFirst()
                    } else {
                        cleanKey = inputKey
                    }
                    cleanNames.append(cleanKey)

                    if let attr = attributes[inputKey] as? [String: Any] {
                        let displayName = (attr[kCIAttributeDisplayName] as? String) ?? cleanKey
                        let sMinRaw = (attr[kCIAttributeSliderMin] as? NSNumber)?.doubleValue
                            ?? (attr[kCIAttributeMin] as? NSNumber)?.doubleValue
                            ?? 0.0
                        let sMaxRaw = (attr[kCIAttributeSliderMax] as? NSNumber)?.doubleValue
                            ?? (attr[kCIAttributeMax] as? NSNumber)?.doubleValue
                            ?? 100.0
                        let defVal = (attr[kCIAttributeDefault] as? NSNumber)?.doubleValue ?? 0.0
                        let sMin = min(sMinRaw, defVal)
                        let sMax = max(sMaxRaw, defVal)
                        let pInfo = ParameterInfo(
                            displayName: displayName,
                            sliderMin: sMin,
                            sliderMax: sMax > sMin ? sMax : (sMin + 100.0),
                            defaultValue: defVal
                        )
                        infoMap[lowerInput] = pInfo
                        infoMap[cleanKey.lowercased()] = pInfo

                        if !(name.hasPrefix("CIPhotoEffect") && lowerInput.contains("extrapolate")),
                           let attrClass = attr[kCIAttributeClass] as? String,
                           attrClass == "NSNumber" {
                            validKeysList.append(cleanKey)
                            let attrType = (attr[kCIAttributeType] as? String) ?? ""
                            if attrType == kCIAttributeTypeBoolean {
                                let defBool = (attr[kCIAttributeDefault] as? NSNumber)?.boolValue ?? false
                                defaults[cleanKey] = .boolean(defBool)
                            } else {
                                defaults[cleanKey] = .number(defVal)
                            }
                        }
                    }
                }

                if hasColor {
                    // Clean names list matches original validateStepSchema ordering
                }
                cleanNames.append("opacity")
                validKeysList.append("opacity")

                schemas[name] = CachedFilterSchema(
                    canonicalName: name,
                    takesInputImage: takesInput,
                    hasInputColor: hasColor,
                    hasInputCenter: hasCenter,
                    defaultParameters: defaults,
                    parameterInfoByLowerKey: infoMap,
                    validKeys: Array(Set(validKeysList)).sorted(),
                    validLookupByLower: validLookup,
                    cleanNamesJoined: cleanNames.joined(separator: ", "),
                    inputKeyByLower: inputKeyLookup
                )
            }

            return FilterSchemaCache(schemasByCanonical: schemas, canonicalByLower: byLower)
        }

        func resolveCanonical(_ rawName: String) -> String? {
            if MetalFilterEngine.shared.isCustomFilter(rawName) {
                return rawName
            }
            if schemasByCanonical[rawName] != nil {
                return rawName
            }
            let withSuffix = rawName + "Filter"
            if schemasByCanonical[withSuffix] != nil {
                return withSuffix
            }
            if let ciLower = canonicalByLower[rawName.lowercased()] {
                return ciLower
            }
            if let suffixLower = canonicalByLower[withSuffix.lowercased()] {
                return suffixLower
            }
            return nil
        }

        func schema(forCanonicalName canonical: String) -> CachedFilterSchema? {
            schemasByCanonical[canonical]
        }
    }

    private nonisolated static let schemaCache: FilterSchemaCache = FilterSchemaCache.build()

    /// Resolves a filter name to a valid CoreImage runtime filter or Phase A Metal/LUT studio filter.
    public nonisolated func resolveCanonicalFilterName(_ rawName: String) -> String? {
        if let cached = Self.schemaCache.resolveCanonical(rawName) {
            return cached
        }
        if CIFilter(name: rawName) != nil {
            return rawName
        }
        if CIFilter(name: rawName + "Filter") != nil {
            return rawName + "Filter"
        }
        return nil
    }

    /// Checks if a filter name matches any valid runtime Core Image or custom Metal filter.
    public nonisolated func isValidFilterName(_ rawName: String) -> Bool {
        return resolveCanonicalFilterName(rawName) != nil
    }

    public struct ParameterInfo: Sendable {
        public let displayName: String
        public let sliderMin: Double
        public let sliderMax: Double
        public let defaultValue: Double
        public let stringOptions: [String]?

        public init(
            displayName: String,
            sliderMin: Double,
            sliderMax: Double,
            defaultValue: Double,
            stringOptions: [String]? = nil
        ) {
            self.displayName = displayName
            self.sliderMin = sliderMin
            self.sliderMax = sliderMax
            self.defaultValue = defaultValue
            self.stringOptions = stringOptions
        }
    }

    public struct CatalogFilterItem: Identifiable, Hashable, Sendable {
        public let id: String
        public let filterName: String
        public let displayName: String
        public let category: String
        public let abstract: String

        public init(
            id: String,
            filterName: String,
            displayName: String,
            category: String,
            abstract: String
        ) {
            self.id = id
            self.filterName = filterName
            self.displayName = displayName
            self.category = category
            self.abstract = abstract
        }
    }

    /// Cached list of all verified visual single-image Core Image filters for the manual Pro Filter Picker.
    public nonisolated static let singleImageCatalog: [CatalogFilterItem] = {
        let excluded: [String] = [
            "BlendMode", "Compositing", "Transition",
            "CIArea", "CIRowAverage", "CIColumnAverage",
            "CIBlendWith", "CIColorAbsoluteDifference", "CILabDeltaE",
            "CIColorMap", "CIDisplacementDistortion", "CIGlassDistortion",
            "CIShadedMaterial", "CIPalettize", "CIPaletteCentroid",
            "CIEdgePreserveUpsampleFilter", "CIGuidedFilter",
            "CICoreMLModelFilter", "CICameraCalibrationLensCorrection",
            "CIDepthBlurEffect", "CIMaskedVariableBlur", "CIMix", "CIKMeans",
            "CILinearToSRGBToneCurve", "CISRGBToneCurveToLinear",
            "CIColorMatrix", "CIColorPolynomial", "CIColorCrossPolynomial",
            "CIColorCube", "CIColorCurves", "CIToneCurve",
            "CIConvolution", "CIAffine", "CIPerspective", "CICrop",
            // Non-photographic utility / mask / color-space / math pipeline filters
            "CIDepthToDisparity", "CIDisparityToDepth",
            "CIConvertRGBtoLab", "CIConvertLabToRGB",
            "CISaliencyMapFilter", "CISampleNearest",
            "CIHistogramDisplayFilter", "CIClamp",
            "CIMaskToAlpha", "CIMaximumComponent", "CIMinimumComponent",
            "CIDistanceGradientFromRedMask", "CISignedDistanceGradientFromRedMask",
            "CIHeightFieldFromMask", "CIColorThresholdOtsu", "CIColorThreshold",
            "CIPersonSegmentation", "CISystemToneMap", "CIToneMapHeadroom"
        ]

        // Load optional friendly abstracts from bundled unified_verified_catalog.json
        var abstractByName: [String: String] = [:]
        if let url = PromptRoomCoreResources.unifiedCatalogURL(),
           let data = try? Data(contentsOf: url),
           let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let filters = root["filters"] as? [[String: Any]] {
            for entry in filters {
                if let name = entry["filterName"] as? String,
                   let abs = entry["abstract"] as? String, !abs.isEmpty {
                    abstractByName[name] = abs
                }
            }
        }

        let categoryLabels: [(String, String)] = [
            (kCICategoryBlur, "Blur"),
            (kCICategoryColorAdjustment, "Color Adjustment"),
            (kCICategoryColorEffect, "Color Effect"),
            (kCICategoryStylize, "Stylize"),
            (kCICategorySharpen, "Sharpen"),
            (kCICategoryDistortionEffect, "Distortion"),
            (kCICategoryHalftoneEffect, "Halftone"),
            (kCICategoryGeometryAdjustment, "Geometry")
        ]

        var items: [CatalogFilterItem] = []
        for name in CIFilter.filterNames(inCategory: nil) {
            guard !excluded.contains(where: { name.contains($0) }),
                  let filter = CIFilter(name: name),
                  filter.inputKeys.contains(kCIInputImageKey) else {
                continue
            }

            let attrs = filter.attributes
            let rawCategories = (attrs[kCIAttributeFilterCategories] as? [String]) ?? []
            if rawCategories.contains(kCICategoryTileEffect) {
                continue
            }
            let displayName = (attrs[kCIAttributeFilterDisplayName] as? String) ?? name
            let matchedCategory = categoryLabels.first(where: { rawCategories.contains($0.0) })?.1 ?? "Other"
            let abstract = abstractByName[name] ?? CIFilter.localizedDescription(forFilterName: name) ?? ""

            items.append(CatalogFilterItem(
                id: name,
                filterName: name,
                displayName: displayName,
                category: matchedCategory,
                abstract: abstract
            ))
        }

        items.append(contentsOf: MetalFilterEngine.shared.catalogItems())
        return items.sorted { $0.displayName.localizedCaseInsensitiveCompare($1.displayName) == .orderedAscending }
    }()

    /// Builds a clean dictionary of controllable scalar/synthesized parameters initialized to their defaults
    /// so pro users manually adding a filter immediately get interactive sliders.
    public nonisolated func defaultManualParameters(forFilterNamed filterName: String) -> [String: ScalarValue] {
        if let canonical = resolveCanonicalFilterName(filterName),
           MetalFilterEngine.shared.isCustomFilter(canonical) {
            return MetalFilterEngine.shared.defaultParameters(for: canonical)
        }
        guard let canonical = resolveCanonicalFilterName(filterName) else {
            return [:]
        }
        if let cached = Self.schemaCache.schema(forCanonicalName: canonical) {
            return cached.defaultParameters
        }
        guard let filter = CIFilter(name: canonical) else {
            return [:]
        }

        if canonical == "CITemperatureAndTint" {
            return [
                "temperature": .number(6500.0),
                "tint": .number(0.0)
            ]
        }

        var params: [String: ScalarValue] = [:]
        let isMono = (canonical == "CIColorMonochrome")

        if filter.inputKeys.contains("inputColor") {
            params["red"] = .number(isMono ? 0.6 : 1.0)
            params["green"] = .number(isMono ? 0.45 : 1.0)
            params["blue"] = .number(isMono ? 0.3 : 1.0)
        }

        for inputKey in filter.inputKeys where inputKey != kCIInputImageKey {
            if canonical.hasPrefix("CIPhotoEffect") && inputKey.lowercased().contains("extrapolate") {
                continue
            }
            guard let attr = filter.attributes[inputKey] as? [String: Any],
                  let attrClass = attr[kCIAttributeClass] as? String,
                  attrClass == "NSNumber" else {
                continue
            }

            let cleanKey: String
            if inputKey == "inputEV" {
                cleanKey = "eV"
            } else if inputKey.hasPrefix("input") && inputKey.count > 5 {
                let dropped = inputKey.dropFirst(5)
                cleanKey = dropped.prefix(1).lowercased() + dropped.dropFirst()
            } else {
                cleanKey = inputKey
            }

            let attrType = (attr[kCIAttributeType] as? String) ?? ""
            if attrType == kCIAttributeTypeBoolean {
                let defBool = (attr[kCIAttributeDefault] as? NSNumber)?.boolValue ?? false
                params[cleanKey] = .boolean(defBool)
            } else {
                let defVal = (attr[kCIAttributeDefault] as? NSNumber)?.doubleValue ?? 0.0
                params[cleanKey] = .number(defVal)
            }
        }

        return params
    }

    /// Retrieves metadata (display name, slider min/max, default value) for a filter parameter.
    public nonisolated func parameterInfo(forFilterNamed filterName: String, parameterKey: String) -> ParameterInfo {
        if let canonical = resolveCanonicalFilterName(filterName),
           MetalFilterEngine.shared.isCustomFilter(canonical) {
            return MetalFilterEngine.shared.parameterInfo(for: canonical, parameterKey: parameterKey)
        }
        let lowerKey = parameterKey.lowercased()
        if lowerKey == "opacity" || lowerKey == "inputopacity" {
            return ParameterInfo(displayName: "Opacity", sliderMin: 0.0, sliderMax: 1.0, defaultValue: 1.0)
        }

        guard let canonical = resolveCanonicalFilterName(filterName) else {
            return ParameterInfo(displayName: parameterKey, sliderMin: 0.0, sliderMax: 100.0, defaultValue: 1.0)
        }

        if let cached = Self.schemaCache.schema(forCanonicalName: canonical) {
            if canonical == "CITemperatureAndTint" {
                if lowerKey.contains("temp") {
                    return ParameterInfo(displayName: "Temperature (K)", sliderMin: 3000.0, sliderMax: 10000.0, defaultValue: 6500.0)
                } else if lowerKey.contains("tint") {
                    return ParameterInfo(displayName: "Tint", sliderMin: -100.0, sliderMax: 100.0, defaultValue: 0.0)
                }
            }
            if let exactInfo = cached.parameterInfoByLowerKey[lowerKey] {
                return exactInfo
            }
            let lowerWithInput = lowerKey.hasPrefix("input") ? lowerKey : "input" + lowerKey
            if let prefixedInfo = cached.parameterInfoByLowerKey[lowerWithInput] {
                return prefixedInfo
            }
            return ParameterInfo(displayName: parameterKey, sliderMin: 0.0, sliderMax: 100.0, defaultValue: 1.0)
        }

        guard let filter = CIFilter(name: canonical) else {
            return ParameterInfo(displayName: parameterKey, sliderMin: 0.0, sliderMax: 100.0, defaultValue: 1.0)
        }

        if canonical == "CITemperatureAndTint" {
            let lowerKey = parameterKey.lowercased()
            if lowerKey.contains("temp") {
                return ParameterInfo(displayName: "Temperature (K)", sliderMin: 3000.0, sliderMax: 10000.0, defaultValue: 6500.0)
            } else if lowerKey.contains("tint") {
                return ParameterInfo(displayName: "Tint", sliderMin: -100.0, sliderMax: 100.0, defaultValue: 0.0)
            }
        }

        if filter.inputKeys.contains("inputColor") {
            let lowerKey = parameterKey.lowercased()
            let isMono = (canonical == "CIColorMonochrome")
            if lowerKey == "red" || lowerKey == "inputred" {
                return ParameterInfo(displayName: "Red", sliderMin: 0.0, sliderMax: 1.0, defaultValue: isMono ? 0.6 : 1.0)
            } else if lowerKey == "green" || lowerKey == "inputgreen" {
                return ParameterInfo(displayName: "Green", sliderMin: 0.0, sliderMax: 1.0, defaultValue: isMono ? 0.45 : 1.0)
            } else if lowerKey == "blue" || lowerKey == "inputblue" {
                return ParameterInfo(displayName: "Blue", sliderMin: 0.0, sliderMax: 1.0, defaultValue: isMono ? 0.3 : 1.0)
            }
        }

        let resolvedKey: String
        if filter.inputKeys.contains(parameterKey) {
            resolvedKey = parameterKey
        } else {
            let prefixed = parameterKey.hasPrefix("input") ? parameterKey : "input" + parameterKey.prefix(1).uppercased() + parameterKey.dropFirst()
            if filter.inputKeys.contains(prefixed) {
                resolvedKey = prefixed
            } else {
                resolvedKey = parameterKey
            }
        }

        if let attr = filter.attributes[resolvedKey] as? [String: Any] {
            let displayName = (attr[kCIAttributeDisplayName] as? String) ?? parameterKey
            let sMinRaw = (attr[kCIAttributeSliderMin] as? NSNumber)?.doubleValue
                ?? (attr[kCIAttributeMin] as? NSNumber)?.doubleValue
                ?? 0.0
            let sMaxRaw = (attr[kCIAttributeSliderMax] as? NSNumber)?.doubleValue
                ?? (attr[kCIAttributeMax] as? NSNumber)?.doubleValue
                ?? 100.0
            let defVal = (attr[kCIAttributeDefault] as? NSNumber)?.doubleValue ?? 0.0
            let sMin = min(sMinRaw, defVal)
            let sMax = max(sMaxRaw, defVal)

            return ParameterInfo(
                displayName: displayName,
                sliderMin: sMin,
                sliderMax: sMax > sMin ? sMax : (sMin + 100.0),
                defaultValue: defVal
            )
        }

        return ParameterInfo(displayName: parameterKey, sliderMin: 0.0, sliderMax: 100.0, defaultValue: 1.0)
    }

    /// Returns all valid clean scalar/synthesized parameter keys accepted for a filter (plus universal `"opacity"`).
    /// Used by `SchemaTrieLogitProcessor` for filter-aware parameter-key constrained decoding.
    public nonisolated func validParameterKeys(forFilterNamed filterName: String) -> [String] {
        if let canonical = resolveCanonicalFilterName(filterName),
           MetalFilterEngine.shared.isCustomFilter(canonical) {
            return MetalFilterEngine.shared.validParameterKeys(for: canonical)
        }
        guard let canonical = resolveCanonicalFilterName(filterName) else {
            return ["opacity"]
        }
        if let cached = Self.schemaCache.schema(forCanonicalName: canonical) {
            return cached.validKeys
        }
        guard let filter = CIFilter(name: canonical) else {
            return ["opacity"]
        }

        if canonical == "CITemperatureAndTint" {
            return ["temperature", "tint", "opacity"]
        }

        var keys: [String] = []
        if filter.inputKeys.contains("inputColor") {
            keys.append(contentsOf: ["red", "green", "blue"])
        }

        for inputKey in filter.inputKeys where inputKey != kCIInputImageKey {
            if canonical.hasPrefix("CIPhotoEffect") && inputKey.lowercased().contains("extrapolate") {
                continue
            }
            guard let attr = filter.attributes[inputKey] as? [String: Any],
                  let attrClass = attr[kCIAttributeClass] as? String,
                  attrClass == "NSNumber" else {
                continue
            }

            let cleanKey: String
            if inputKey == "inputEV" {
                cleanKey = "eV"
            } else if inputKey.hasPrefix("input") && inputKey.count > 5 {
                let dropped = inputKey.dropFirst(5)
                cleanKey = dropped.prefix(1).lowercased() + dropped.dropFirst()
            } else {
                cleanKey = inputKey
            }
            keys.append(cleanKey)
        }

        keys.append("opacity")
        return Array(Set(keys)).sorted()
    }

    /// Returns `true` when `value` equals the filter parameter's no-op identity default.
    /// Prevents multi-line fallback merging from clobbering an intentional edit with a default value.
    public nonisolated func isIdentityDefault(filterName: String, parameterKey: String, value: ScalarValue) -> Bool {
        guard case .number(let num) = value else { return false }
        let info = parameterInfo(forFilterNamed: filterName, parameterKey: parameterKey)
        let tolerance = max(abs(info.sliderMax - info.sliderMin) * 0.002, 1e-3)
        return abs(num - info.defaultValue) <= tolerance
    }

    /// Validates that every parameter key in `step.parameters` exists on the runtime `CIFilter` or custom Metal filter,
    /// clamps out-of-range numeric values into safe slider bounds, and reports schema errors.
    public nonisolated func validateStepSchema(_ step: FilterStep) -> (cleanedStep: FilterStep, schemaErrors: [String]) {
        guard let canonical = resolveCanonicalFilterName(step.filterName) else {
            return (step, ["Filter '\(step.filterName)' is not a valid Core Image filter."])
        }
        if MetalFilterEngine.shared.isCustomFilter(canonical) {
            let normalizedStep = FilterStep(
                id: step.id,
                filterName: canonical,
                target: step.target,
                parameters: step.parameters,
                isEnabled: step.isEnabled,
                customMask: step.customMask,
                depthMask: step.depthMask,
                objectMask: step.objectMask
            )
            return MetalFilterEngine.shared.validateStepSchema(normalizedStep)
        }

        if let cached = Self.schemaCache.schema(forCanonicalName: canonical) {
            if canonical == "CITemperatureAndTint" {
                var cleaned: [String: ScalarValue] = [:]
                var errors: [String] = []
                for (k, v) in step.parameters {
                    let lower = k.lowercased()
                    if lower == "temperature" || lower == "inputtemperature" || lower == "tint" || lower == "inputtint" || lower == "opacity" || lower == "inputopacity" {
                        let info = parameterInfo(forFilterNamed: canonical, parameterKey: k)
                        if case .number(let num) = v {
                            let clamped = min(max(num, info.sliderMin), info.sliderMax)
                            if clamped != num {
                                errors.append("\(canonical).\(k) = \(num) clamped to [\(info.sliderMin), \(info.sliderMax)].")
                            }
                            cleaned[k] = .number(clamped)
                        } else {
                            cleaned[k] = v
                        }
                    } else {
                        errors.append("Parameter '\(k)' is not valid for \(canonical) (expected 'temperature', 'tint', or 'opacity').")
                    }
                }
                let updated = FilterStep(
                    id: step.id,
                    filterName: canonical,
                    target: step.target,
                    parameters: cleaned,
                    isEnabled: step.isEnabled,
                    customMask: step.customMask,
                    depthMask: step.depthMask,
                    objectMask: step.objectMask
                )
                return (updated, errors)
            }

            var cleaned: [String: ScalarValue] = [:]
            var errors: [String] = []
            for (propName, val) in step.parameters {
                let lowerProp = propName.lowercased()
                let lowerWithInput = lowerProp.hasPrefix("input") ? lowerProp : "input" + lowerProp
                if cached.validLookupByLower[lowerWithInput] != nil || cached.validLookupByLower[lowerProp] != nil {
                    if case .number(let num) = val {
                        let info = parameterInfo(forFilterNamed: canonical, parameterKey: propName)
                        let clamped = min(max(num, info.sliderMin), info.sliderMax)
                        if clamped != num {
                            errors.append("\(canonical).\(propName) = \(num) clamped to [\(info.sliderMin), \(info.sliderMax)].")
                        }
                        cleaned[propName] = .number(clamped)
                    } else {
                        cleaned[propName] = val
                    }
                } else {
                    errors.append("Parameter '\(propName)' does not exist on filter \(canonical). Valid parameters: [\(cached.cleanNamesJoined)].")
                }
            }

            let updated = FilterStep(
                id: step.id,
                filterName: canonical,
                target: step.target,
                parameters: cleaned,
                isEnabled: step.isEnabled,
                customMask: step.customMask,
                depthMask: step.depthMask,
                objectMask: step.objectMask
            )
            return (updated, errors)
        }

        guard let filter = CIFilter(name: canonical) else {
            return (step, ["Filter '\(step.filterName)' is not a valid Core Image filter."])
        }

        if canonical == "CITemperatureAndTint" {
            var cleaned: [String: ScalarValue] = [:]
            var errors: [String] = []
            for (k, v) in step.parameters {
                let lower = k.lowercased()
                if lower == "temperature" || lower == "inputtemperature" || lower == "tint" || lower == "inputtint" || lower == "opacity" || lower == "inputopacity" {
                    let info = parameterInfo(forFilterNamed: canonical, parameterKey: k)
                    if case .number(let num) = v {
                        let clamped = min(max(num, info.sliderMin), info.sliderMax)
                        if clamped != num {
                            errors.append("\(canonical).\(k) = \(num) clamped to [\(info.sliderMin), \(info.sliderMax)].")
                        }
                        cleaned[k] = .number(clamped)
                    } else {
                        cleaned[k] = v
                    }
                } else {
                    errors.append("Parameter '\(k)' is not valid for \(canonical) (expected 'temperature', 'tint', or 'opacity').")
                }
            }
            let updated = FilterStep(
                id: step.id,
                filterName: canonical,
                target: step.target,
                parameters: cleaned,
                isEnabled: step.isEnabled,
                customMask: step.customMask,
                depthMask: step.depthMask,
                objectMask: step.objectMask
            )
            return (updated, errors)
        }

        let validInputKeys = filter.inputKeys.filter { $0 != kCIInputImageKey }
        var lookupByLower: [String: String] = [:]
        var cleanNames: [String] = []
        for inputKey in validInputKeys {
            lookupByLower[inputKey.lowercased()] = inputKey
            if inputKey == "inputEV" {
                cleanNames.append("eV")
            } else if inputKey.hasPrefix("input") && inputKey.count > 5 {
                let dropped = inputKey.dropFirst(5)
                cleanNames.append(dropped.prefix(1).lowercased() + dropped.dropFirst())
            } else {
                cleanNames.append(inputKey)
            }
        }
        if validInputKeys.contains("inputColor") {
            for cKey in ["red", "green", "blue"] {
                lookupByLower[cKey] = cKey
                lookupByLower["input" + cKey] = cKey
                cleanNames.append(cKey)
            }
        }
        lookupByLower["opacity"] = "opacity"
        lookupByLower["inputopacity"] = "opacity"
        cleanNames.append("opacity")

        var cleaned: [String: ScalarValue] = [:]
        var errors: [String] = []
        for (propName, val) in step.parameters {
            let lowerProp = propName.lowercased()
            let lowerWithInput = lowerProp.hasPrefix("input") ? lowerProp : "input" + lowerProp
            if lookupByLower[lowerWithInput] != nil || lookupByLower[lowerProp] != nil {
                if case .number(let num) = val {
                    let info = parameterInfo(forFilterNamed: canonical, parameterKey: propName)
                    let clamped = min(max(num, info.sliderMin), info.sliderMax)
                    if clamped != num {
                        errors.append("\(canonical).\(propName) = \(num) clamped to [\(info.sliderMin), \(info.sliderMax)].")
                    }
                    cleaned[propName] = .number(clamped)
                } else {
                    cleaned[propName] = val
                }
            } else {
                errors.append("Parameter '\(propName)' does not exist on filter \(canonical). Valid parameters: [\(cleanNames.joined(separator: ", "))].")
            }
        }

        let updated = FilterStep(
            id: step.id,
            filterName: canonical,
            target: step.target,
            parameters: cleaned,
            isEnabled: step.isEnabled,
            customMask: step.customMask,
            depthMask: step.depthMask,
            objectMask: step.objectMask
        )
        return (updated, errors)
    }

    /// Maps a model-emitted property name to the exact `input*` key accepted by `CIFilter`.
    private func resolveParameters(
        _ rawParameters: [String: ScalarValue],
        forFilterNamed filterName: String,
        imageExtent: CGRect
    ) -> [String: Any] {
        let lookupByLower: [String: String]
        let hasInputColor: Bool
        let hasInputCenter: Bool
        if let cached = Self.schemaCache.schema(forCanonicalName: filterName) {
            lookupByLower = cached.inputKeyByLower
            hasInputColor = cached.hasInputColor
            hasInputCenter = cached.hasInputCenter
        } else if let probeFilter = CIFilter(name: filterName) {
            let validInputKeys = probeFilter.inputKeys
            var map: [String: String] = [:]
            for inputKey in validInputKeys {
                map[inputKey.lowercased()] = inputKey
            }
            lookupByLower = map
            hasInputColor = validInputKeys.contains("inputColor")
            hasInputCenter = validInputKeys.contains(kCIInputCenterKey)
        } else {
            var fallback: [String: Any] = [:]
            for (key, val) in rawParameters {
                let k = key.hasPrefix("input") ? key : "input" + key.prefix(1).uppercased() + key.dropFirst()
                fallback[k] = val.nsNumber
            }
            return fallback
        }

        var resolved: [String: Any] = [:]
        if filterName == "CITemperatureAndTint" {
            var tempVal = 6500.0
            var tintVal = 0.0
            for (propName, scalarVal) in rawParameters {
                let lowerProp = propName.lowercased()
                if lowerProp.contains("temp"), let d = scalarVal.doubleValue {
                    tempVal = d
                } else if lowerProp.contains("tint"), let d = scalarVal.doubleValue {
                    tintVal = d
                }
            }
            resolved["inputNeutral"] = CIVector(x: tempVal, y: tintVal)
            resolved["inputTargetNeutral"] = CIVector(x: 6500.0, y: 0.0)
            return resolved
        }

        let isMono = (filterName == "CIColorMonochrome")
        var colorR: Double = isMono ? 0.6 : 1.0
        var colorG: Double = isMono ? 0.45 : 1.0
        var colorB: Double = isMono ? 0.3 : 1.0
        var didSpecifyColorChannel = false

        let resolutionScale = min(max(max(imageExtent.width, imageExtent.height) / 1000.0, 0.5), 6.0)
        let pixelRadiusFilters: Set<String> = [
            "CIGaussianBlur", "CIBokehBlur", "CIBoxBlur", "CIDiscBlur", "CIMotionBlur",
            "CIBloom", "CIGloom", "CIUnsharpMask", "CICrystallize", "CIPointillize",
            "CIMorphologyMaximum", "CIMorphologyMinimum", "CIMorphologyGradient"
        ]
        let pixelScaleFilters: Set<String> = [
            "CIPixellate", "CIHexagonalPixellate"
        ]
        let pixelWidthFilters: Set<String> = [
            "CICMYKHalftone", "CIDotScreen", "CILineScreen", "CIHatchedScreen", "CICircularScreen"
        ]

        for (propName, scalarVal) in rawParameters {
            let lowerProp = propName.lowercased()
            if lowerProp == "opacity" || lowerProp == "inputopacity" {
                continue
            }
            if hasInputColor {
                if (lowerProp == "red" || lowerProp == "inputred"), let d = scalarVal.doubleValue {
                    colorR = min(max(d, 0.0), 1.0)
                    didSpecifyColorChannel = true
                    continue
                } else if (lowerProp == "green" || lowerProp == "inputgreen"), let d = scalarVal.doubleValue {
                    colorG = min(max(d, 0.0), 1.0)
                    didSpecifyColorChannel = true
                    continue
                } else if (lowerProp == "blue" || lowerProp == "inputblue"), let d = scalarVal.doubleValue {
                    colorB = min(max(d, 0.0), 1.0)
                    didSpecifyColorChannel = true
                    continue
                }
            }

            let lowerWithInput = lowerProp.hasPrefix("input") ? lowerProp : "input" + lowerProp

            if let exactKey = lookupByLower[lowerWithInput] ?? lookupByLower[lowerProp] {
                if case .number(let numVal) = scalarVal {
                    let isSpatialPixelParam =
                        (exactKey == "inputRadius" && pixelRadiusFilters.contains(filterName)) ||
                        (exactKey == "inputScale" && pixelScaleFilters.contains(filterName)) ||
                        (exactKey == "inputWidth" && pixelWidthFilters.contains(filterName))
                    if isSpatialPixelParam {
                        resolved[exactKey] = NSNumber(value: numVal * resolutionScale)
                        continue
                    }
                }
                resolved[exactKey] = scalarVal.nsNumber
            }
        }

        if hasInputColor && didSpecifyColorChannel {
            resolved["inputColor"] = CIColor(red: colorR, green: colorG, blue: colorB, alpha: 1.0)
        }

        if hasInputCenter && resolved[kCIInputCenterKey] == nil {
            resolved[kCIInputCenterKey] = CIVector(x: imageExtent.midX, y: imageExtent.midY)
        }

        return resolved
    }

    private static let maxVisionDimension: CGFloat = 1536.0

    /// Rasterizes `ciImage` at most once into an sRGB `CGImage` capped at `1536px` on its longest edge for fast Vision inference.
    private func rasterizeVisionCGImage(from ciImage: CIImage) -> (cgImage: CGImage, extent: CGRect)? {
        let srcExt = ciImage.extent
        guard !srcExt.isEmpty, srcExt.width.isFinite, srcExt.height.isFinite, srcExt.width > 0, srcExt.height > 0 else {
            return nil
        }

        var normalized = ciImage
        if srcExt.origin != .zero {
            normalized = normalized.transformed(by: CGAffineTransform(translationX: -srcExt.origin.x, y: -srcExt.origin.y))
        }
        let maxSide = max(srcExt.width, srcExt.height)
        if maxSide > Self.maxVisionDimension {
            let scale = Self.maxVisionDimension / maxSide
            normalized = normalized.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        }
        let targetRect = normalized.extent.integral
        guard !targetRect.isEmpty, targetRect.width > 0, targetRect.height > 0,
              let cgImage = context.createCGImage(normalized, from: targetRect) else {
            return nil
        }
        return (cgImage, CGRect(x: 0, y: 0, width: cgImage.width, height: cgImage.height))
    }

    /// Generates subject and/or face masks using a single <= 1536px `CGImage` and single `VNImageRequestHandler` when both are needed,
    /// always returning masks aligned to `targetExtent` so proxy (1280px) and full-res (24MP+) renders match pixel-for-pixel.
    private func generateVisionMasks(
        for sourceImage: CIImage,
        targetExtent: CGRect,
        existingSubjectMask: CIImage?,
        existingFaceMask: CIImage?,
        needSubject: Bool,
        needFace: Bool
    ) throws -> (subject: CIImage?, face: CIImage?, rawSubject: CIImage?, rawFace: CIImage?, elapsedSec: Double) {
        let wantSubj = (needSubject || needFace) && existingSubjectMask == nil
        let wantFace = needFace && existingFaceMask == nil

        guard wantSubj || wantFace else {
            let alignedSubj = existingSubjectMask.map { MetalFilterEngine.shared.alignImage($0, to: targetExtent) }
            let alignedFace = existingFaceMask.map { MetalFilterEngine.shared.alignImage($0, to: targetExtent) }
            return (alignedSubj, alignedFace, existingSubjectMask, existingFaceMask, 0.0)
        }

        try Task.checkCancellation()
        let vStart = Date()
        guard let (cgImage, visionExtent) = rasterizeVisionCGImage(from: sourceImage) else {
            let alignedSubj = existingSubjectMask.map { MetalFilterEngine.shared.alignImage($0, to: targetExtent) }
            let alignedFace = existingFaceMask.map { MetalFilterEngine.shared.alignImage($0, to: targetExtent) }
            return (alignedSubj, alignedFace, existingSubjectMask, existingFaceMask, Date().timeIntervalSince(vStart))
        }

        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        let fgReq = wantSubj ? VNGenerateForegroundInstanceMaskRequest() : nil
        let humanFaceReq = wantFace ? VNDetectFaceRectanglesRequest() : nil
        let animalPoseReq = wantFace ? VNDetectAnimalBodyPoseRequest() : nil

        var requests: [VNRequest] = []
        if let fgReq { requests.append(fgReq) }
        if let humanFaceReq { requests.append(humanFaceReq) }
        if let animalPoseReq { requests.append(animalPoseReq) }

        do {
            try handler.perform(requests)
        } catch {
            // Best-effort fallback if Vision throws on an unusual image
        }

        var rawSubject = existingSubjectMask
        if let fgReq, let result = fgReq.results?.first {
            if let pixelBuffer = try? result.generateScaledMaskForImage(forInstances: result.allInstances, from: handler) {
                let rawMask = CIImage(cvPixelBuffer: pixelBuffer)
                let scaledMask = MetalFilterEngine.shared.alignImage(rawMask, to: visionExtent)
                if let blur = CIFilter(name: "CIGaussianBlur", parameters: [
                    kCIInputImageKey: scaledMask.clampedToExtent(),
                    kCIInputRadiusKey: 1.5
                ])?.outputImage?.cropped(to: visionExtent) {
                    rawSubject = blur
                } else {
                    rawSubject = scaledMask
                }
            }
        }

        var rawFace = existingFaceMask
        if wantFace {
            struct FaceEllipse {
                let center: CGPoint
                let rx: CGFloat
                let ry: CGFloat
            }

            var faceEllipses: [FaceEllipse] = []
            if let faces = humanFaceReq?.results {
                for face in faces {
                    let box = face.boundingBox
                    let cx = visionExtent.origin.x + box.midX * visionExtent.width
                    let cy = visionExtent.origin.y + box.midY * visionExtent.height
                    let rx = max((box.width * visionExtent.width) * 0.62, 12.0)
                    let ry = max((box.height * visionExtent.height) * 0.72, 12.0)
                    faceEllipses.append(FaceEllipse(center: CGPoint(x: cx, y: cy), rx: rx, ry: ry))
                }
            }

            if let animals = animalPoseReq?.results {
                for animal in animals {
                    guard let headPoints = try? animal.recognizedPoints(.head) else { continue }
                    let confidentPts = headPoints.values.filter { $0.confidence > 0.2 }
                    guard confidentPts.count >= 2 else { continue }

                    let xs = confidentPts.map { visionExtent.origin.x + $0.location.x * visionExtent.width }
                    let ys = confidentPts.map { visionExtent.origin.y + $0.location.y * visionExtent.height }
                    guard let minX = xs.min(), let maxX = xs.max(),
                          let minY = ys.min(), let maxY = ys.max() else { continue }

                    let spanX = max(maxX - minX, visionExtent.width * 0.08)
                    let spanY = max(maxY - minY, visionExtent.height * 0.08)
                    let cx = (minX + maxX) * 0.5
                    let cy = (minY + maxY) * 0.5
                    let rx = max(spanX * 0.78, visionExtent.width * 0.06)
                    let ry = max(spanY * 0.78, visionExtent.height * 0.06)
                    faceEllipses.append(FaceEllipse(center: CGPoint(x: cx, y: cy), rx: rx, ry: ry))
                }
            }

            if faceEllipses.isEmpty {
                rawFace = rawSubject
            } else {
                let width = max(Int(visionExtent.width.rounded()), 1)
                let height = max(Int(visionExtent.height.rounded()), 1)
                let colorSpace = CGColorSpaceCreateDeviceGray()
                if let maskContext = CGContext(
                    data: nil,
                    width: width,
                    height: height,
                    bitsPerComponent: 8,
                    bytesPerRow: width,
                    space: colorSpace,
                    bitmapInfo: CGImageAlphaInfo.none.rawValue
                ) {
                    maskContext.setFillColor(gray: 0.0, alpha: 1.0)
                    maskContext.fill(CGRect(x: 0, y: 0, width: width, height: height))
                    maskContext.setFillColor(gray: 1.0, alpha: 1.0)

                    for ellipse in faceEllipses {
                        let localX = ellipse.center.x - visionExtent.origin.x - ellipse.rx
                        let localY = ellipse.center.y - visionExtent.origin.y - ellipse.ry
                        let rect = CGRect(x: localX, y: localY, width: ellipse.rx * 2.0, height: ellipse.ry * 2.0)
                        maskContext.fillEllipse(in: rect)
                    }

                    if let maskCG = maskContext.makeImage() {
                        var faceMask = CIImage(cgImage: maskCG)
                        let featherRadius = max(min(visionExtent.width, visionExtent.height) * 0.022, 4.0)
                        if let blurred = CIFilter(name: "CIGaussianBlur", parameters: [
                            kCIInputImageKey: faceMask.clampedToExtent(),
                            kCIInputRadiusKey: featherRadius
                        ])?.outputImage?.cropped(to: visionExtent) {
                            faceMask = blurred
                        }

                        if let rawSubject {
                            let alignedSubj = MetalFilterEngine.shared.alignImage(rawSubject, to: visionExtent)
                            if let intersected = CIFilter(name: "CIMultiplyCompositing", parameters: [
                                kCIInputImageKey: faceMask,
                                kCIInputBackgroundImageKey: alignedSubj
                            ])?.outputImage?.cropped(to: visionExtent) {
                                faceMask = intersected
                            }
                        }
                        rawFace = faceMask.cropped(to: visionExtent)
                    } else {
                        rawFace = rawSubject
                    }
                } else {
                    rawFace = rawSubject
                }
            }
        }

        let elapsed = Date().timeIntervalSince(vStart)
        let alignedSubj = rawSubject.map { MetalFilterEngine.shared.alignImage($0, to: targetExtent) }
        let alignedFace = rawFace.map { MetalFilterEngine.shared.alignImage($0, to: targetExtent) }
        return (alignedSubj, alignedFace, rawSubject, rawFace, elapsed)
    }

    /// Generates a subject mask CIImage using Apple's Vision framework.
    public func generateSubjectMask(for ciImage: CIImage) -> CIImage? {
        guard let res = try? generateVisionMasks(
            for: ciImage,
            targetExtent: ciImage.extent,
            existingSubjectMask: nil,
            existingFaceMask: nil,
            needSubject: true,
            needFace: false
        ) else {
            return nil
        }
        return res.subject
    }

    /// Generates a face mask CIImage for human and/or pet (dog/cat) faces using Apple's Vision framework.
    /// Intersects the feathered face ellipses with `subjectMask` when available so hair/fur/jawline boundaries are pixel-accurate.
    public func generateFaceMask(for ciImage: CIImage, subjectMask: CIImage?) -> CIImage? {
        guard let res = try? generateVisionMasks(
            for: ciImage,
            targetExtent: ciImage.extent,
            existingSubjectMask: subjectMask,
            existingFaceMask: nil,
            needSubject: subjectMask == nil,
            needFace: true
        ) else {
            return subjectMask
        }
        return res.face
    }

    /// Crops a `CIImage` non-destructively using a normalized top-left `NormalizedRect` and translates origin to `(0, 0)`.
    public nonisolated func applyCrop(_ crop: NormalizedRect?, to ciImage: CIImage) -> CIImage {
        guard let crop, !crop.isFull else { return ciImage }
        let ext = ciImage.extent
        guard !ext.isEmpty, ext.width.isFinite, ext.height.isFinite else { return ciImage }
        let cropCI = crop.toCIImageRect(in: ext)
        guard !cropCI.isEmpty, cropCI.width >= 4, cropCI.height >= 4 else { return ciImage }
        return ciImage
            .cropped(to: cropCI)
            .transformed(by: CGAffineTransform(translationX: -cropCI.origin.x, y: -cropCI.origin.y))
    }

    /// Renders a visual spatial-guide copy of `sourceImage` with ONLY a crisp magenta outline offset just outside
    /// the active mask boundary (or inside when inverted). Combined with placing the clean photo last in the Gemini
    /// request and inward-feathered local Metal blending, this prevents Gemini from painting white cutouts OR leaving
    /// any outline artifacts in the final composite.
    public nonisolated func renderVisualMaskGuideImage(
        for region: CustomMaskRegion,
        over sourceImage: CIImage
    ) -> CIImage? {
        let extent = sourceImage.extent
        guard region.isValid, !extent.isEmpty, extent.width > 1, extent.height > 1 else { return nil }

        // Start from the crisp un-inverted binary shape mask (feather = 0)
        var baseRegion = region
        baseRegion.feather = 0.0
        baseRegion.isInverted = false
        guard let binaryMask = generateCustomRegionMask(for: baseRegion, extent: extent) else { return nil }

        let minSide = min(extent.width, extent.height)
        let pad = max(8.0, min(20.0, minSide * 0.014))
        let strokeW = max(3.0, min(6.0, minSide * 0.0045))

        let clamped = binaryMask.clampedToExtent()
        let ringA: CIImage
        let ringB: CIImage
        if region.isInverted {
            // Inset ring strictly inside the untouched inner region
            ringA = CIFilter(name: "CIMorphologyMinimum", parameters: [
                kCIInputImageKey: clamped,
                kCIInputRadiusKey: pad
            ])?.outputImage?.cropped(to: extent) ?? binaryMask
            ringB = CIFilter(name: "CIMorphologyMinimum", parameters: [
                kCIInputImageKey: clamped,
                kCIInputRadiusKey: pad + strokeW
            ])?.outputImage?.cropped(to: extent) ?? binaryMask
        } else {
            // Outset ring just outside the editable region so local composite alpha is ~0 at the guide line
            ringA = CIFilter(name: "CIMorphologyMaximum", parameters: [
                kCIInputImageKey: clamped,
                kCIInputRadiusKey: pad + strokeW
            ])?.outputImage?.cropped(to: extent) ?? binaryMask
            ringB = CIFilter(name: "CIMorphologyMaximum", parameters: [
                kCIInputImageKey: clamped,
                kCIInputRadiusKey: pad
            ])?.outputImage?.cropped(to: extent) ?? binaryMask
        }

        guard let ringMask = CIFilter(name: "CIDifferenceBlendMode", parameters: [
            kCIInputImageKey: ringA,
            kCIInputBackgroundImageKey: ringB
        ])?.outputImage?.cropped(to: extent) else {
            return nil
        }

        let magentaFill = CIImage(color: CIColor(red: 1.0, green: 0.0, blue: 1.0, alpha: 1.0)).cropped(to: extent)
        return CIFilter(name: "CIBlendWithMask", parameters: [
            kCIInputImageKey: magentaFill,
            kCIInputBackgroundImageKey: sourceImage,
            kCIInputMaskImageKey: ringMask
        ])?.outputImage?.cropped(to: extent)
    }

    /// Public helper for generating a grayscale `CIImage` mask (white = edit, black = keep) from a `CustomMaskRegion`.
    /// Pass `overrideFeather: 0.0` to produce a crisp binary mask, or `nil` to use `region.feather`.
    public nonisolated func renderCustomMaskImage(
        for region: CustomMaskRegion,
        extent: CGRect,
        overrideFeather: Double? = nil
    ) -> CIImage? {
        var effectiveRegion = region
        if let overrideFeather {
            effectiveRegion.feather = overrideFeather
        }
        return generateCustomRegionMask(for: effectiveRegion, extent: extent)
    }

    /// Scale-aligns a Gemini generative output onto `background.extent` and composites it locally on Metal
    /// using `CIBlendWithMask` with an inward-feathered mask so any residual edge artifacts stay outside
    /// the blend zone while preserving 100% original full-resolution pixels outside the selection.
    public nonisolated func compositeMaskedGenerativeImage(
        generated: CIImage,
        over background: CIImage,
        region: CustomMaskRegion
    ) -> CIImage {
        let bgExt = background.extent
        let genExt = generated.extent
        guard region.isValid,
              !bgExt.isEmpty, bgExt.width > 1, bgExt.height > 1,
              !genExt.isEmpty, genExt.width > 1, genExt.height > 1 else {
            return generated
        }

        // Build inward-feathered mask so alpha reaches ~0 right at the drawn perimeter (never leaking onto outset guide ring)
        var rawRegion = region
        rawRegion.feather = 0.0
        guard var maskCI = generateCustomRegionMask(for: rawRegion, extent: bgExt) else {
            return generated
        }
        if region.feather > 0.005 {
            let featherRadius = CGFloat(region.feather) * min(bgExt.width, bgExt.height) * 0.055
            let shapeMinPx = region.shape.isLasso
                ? min(bgExt.width, bgExt.height) * 0.25
                : min(CGFloat(region.rect.width) * bgExt.width, CGFloat(region.rect.height) * bgExt.height)
            let safeErode = min(featherRadius * 0.9, max(2.0, shapeMinPx * 0.28))
            if let eroded = CIFilter(name: "CIMorphologyMinimum", parameters: [
                kCIInputImageKey: maskCI.clampedToExtent(),
                kCIInputRadiusKey: safeErode
            ])?.outputImage?.cropped(to: bgExt) {
                maskCI = eroded
            }
            if let blurred = CIFilter(name: "CIGaussianBlur", parameters: [
                kCIInputImageKey: maskCI.clampedToExtent(),
                kCIInputRadiusKey: max(1.0, featherRadius)
            ])?.outputImage?.cropped(to: bgExt) {
                maskCI = blurred
            }
        }

        // Normalize generated image origin to (0, 0)
        var aligned = generated
        if genExt.origin != .zero {
            aligned = aligned.transformed(by: CGAffineTransform(translationX: -genExt.origin.x, y: -genExt.origin.y))
        }

        // Align generated image dimensions onto background.extent
        let bgAspect = bgExt.width / bgExt.height
        let genAspect = genExt.width / genExt.height
        let aspectDiff = abs(genAspect - bgAspect) / max(0.01, bgAspect)

        if aspectDiff <= 0.03 {
            // Near-identical aspect ratio: stretch exact edge-to-edge so rounding deltas (e.g. 1024x688 vs 1264x848) align 1:1
            let sx = bgExt.width / genExt.width
            let sy = bgExt.height / genExt.height
            aligned = aligned
                .transformed(by: CGAffineTransform(scaleX: sx, y: sy))
                .transformed(by: CGAffineTransform(translationX: bgExt.origin.x, y: bgExt.origin.y))
                .cropped(to: bgExt)
        } else {
            // Distinct aspect ratio: aspect-fill centered so nothing stretches or leaves black bars
            let scale = max(bgExt.width / genExt.width, bgExt.height / genExt.height)
            let scaledW = genExt.width * scale
            let scaledH = genExt.height * scale
            let dx = bgExt.origin.x + (bgExt.width - scaledW) * 0.5
            let dy = bgExt.origin.y + (bgExt.height - scaledH) * 0.5
            aligned = aligned
                .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
                .transformed(by: CGAffineTransform(translationX: dx, y: dy))
                .cropped(to: bgExt)
        }

        guard let blend = CIFilter(name: "CIBlendWithMask", parameters: [
            kCIInputImageKey: aligned,
            kCIInputBackgroundImageKey: background,
            kCIInputMaskImageKey: maskCI
        ])?.outputImage?.cropped(to: bgExt) else {
            return aligned
        }
        return blend
    }

    /// Generates an antialiased, optionally feathered and inverted grayscale `CIImage` mask for a user-drawn
    /// `CustomMaskRegion` (Circle, Oval, Square, Rectangle, or Freehand Lasso).
    private nonisolated func generateCustomRegionMask(for region: CustomMaskRegion, extent: CGRect) -> CIImage? {
        guard region.isValid, !extent.isEmpty, extent.width > 1, extent.height > 1 else { return nil }

        // Render mask at up to 1024px max side (< 3ms on Apple Silicon) and scale smoothly to full extent
        let maxSide: CGFloat = 1024.0
        let scale = min(1.0, maxSide / max(extent.width, extent.height))
        let w = max(16, Int((extent.width * scale).rounded()))
        let h = max(16, Int((extent.height * scale).rounded()))

        let colorSpace = CGColorSpaceCreateDeviceGray()
        guard let ctx = CGContext(
            data: nil,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else {
            return nil
        }

        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)
        ctx.setFillColor(gray: 0.0, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.setFillColor(gray: 1.0, alpha: 1.0)

        let wf = CGFloat(w)
        let hf = CGFloat(h)

        switch region.shape {
        case .circle, .oval:
            let r = region.rect.clamped(minSize: 0.01)
            let cgRect = CGRect(
                x: CGFloat(r.x) * wf,
                y: CGFloat(1.0 - r.y - r.height) * hf,
                width: CGFloat(r.width) * wf,
                height: CGFloat(r.height) * hf
            )
            ctx.fillEllipse(in: cgRect)

        case .square, .rectangle:
            let r = region.rect.clamped(minSize: 0.01)
            let cgRect = CGRect(
                x: CGFloat(r.x) * wf,
                y: CGFloat(1.0 - r.y - r.height) * hf,
                width: CGFloat(r.width) * wf,
                height: CGFloat(r.height) * hf
            )
            ctx.fill(cgRect)

        case .lasso:
            guard region.lassoPoints.count >= 3 else { return nil }
            ctx.beginPath()
            for (idx, pt) in region.lassoPoints.enumerated() {
                let p = CGPoint(x: CGFloat(pt.x) * wf, y: CGFloat(1.0 - pt.y) * hf)
                if idx == 0 {
                    ctx.move(to: p)
                } else {
                    ctx.addLine(to: p)
                }
            }
            ctx.closePath()
            ctx.fillPath()
        }

        guard let maskCG = ctx.makeImage() else { return nil }
        var maskCI = CIImage(cgImage: maskCG)

        if scale < 0.999 || extent.origin != .zero {
            let sx = extent.width / wf
            let sy = extent.height / hf
            maskCI = maskCI
                .transformed(by: CGAffineTransform(scaleX: sx, y: sy))
                .transformed(by: CGAffineTransform(translationX: extent.origin.x, y: extent.origin.y))
                .cropped(to: extent)
        }

        if region.feather > 0.005 {
            let featherRadius = CGFloat(region.feather) * min(extent.width, extent.height) * 0.065
            if let blurred = CIFilter(name: "CIGaussianBlur", parameters: [
                kCIInputImageKey: maskCI.clampedToExtent(),
                kCIInputRadiusKey: max(1.0, featherRadius)
            ])?.outputImage?.cropped(to: extent) {
                maskCI = blurred
            }
        }

        if region.isInverted {
            if let inverted = CIFilter(name: "CIColorInvert", parameters: [
                kCIInputImageKey: maskCI
            ])?.outputImage?.cropped(to: extent) {
                maskCI = inverted
            }
        }

        return maskCI.cropped(to: extent)
    }

    /// Generates a feathered top-half / sky graduated neutral density mask (`target: "top"`).
    /// Full effect (1.0) across the upper sky region tapering smoothly to 0.0 below the horizon band.
    private func generateTopGradientMask(for extent: CGRect) -> CIImage? {
        let topY = extent.origin.y + extent.height * 0.78
        let bottomY = extent.origin.y + extent.height * 0.36
        let midX = extent.midX
        return CIFilter(name: "CILinearGradient", parameters: [
            "inputPoint0": CIVector(x: midX, y: topY),
            "inputColor0": CIColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 1.0),
            "inputPoint1": CIVector(x: midX, y: bottomY),
            "inputColor1": CIColor(red: 0.0, green: 0.0, blue: 0.0, alpha: 1.0)
        ])?.outputImage?.cropped(to: extent)
    }

    /// Computes fast (<5 ms) luminance, shadow/highlight clipping, contrast, and color-cast telemetry
    /// from a downscaled 64x64 sRGB render so Gemma 4 Vision can calibrate numeric filter strengths accurately.
    public nonisolated func analyzePhotoTelemetry(for ciImage: CIImage) -> String? {
        let extent = ciImage.extent
        guard !extent.isEmpty, extent.width.isFinite, extent.height.isFinite, extent.width > 0, extent.height > 0 else {
            return nil
        }

        let targetDim = 64
        let scaleX = CGFloat(targetDim) / extent.width
        let scaleY = CGFloat(targetDim) / extent.height
        let normalized = ciImage
            .transformed(by: CGAffineTransform(translationX: -extent.origin.x, y: -extent.origin.y))
            .transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))

        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        var pixels = [UInt8](repeating: 0, count: targetDim * targetDim * 4)
        let renderRect = CGRect(x: 0, y: 0, width: targetDim, height: targetDim)
        Self.sharedTelemetryCIContext.render(
            normalized,
            toBitmap: &pixels,
            rowBytes: targetDim * 4,
            bounds: renderRect,
            format: .RGBA8,
            colorSpace: colorSpace
        )

        let total = targetDim * targetDim
        var sumR = 0.0, sumG = 0.0, sumB = 0.0, sumLuma = 0.0
        var darkCount = 0, brightCount = 0
        var lumas: [Double] = []
        lumas.reserveCapacity(total)

        for i in 0..<total {
            let r = Double(pixels[i * 4]) / 255.0
            let g = Double(pixels[i * 4 + 1]) / 255.0
            let b = Double(pixels[i * 4 + 2]) / 255.0
            let luma = 0.2126 * r + 0.7152 * g + 0.0722 * b
            sumR += r; sumG += g; sumB += b; sumLuma += luma
            lumas.append(luma)
            if luma < 0.14 { darkCount += 1 }
            if luma > 0.90 { brightCount += 1 }
        }

        lumas.sort()
        let meanLuma = sumLuma / Double(total)
        let meanR = sumR / Double(total)
        let meanG = sumG / Double(total)
        let meanB = sumB / Double(total)
        let p10 = lumas[Int(Double(total) * 0.10)]
        let p90 = lumas[Int(Double(total) * 0.90)]
        let contrastSpread = p90 - p10
        let darkPct = Int((Double(darkCount) * 100.0 / Double(total)).rounded())
        let brightPct = Int((Double(brightCount) * 100.0 / Double(total)).rounded())

        let brightnessLabel: String
        if meanLuma < 0.30 { brightnessLabel = "underexposed/dark" }
        else if meanLuma > 0.70 { brightnessLabel = "overexposed/bright" }
        else { brightnessLabel = "balanced" }

        let contrastLabel: String
        if contrastSpread < 0.38 { contrastLabel = "flat/low" }
        else if contrastSpread > 0.72 { contrastLabel = "high" }
        else { contrastLabel = "moderate" }

        let warmDelta = meanR - meanB
        let greenDelta = meanG - (meanR + meanB) * 0.5
        let castLabel: String
        if warmDelta > 0.07 { castLabel = "warm/yellow" }
        else if warmDelta < -0.07 { castLabel = "cool/blue" }
        else if greenDelta > 0.05 { castLabel = "greenish" }
        else if greenDelta < -0.05 { castLabel = "magenta" }
        else { castLabel = "neutral" }

        return String(
            format: "[Photo Telemetry: brightness=%@ (meanLuma=%.2f), darkShadows=%d%%, brightHighlights=%d%%, contrast=%@, colorCast=%@]",
            brightnessLabel, meanLuma, darkPct, brightPct, contrastLabel, castLabel
        )
    }

    /// Applies an array of `FilterStep` items sequentially on top of `inputImage` and renders
    /// the resulting `NSImage` on the actor's background executor, checking for Swift Task cancellation
    /// between steps and reusing cached Vision masks for `maskSourceID`.
    public func applyAndRender(
        steps: [FilterStep],
        to inputImage: CIImage,
        maskSourceID: UUID? = nil,
        maskSourceImage: CIImage? = nil,
        cropRect: NormalizedRect? = nil,
        promptContext: String = ""
    ) throws -> RenderResult {
        try Task.checkCancellation()

        let renderStart = Date()
        var visionElapsed: Double = 0
        var currentImage = inputImage
        let baseExtent = inputImage.extent
        var appliedNames: [String] = []
        var skippedNames: [String] = []

        let normalizedCrop = (cropRect?.isFull == false) ? cropRect : nil

        // Reset Vision mask cache if rendering a different base photo or crop geometry
        if let maskSourceID, (cachedMaskSourceID != maskSourceID || cachedMaskCropRect != normalizedCrop) {
            cachedMaskSourceID = maskSourceID
            cachedMaskCropRect = normalizedCrop
            cachedSubjectMask = nil
            cachedFaceMask = nil
        }

        // Active Nano Banana 3 depth map (cropped cleanly if a post-NB3 crop is active)
        let activeDepthMap: CIImage? = resolvedDepthMap(for: maskSourceID, cropRect: normalizedCrop)

        // Pre-scan whether any step in this render chain requires a face mask so subject+face share 1 Vision pass
        let needsVisionFaceInChain = steps.contains {
            $0.isEnabled && $0.objectMask == nil && $0.depthMask == nil && $0.customMask == nil
                && FilterStep.unwrapInvertedTarget($0.target).baseTarget == "face"
        }

        // Local fallback raw mask cache when no persistent maskSourceID is passed
        var localRawSubjectMask: CIImage? = (maskSourceID != nil) ? cachedSubjectMask : nil
        var localRawFaceMask: CIImage? = (maskSourceID != nil) ? cachedFaceMask : nil
        var alignedSubjectMask: CIImage? = localRawSubjectMask.map { MetalFilterEngine.shared.alignImage($0, to: baseExtent) }
        var alignedFaceMask: CIImage? = localRawFaceMask.map { MetalFilterEngine.shared.alignImage($0, to: baseExtent) }

        for step in steps {
            try Task.checkCancellation()

            // Skip disabled filters
            guard step.isEnabled else {
                continue
            }

            guard let canonicalName = resolveCanonicalFilterName(step.filterName) else {
                skippedNames.append(step.filterName)
                continue
            }

            let isMetalCustom = MetalFilterEngine.shared.isCustomFilter(canonicalName)
            var ciParams: [String: Any] = [:]
            var filtered: CIImage

            if isMetalCustom {
                guard let metalOut = MetalFilterEngine.shared.apply(
                    filterName: canonicalName,
                    parameters: step.parameters,
                    to: currentImage,
                    extent: baseExtent,
                    depthMap: activeDepthMap
                ) else {
                    skippedNames.append(canonicalName)
                    continue
                }
                filtered = metalOut.cropped(to: baseExtent)
            } else {
                let takesInputImage: Bool
                if let cached = Self.schemaCache.schema(forCanonicalName: canonicalName) {
                    takesInputImage = cached.takesInputImage
                } else if let probe = CIFilter(name: canonicalName) {
                    takesInputImage = probe.inputKeys.contains(kCIInputImageKey)
                } else {
                    takesInputImage = false
                }
                guard takesInputImage else {
                    skippedNames.append(step.filterName)
                    continue
                }
                ciParams = resolveParameters(step.parameters, forFilterNamed: canonicalName, imageExtent: baseExtent)
                let needsEdgeClamp = canonicalName.contains("Blur") ||
                    canonicalName.contains("Tile") ||
                    canonicalName.contains("Kaleidoscope") ||
                    canonicalName.contains("Bloom") ||
                    canonicalName.contains("Gloom") ||
                    canonicalName.contains("Convolution")

                let sourceForStep = needsEdgeClamp ? currentImage.clampedToExtent() : currentImage
                filtered = sourceForStep.applyingFilter(canonicalName, parameters: ciParams)

                if filtered.extent.isInfinite || needsEdgeClamp {
                    filtered = filtered.cropped(to: baseExtent)
                } else if filtered.extent.isEmpty {
                    skippedNames.append(canonicalName)
                    continue
                }
            }

            // Optional universal per-step opacity/mix (0.0...1.0) so even zero-parameter photo effects can be blended subtly
            let stepOpacity: Double = {
                for (k, v) in step.parameters {
                    let lk = k.lowercased()
                    if (lk == "opacity" || lk == "inputopacity"), let d = v.doubleValue {
                        return min(max(d, 0.0), 1.0)
                    }
                }
                return 1.0
            }()
            if stepOpacity < 0.999 {
                if stepOpacity <= 0.001 {
                    filtered = currentImage
                } else if let mixed = CIFilter(name: "CIDissolveTransition", parameters: [
                    kCIInputImageKey: currentImage,
                    kCIInputTargetImageKey: filtered,
                    kCIInputTimeKey: stepOpacity
                ])?.outputImage?.cropped(to: baseExtent) {
                    filtered = mixed
                }
            }

            // Apply target scope masking if requested (NB3 object mask, NB3 depth band, custom drawn shape/lasso, top/sky, pure-GPU luma/color masks, or Vision)
            let (baseTarget, targetIsInverted) = FilterStep.unwrapInvertedTarget(step.target)

            if let objMask = step.objectMask, objMask.isValid,
               let cachedObj = resolvedObjectMask(id: objMask.objectID, sourceID: maskSourceID, cropRect: normalizedCrop) {
                let preparedMask = prepareObjectMask(
                    baseMask: cachedObj,
                    feather: objMask.feather,
                    isInverted: objMask.isInverted,
                    extent: baseExtent
                )
                if let blended = compositeFiltered(
                    filtered,
                    over: currentImage,
                    mask: preparedMask,
                    canonicalName: canonicalName,
                    ciParams: ciParams,
                    extent: baseExtent,
                    isNegativeMask: objMask.isInverted
                ) {
                    currentImage = blended
                    appliedNames.append("\(canonicalName) (\(objMask.badgeLabel.lowercased()))")
                    continue
                }
            } else if baseTarget.hasPrefix("object:"),
                      let cachedObj = resolvedObjectMask(id: baseTarget, sourceID: maskSourceID, cropRect: normalizedCrop) {
                let preparedMask = prepareObjectMask(
                    baseMask: cachedObj,
                    feather: 0.08,
                    isInverted: targetIsInverted,
                    extent: baseExtent
                )
                if let blended = compositeFiltered(
                    filtered,
                    over: currentImage,
                    mask: preparedMask,
                    canonicalName: canonicalName,
                    ciParams: ciParams,
                    extent: baseExtent,
                    isNegativeMask: targetIsInverted
                ) {
                    currentImage = blended
                    appliedNames.append("\(canonicalName) (\(step.target))")
                    continue
                }
            } else if let depthRange = Self.resolvedDepthMask(for: step.target, explicit: step.depthMask),
               let activeDepthMap,
               let depthBandMask = MetalFilterEngine.shared.generateDepthRangeMask(
                   depthMap: activeDepthMap,
                   range: depthRange,
                   extent: baseExtent
               ) {
                if let blended = compositeFiltered(
                    filtered,
                    over: currentImage,
                    mask: depthBandMask,
                    canonicalName: canonicalName,
                    ciParams: ciParams,
                    extent: baseExtent,
                    isNegativeMask: depthRange.isInverted
                ) {
                    currentImage = blended
                    appliedNames.append("\(canonicalName) (\(depthRange.badgeLabel.lowercased()))")
                    continue
                }
            } else if let customMask = step.customMask, customMask.isValid {
                if let regionMask = generateCustomRegionMask(for: customMask, extent: baseExtent),
                   let blended = compositeFiltered(
                       filtered,
                       over: currentImage,
                       mask: regionMask,
                       canonicalName: canonicalName,
                       ciParams: ciParams,
                       extent: baseExtent,
                       isNegativeMask: customMask.isInverted
                   ) {
                    currentImage = blended
                    appliedNames.append("\(canonicalName) (\(customMask.badgeLabel.lowercased()))")
                    continue
                }
            } else if baseTarget == "top" {
                if var topMask = generateTopGradientMask(for: baseExtent) {
                    if targetIsInverted {
                        topMask = invertGrayscaleMask(topMask, extent: baseExtent)
                    }
                    if let blended = compositeFiltered(
                        filtered,
                        over: currentImage,
                        mask: topMask,
                        canonicalName: canonicalName,
                        ciParams: ciParams,
                        extent: baseExtent,
                        isNegativeMask: targetIsInverted
                    ) {
                        currentImage = blended
                        appliedNames.append("\(canonicalName) (\(step.target))")
                        continue
                    }
                }
            } else if MetalFilterEngine.shared.isGPUMaskTarget(baseTarget) {
                if var gpuMask = MetalFilterEngine.shared.generateGPUMask(
                    for: baseTarget,
                    image: currentImage,
                    extent: baseExtent
                ) {
                    if targetIsInverted {
                        gpuMask = invertGrayscaleMask(gpuMask, extent: baseExtent)
                    }
                    if let blended = compositeFiltered(
                        filtered,
                        over: currentImage,
                        mask: gpuMask,
                        canonicalName: canonicalName,
                        ciParams: ciParams,
                        extent: baseExtent,
                        isNegativeMask: targetIsInverted
                    ) {
                        currentImage = blended
                        appliedNames.append("\(canonicalName) (\(step.target))")
                        continue
                    }
                }
            } else if baseTarget == "subject" || baseTarget == "background" || baseTarget == "face" {
                let visionInput = maskSourceImage ?? currentImage
                let needFaceNow = (baseTarget == "face") || needsVisionFaceInChain
                let masks = try generateVisionMasks(
                    for: visionInput,
                    targetExtent: baseExtent,
                    existingSubjectMask: localRawSubjectMask,
                    existingFaceMask: localRawFaceMask,
                    needSubject: true,
                    needFace: needFaceNow
                )
                visionElapsed += masks.elapsedSec
                localRawSubjectMask = masks.rawSubject
                localRawFaceMask = masks.rawFace
                alignedSubjectMask = masks.subject
                alignedFaceMask = masks.face
                if maskSourceID != nil {
                    cachedSubjectMask = masks.rawSubject
                    cachedFaceMask = masks.rawFace
                }

                let activeMask = (baseTarget == "face") ? alignedFaceMask : alignedSubjectMask
                let effectiveIsOutside = (baseTarget == "background") ? !targetIsInverted : targetIsInverted

                if let mask = activeMask {
                    let effectiveMask = effectiveIsOutside ? invertGrayscaleMask(mask, extent: baseExtent) : mask
                    if let blended = compositeFiltered(
                        filtered,
                        over: currentImage,
                        mask: effectiveMask,
                        canonicalName: canonicalName,
                        ciParams: ciParams,
                        extent: baseExtent,
                        isNegativeMask: effectiveIsOutside
                    ) {
                        currentImage = blended
                        appliedNames.append("\(canonicalName) (\(step.target))")
                        continue
                    }
                }
            }

            // Default full-frame application
            currentImage = filtered
            appliedNames.append(canonicalName)
        }

        try Task.checkCancellation()
        let renderedCGImage = renderCGImage(from: currentImage)
        try Task.checkCancellation()

        let totalRenderElapsed = Date().timeIntervalSince(renderStart)
        let gpuElapsed = max(0.001, totalRenderElapsed - visionElapsed)

        return RenderResult(
            image: currentImage,
            cgImage: renderedCGImage,
            appliedNames: appliedNames,
            skippedNames: skippedNames,
            visionLatencySec: visionElapsed,
            gpuLatencySec: gpuElapsed
        )
    }

    /// Renders a pro darkroom rubylith mask overlay (Icon Vermilion `#E8452C` @ 42% alpha) over `displayImage`
    /// for visual inspection of any Vision (`subject`, `background`, `face`), gradient (`top`), or pure-GPU
    /// (`highlights`, `shadows`, `color:<band>`) target mask.
    public func renderMaskOverlayCGImage(
        for target: String,
        over displayImage: CIImage,
        maskSourceID: UUID? = nil,
        maskSourceImage: CIImage? = nil,
        cropRect: NormalizedRect? = nil,
        customMask: CustomMaskRegion? = nil,
        depthMask: DepthRangeMask? = nil,
        objectMask: ObjectLayerMask? = nil,
        showDepthHeatmap: Bool = false
    ) -> CGImage? {
        let extent = displayImage.extent
        guard !extent.isEmpty else { return nil }

        let normalizedCrop = (cropRect?.isFull == false) ? cropRect : nil
        if let maskSourceID, (cachedMaskSourceID != maskSourceID || cachedMaskCropRect != normalizedCrop) {
            cachedMaskSourceID = maskSourceID
            cachedMaskCropRect = normalizedCrop
            cachedSubjectMask = nil
            cachedFaceMask = nil
        }

        let activeDepthMap: CIImage? = resolvedDepthMap(for: maskSourceID, cropRect: normalizedCrop)

        // Full cinema depth heatmap preview when inspecting the raw NB3 depth geometry
        if (showDepthHeatmap || target == "depth:map"),
           let activeDepthMap,
           let heatmap = MetalFilterEngine.shared.renderDepthHeatmap(depthMap: activeDepthMap, extent: extent) {
            return renderCGImage(from: heatmap)
        }

        let visionInput = maskSourceImage ?? displayImage
        let existingSubj = (maskSourceID != nil) ? cachedSubjectMask : nil
        let existingFace = (maskSourceID != nil) ? cachedFaceMask : nil
        var maskImage: CIImage?
        let (baseTarget, targetIsInverted) = FilterStep.unwrapInvertedTarget(target)

        if let objMask = objectMask, objMask.isValid,
           let cachedObj = resolvedObjectMask(id: objMask.objectID, sourceID: maskSourceID, cropRect: normalizedCrop) {
            maskImage = prepareObjectMask(
                baseMask: cachedObj,
                feather: objMask.feather,
                isInverted: objMask.isInverted,
                extent: extent
            )
        } else if baseTarget.hasPrefix("object:"),
                  let cachedObj = resolvedObjectMask(id: baseTarget, sourceID: maskSourceID, cropRect: normalizedCrop) {
            maskImage = prepareObjectMask(
                baseMask: cachedObj,
                feather: 0.08,
                isInverted: targetIsInverted,
                extent: extent
            )
        } else if let resolvedDepth = Self.resolvedDepthMask(for: target, explicit: depthMask),
           let activeDepthMap {
            maskImage = MetalFilterEngine.shared.generateDepthRangeMask(
                depthMap: activeDepthMap,
                range: resolvedDepth,
                extent: extent
            )
        } else if let customMask, customMask.isValid {
            maskImage = generateCustomRegionMask(for: customMask, extent: extent)
        } else {
            switch baseTarget {
            case "top":
                maskImage = generateTopGradientMask(for: extent)
                if targetIsInverted, let m = maskImage {
                    maskImage = invertGrayscaleMask(m, extent: extent)
                }
            case "subject":
                if let res = try? generateVisionMasks(
                    for: visionInput,
                    targetExtent: extent,
                    existingSubjectMask: existingSubj,
                    existingFaceMask: existingFace,
                    needSubject: true,
                    needFace: false
                ) {
                    if maskSourceID != nil {
                        cachedSubjectMask = res.rawSubject
                    }
                    if let subj = res.subject {
                        maskImage = targetIsInverted ? invertGrayscaleMask(subj, extent: extent) : subj
                    }
                }
            case "background":
                if let res = try? generateVisionMasks(
                    for: visionInput,
                    targetExtent: extent,
                    existingSubjectMask: existingSubj,
                    existingFaceMask: existingFace,
                    needSubject: true,
                    needFace: false
                ) {
                    if maskSourceID != nil {
                        cachedSubjectMask = res.rawSubject
                    }
                    if let subj = res.subject {
                        maskImage = targetIsInverted ? subj : invertGrayscaleMask(subj, extent: extent)
                    }
                }
            case "face":
                if let res = try? generateVisionMasks(
                    for: visionInput,
                    targetExtent: extent,
                    existingSubjectMask: existingSubj,
                    existingFaceMask: existingFace,
                    needSubject: true,
                    needFace: true
                ) {
                    if maskSourceID != nil {
                        cachedSubjectMask = res.rawSubject
                        cachedFaceMask = res.rawFace
                    }
                    if let face = res.face {
                        maskImage = targetIsInverted ? invertGrayscaleMask(face, extent: extent) : face
                    }
                }
            default:
                if MetalFilterEngine.shared.isGPUMaskTarget(baseTarget) {
                    if let gpu = MetalFilterEngine.shared.generateGPUMask(
                        for: baseTarget,
                        image: displayImage,
                        extent: extent
                    ) {
                        maskImage = targetIsInverted ? invertGrayscaleMask(gpu, extent: extent) : gpu
                    }
                }
            }
        }

        guard var rawMask = maskImage else { return nil }
        if rawMask.extent != extent {
            let sx = extent.width / max(rawMask.extent.width, 1)
            let sy = extent.height / max(rawMask.extent.height, 1)
            rawMask = rawMask
                .transformed(by: CGAffineTransform(translationX: -rawMask.extent.origin.x, y: -rawMask.extent.origin.y))
                .transformed(by: CGAffineTransform(scaleX: sx, y: sy))
                .transformed(by: CGAffineTransform(translationX: extent.origin.x, y: extent.origin.y))
                .cropped(to: extent)
        }

        // Slightly dim unselected area so the selected rubylith region pops clearly
        let dimmedBase = displayImage.applyingFilter("CIExposureAdjust", parameters: [
            kCIInputEVKey: -0.45
        ]).cropped(to: extent)

        // Icon Vermilion rubylith tint (#E8452C) over the masked region
        let vermilionTint = CIImage(color: CIColor(red: 0.91, green: 0.27, blue: 0.17, alpha: 0.44))
            .cropped(to: extent)
            .composited(over: displayImage)
            .cropped(to: extent)

        guard let blended = CIFilter(name: "CIBlendWithMask", parameters: [
            kCIInputImageKey: vermilionTint,
            kCIInputBackgroundImageKey: dimmedBase,
            kCIInputMaskImageKey: rawMask
        ])?.outputImage?.cropped(to: extent) else {
            return nil
        }

        return renderCGImage(from: blended)
    }

    /// Renders a `CIImage` into a platform-neutral `CGImage`.
    public func renderCGImage(from ciImage: CIImage) -> CGImage? {
        let targetExtent = ciImage.extent.isInfinite
            ? CGRect(x: 0, y: 0, width: 1024, height: 1024)
            : ciImage.extent

        guard !targetExtent.isEmpty else {
            return nil
        }
        return context.createCGImage(ciImage, from: targetExtent)
    }
}
