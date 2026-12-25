import CoreImage
import Foundation

/// Pure-GPU Metal & 3D LUT Studio Engine (Zero Apple ML).
/// Provides 5 pro-grade non-destructive studio filters (`HSLAdjust`, `SplitTone`, `FilmGrain`, `Dehaze`, `ApplyLUT`)
/// and pure-GPU parametric masks (`highlights`, `shadows`, `color:<band>`) rendered natively inside Core Image's Metal graph.
final class MetalFilterEngine: @unchecked Sendable {
    static let shared = MetalFilterEngine()

    static let customFilterNames: [String] = [
        "HSLAdjust",
        "SplitTone",
        "FilmGrain",
        "Dehaze",
        "ApplyLUT",
        "TiltShift",
        "DirectionalLight",
        "PerspectiveTilt",
        "DepthBokeh"
    ]

    static let customFilterSet: Set<String> = Set(customFilterNames)

    static let hslChannels: [String] = [
        "reds", "oranges", "yellows", "greens", "cyans", "blues", "purples", "magentas"
    ]

    static let lutNames: [String] = [
        "CinemaPrint", "EmeraldPrint", "Tungsten800", "WarmPortrait400", "SilverMono400", "TealOrangePro"
    ]

    static let gpuMaskTargets: [String] = [
        "highlights", "shadows",
        "color:red", "color:orange", "color:yellow", "color:green", "color:cyan", "color:blue", "color:purple"
    ]

    static let gpuMaskTargetSet: Set<String> = Set(gpuMaskTargets)

    // Precompiled Metal Core Image color kernels
    private let hslKernel: CIColorKernel?
    private let splitToneKernel: CIColorKernel?
    private let filmGrainKernel: CIColorKernel?
    private let halationKernel: CIColorKernel?
    private let dehazeKernel: CIColorKernel?
    private let lumaMaskKernel: CIColorKernel?
    private let colorRangeMaskKernel: CIColorKernel?
    private let tiltShiftMaskKernel: CIColorKernel?
    private let directionalLightKernel: CIColorKernel?
    private let depthDecodeNormalizedKernel: CIColorKernel?
    private let depthRangeMaskKernel: CIColorKernel?
    private let depthHeatmapPreviewKernel: CIColorKernel?
    private let depthCoCMaskKernel: CIColorKernel?
    private let objectColorExtractKernel: CIColorKernel?
    private let objectWhiteMaskExtractKernel: CIColorKernel?

    // Cached 32x32x32 3D cinema film LUT data blobs
    private let lutDataByName: [String: Data]
    private let lutDimension: Int = 32
    private let srgbColorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    private init() {
        let libData = Self.loadMetalLibraryData()
        if let libData {
            self.hslKernel = try? CIColorKernel(functionName: "hslAdjust", fromMetalLibraryData: libData)
            self.splitToneKernel = try? CIColorKernel(functionName: "splitTone", fromMetalLibraryData: libData)
            self.filmGrainKernel = try? CIColorKernel(functionName: "filmGrain", fromMetalLibraryData: libData)
            self.halationKernel = try? CIColorKernel(functionName: "halationExtract", fromMetalLibraryData: libData)
            self.dehazeKernel = try? CIColorKernel(functionName: "dehazeClarity", fromMetalLibraryData: libData)
            self.lumaMaskKernel = try? CIColorKernel(functionName: "lumaRangeMask", fromMetalLibraryData: libData)
            self.colorRangeMaskKernel = try? CIColorKernel(functionName: "colorRangeMask", fromMetalLibraryData: libData)
            self.tiltShiftMaskKernel = try? CIColorKernel(functionName: "tiltShiftMask", fromMetalLibraryData: libData)
            self.directionalLightKernel = try? CIColorKernel(functionName: "directionalLight", fromMetalLibraryData: libData)
            self.depthDecodeNormalizedKernel = try? CIColorKernel(functionName: "depthDecodeNormalized", fromMetalLibraryData: libData)
            self.depthRangeMaskKernel = try? CIColorKernel(functionName: "depthRangeMask", fromMetalLibraryData: libData)
            self.depthHeatmapPreviewKernel = try? CIColorKernel(functionName: "depthHeatmapPreview", fromMetalLibraryData: libData)
            self.depthCoCMaskKernel = try? CIColorKernel(functionName: "depthCoCMask", fromMetalLibraryData: libData)
            self.objectColorExtractKernel = try? CIColorKernel(functionName: "objectColorExtract", fromMetalLibraryData: libData)
            self.objectWhiteMaskExtractKernel = try? CIColorKernel(functionName: "objectWhiteMaskExtract", fromMetalLibraryData: libData)
        } else {
            self.hslKernel = nil
            self.splitToneKernel = nil
            self.filmGrainKernel = nil
            self.halationKernel = nil
            self.dehazeKernel = nil
            self.lumaMaskKernel = nil
            self.colorRangeMaskKernel = nil
            self.tiltShiftMaskKernel = nil
            self.directionalLightKernel = nil
            self.depthDecodeNormalizedKernel = nil
            self.depthRangeMaskKernel = nil
            self.depthHeatmapPreviewKernel = nil
            self.depthCoCMaskKernel = nil
            self.objectColorExtractKernel = nil
            self.objectWhiteMaskExtractKernel = nil
        }

        var luts: [String: Data] = [:]
        for name in Self.lutNames {
            luts[name] = Self.generateCinemaLUT(named: name, size: 32)
        }
        self.lutDataByName = luts
    }

    private static func loadMetalLibraryData() -> Data? {
        var candidates: [URL] = []
        if let bundled = Bundle.main.url(forResource: "PromptRoomKernels", withExtension: "metallib") {
            candidates.append(bundled)
        }
        if let devRoot = ProcessInfo.processInfo.environment["PROMPTROOM_DEV_ROOT"], !devRoot.isEmpty {
            candidates.append(URL(fileURLWithPath: "\(devRoot)/Resources/PromptRoomKernels.metallib"))
            candidates.append(URL(fileURLWithPath: "\(devRoot)/macApp/Resources/PromptRoomKernels.metallib"))
        }
        for url in candidates {
            if let data = try? Data(contentsOf: url), !data.isEmpty {
                return data
            }
        }
        return nil
    }

    // MARK: - Catalog & Metadata

    func isCustomFilter(_ name: String) -> Bool {
        Self.customFilterSet.contains(name)
    }

    func isGPUMaskTarget(_ target: String) -> Bool {
        Self.gpuMaskTargetSet.contains(target)
    }

    func catalogItems() -> [CoreImageProcessor.CatalogFilterItem] {
        [
            CoreImageProcessor.CatalogFilterItem(
                id: "HSLAdjust",
                filterName: "HSLAdjust",
                displayName: "Selective HSL Mixer",
                category: "Metal Pro",
                abstract: "Adjusts Hue, Saturation, and Luminance selectively for a single color band (reds, oranges, yellows, greens, cyans, blues, purples, magentas)."
            ),
            CoreImageProcessor.CatalogFilterItem(
                id: "SplitTone",
                filterName: "SplitTone",
                displayName: "Split Toning",
                category: "Metal Pro",
                abstract: "Independently tints shadows and highlights with smooth cinematic rolloff and balance control."
            ),
            CoreImageProcessor.CatalogFilterItem(
                id: "FilmGrain",
                filterName: "FilmGrain",
                displayName: "35mm Film Grain & Halation",
                category: "Metal Pro",
                abstract: "Adds luminance-weighted silver-halide film grain and optional tungsten-style red highlight halation."
            ),
            CoreImageProcessor.CatalogFilterItem(
                id: "Dehaze",
                filterName: "Dehaze",
                displayName: "Atmospheric Dehaze & Clarity",
                category: "Metal Pro",
                abstract: "Removes atmospheric haze (or adds dreamy mist) via Dark-Channel Prior math with midtone micro-contrast clarity."
            ),
            CoreImageProcessor.CatalogFilterItem(
                id: "ApplyLUT",
                filterName: "ApplyLUT",
                displayName: "Cinema 3D Film LUT",
                category: "Metal Pro",
                abstract: "Applies a calibrated 32³ cinema film-stock 3D LUT (CinemaPrint, EmeraldPrint, Tungsten800, WarmPortrait400, SilverMono400, TealOrangePro)."
            ),
            CoreImageProcessor.CatalogFilterItem(
                id: "TiltShift",
                filterName: "TiltShift",
                displayName: "Tilt-Shift Focal Plane",
                category: "Spatial Metal",
                abstract: "Creates a tilted optical focal band that stays tack-sharp while smoothly defocusing foreground and background."
            ),
            CoreImageProcessor.CatalogFilterItem(
                id: "DirectionalLight",
                filterName: "DirectionalLight",
                displayName: "3D Directional Key Light",
                category: "Spatial Metal",
                abstract: "Casts a warm or cool directional key light with subtle 3D surface-normal relief sculpting and natural opposite-side shadow modeling."
            ),
            CoreImageProcessor.CatalogFilterItem(
                id: "PerspectiveTilt",
                filterName: "PerspectiveTilt",
                displayName: "3D Perspective & Keystone",
                category: "Spatial Metal",
                abstract: "Corrects leaning architectural verticals, adjusts horizontal plane tilt, or straightens horizons with automatic edge-to-edge crop."
            ),
            CoreImageProcessor.CatalogFilterItem(
                id: "DepthBokeh",
                filterName: "DepthBokeh",
                displayName: "3D Depth Focus & Bokeh",
                category: "Spatial Metal",
                abstract: "Uses a cached Nano Banana 3 depth map for continuous optical rack-focus blur across foreground and background planes."
            )
        ]
    }

    func defaultParameters(for filterName: String) -> [String: ScalarValue] {
        switch filterName {
        case "HSLAdjust":
            return [
                "channel": .string("blues"),
                "hue": .number(0.0),
                "saturation": .number(0.25),
                "luminance": .number(-0.15)
            ]
        case "SplitTone":
            return [
                "shadowHue": .number(210.0),
                "shadowSat": .number(0.22),
                "highlightHue": .number(40.0),
                "highlightSat": .number(0.20),
                "balance": .number(0.0)
            ]
        case "FilmGrain":
            return [
                "amount": .number(0.28),
                "size": .number(1.2),
                "halation": .number(0.0)
            ]
        case "Dehaze":
            return [
                "amount": .number(0.40),
                "clarity": .number(0.20)
            ]
        case "ApplyLUT":
            return [
                "lut": .string("CinemaPrint"),
                "intensity": .number(0.75)
            ]
        case "TiltShift":
            return [
                "radius": .number(14.0),
                "focusY": .number(0.50),
                "bandWidth": .number(0.22),
                "angle": .number(0.0)
            ]
        case "DirectionalLight":
            return [
                "lightX": .number(0.15),
                "lightY": .number(0.85),
                "intensity": .number(0.55),
                "warmth": .number(0.45),
                "spread": .number(0.85),
                "relief": .number(0.35)
            ]
        case "PerspectiveTilt":
            return [
                "vertical": .number(0.14),
                "horizontal": .number(0.0),
                "rotateDeg": .number(0.0)
            ]
        case "DepthBokeh":
            return [
                "focusDepth": .number(0.18),
                "aperture": .number(1.8),
                "focusBand": .number(0.12),
                "radius": .number(16.0)
            ]
        default:
            return [:]
        }
    }

    func validParameterKeys(for filterName: String) -> [String] {
        switch filterName {
        case "HSLAdjust":
            return ["channel", "hue", "luminance", "opacity", "saturation"]
        case "SplitTone":
            return ["balance", "highlightHue", "highlightSat", "opacity", "shadowHue", "shadowSat"]
        case "FilmGrain":
            return ["amount", "halation", "opacity", "size"]
        case "Dehaze":
            return ["amount", "clarity", "opacity"]
        case "ApplyLUT":
            return ["intensity", "lut", "opacity"]
        case "TiltShift":
            return ["angle", "bandWidth", "focusY", "opacity", "radius"]
        case "DirectionalLight":
            return ["intensity", "lightX", "lightY", "opacity", "relief", "spread", "warmth"]
        case "PerspectiveTilt":
            return ["horizontal", "opacity", "rotateDeg", "vertical"]
        case "DepthBokeh":
            return ["aperture", "focusBand", "focusDepth", "opacity", "radius"]
        default:
            return ["opacity"]
        }
    }

    func parameterInfo(for filterName: String, parameterKey: String) -> CoreImageProcessor.ParameterInfo {
        let key = parameterKey.lowercased()
        if key == "opacity" {
            return .init(displayName: "Opacity", sliderMin: 0.0, sliderMax: 1.0, defaultValue: 1.0)
        }
        switch filterName {
        case "HSLAdjust":
            switch key {
            case "channel":
                return .init(displayName: "Color Band", sliderMin: 0, sliderMax: 1, defaultValue: 0, stringOptions: Self.hslChannels)
            case "hue":
                return .init(displayName: "Hue (°)", sliderMin: -180.0, sliderMax: 180.0, defaultValue: 0.0)
            case "saturation":
                return .init(displayName: "Saturation", sliderMin: -1.0, sliderMax: 1.0, defaultValue: 0.0)
            case "luminance":
                return .init(displayName: "Luminance", sliderMin: -1.0, sliderMax: 1.0, defaultValue: 0.0)
            default: break
            }
        case "SplitTone":
            switch key {
            case "shadowhue":
                return .init(displayName: "Shadow Hue", sliderMin: 0.0, sliderMax: 360.0, defaultValue: 210.0)
            case "shadowsat":
                return .init(displayName: "Shadow Sat", sliderMin: 0.0, sliderMax: 1.0, defaultValue: 0.0)
            case "highlighthue":
                return .init(displayName: "Highlight Hue", sliderMin: 0.0, sliderMax: 360.0, defaultValue: 40.0)
            case "highlightsat":
                return .init(displayName: "Highlight Sat", sliderMin: 0.0, sliderMax: 1.0, defaultValue: 0.0)
            case "balance":
                return .init(displayName: "Balance", sliderMin: -1.0, sliderMax: 1.0, defaultValue: 0.0)
            default: break
            }
        case "FilmGrain":
            switch key {
            case "amount":
                return .init(displayName: "Grain Amount", sliderMin: 0.0, sliderMax: 1.0, defaultValue: 0.25)
            case "size":
                return .init(displayName: "Grain Size", sliderMin: 0.5, sliderMax: 3.0, defaultValue: 1.2)
            case "halation":
                return .init(displayName: "Halation", sliderMin: 0.0, sliderMax: 1.0, defaultValue: 0.0)
            default: break
            }
        case "Dehaze":
            switch key {
            case "amount":
                return .init(displayName: "Dehaze", sliderMin: -1.0, sliderMax: 1.0, defaultValue: 0.0)
            case "clarity":
                return .init(displayName: "Clarity", sliderMin: -1.0, sliderMax: 1.0, defaultValue: 0.0)
            default: break
            }
        case "ApplyLUT":
            switch key {
            case "lut":
                return .init(displayName: "Film Stock", sliderMin: 0, sliderMax: 1, defaultValue: 0, stringOptions: Self.lutNames)
            case "intensity":
                return .init(displayName: "Intensity", sliderMin: 0.0, sliderMax: 1.0, defaultValue: 0.75)
            default: break
            }
        case "TiltShift":
            switch key {
            case "radius":
                return .init(displayName: "Blur Radius", sliderMin: 2.0, sliderMax: 30.0, defaultValue: 14.0)
            case "focusy":
                return .init(displayName: "Focus Y", sliderMin: 0.0, sliderMax: 1.0, defaultValue: 0.50)
            case "bandwidth":
                return .init(displayName: "Band Width", sliderMin: 0.05, sliderMax: 0.60, defaultValue: 0.22)
            case "angle":
                return .init(displayName: "Tilt Angle", sliderMin: -90.0, sliderMax: 90.0, defaultValue: 0.0)
            default: break
            }
        case "DirectionalLight":
            switch key {
            case "lightx":
                return .init(displayName: "Light X", sliderMin: 0.0, sliderMax: 1.0, defaultValue: 0.15)
            case "lighty":
                return .init(displayName: "Light Y", sliderMin: 0.0, sliderMax: 1.0, defaultValue: 0.85)
            case "intensity":
                return .init(displayName: "Intensity", sliderMin: 0.0, sliderMax: 1.0, defaultValue: 0.55)
            case "warmth":
                return .init(displayName: "Warmth", sliderMin: -1.0, sliderMax: 1.0, defaultValue: 0.45)
            case "spread":
                return .init(displayName: "Spread", sliderMin: 0.20, sliderMax: 1.50, defaultValue: 0.85)
            case "relief":
                return .init(displayName: "3D Relief", sliderMin: 0.0, sliderMax: 1.0, defaultValue: 0.35)
            default: break
            }
        case "PerspectiveTilt":
            switch key {
            case "vertical":
                return .init(displayName: "Vertical", sliderMin: -0.40, sliderMax: 0.40, defaultValue: 0.0)
            case "horizontal":
                return .init(displayName: "Horizontal", sliderMin: -0.40, sliderMax: 0.40, defaultValue: 0.0)
            case "rotatedeg":
                return .init(displayName: "Rotate (°)", sliderMin: -25.0, sliderMax: 25.0, defaultValue: 0.0)
            default: break
            }
        case "DepthBokeh":
            switch key {
            case "focusdepth":
                return .init(displayName: "Focus Depth", sliderMin: 0.0, sliderMax: 1.0, defaultValue: 0.18)
            case "aperture":
                return .init(displayName: "Aperture Boost", sliderMin: 0.4, sliderMax: 4.0, defaultValue: 1.8)
            case "focusband":
                return .init(displayName: "Focus Width", sliderMin: 0.02, sliderMax: 0.40, defaultValue: 0.12)
            case "radius":
                return .init(displayName: "Max Blur", sliderMin: 2.0, sliderMax: 32.0, defaultValue: 16.0)
            default: break
            }
        default:
            break
        }
        return .init(displayName: parameterKey, sliderMin: 0.0, sliderMax: 1.0, defaultValue: 0.0)
    }

    func validateStepSchema(_ step: FilterStep) -> (cleanedStep: FilterStep, schemaErrors: [String]) {
        let allowed = Set(validParameterKeys(for: step.filterName))
        var cleaned: [String: ScalarValue] = [:]
        var errors: [String] = []

        for (k, v) in step.parameters {
            guard allowed.contains(k) else {
                errors.append("Parameter '\(k)' is not valid for \(step.filterName). Valid: \(allowed.sorted().joined(separator: ", ")).")
                continue
            }
            let info = parameterInfo(for: step.filterName, parameterKey: k)
            switch v {
            case .number(let num):
                let clamped = min(max(num, info.sliderMin), info.sliderMax)
                if clamped != num {
                    errors.append("\(step.filterName).\(k) = \(num) clamped to [\(info.sliderMin), \(info.sliderMax)].")
                }
                cleaned[k] = .number(clamped)
            case .string(let s):
                if let options = info.stringOptions {
                    if let matched = options.first(where: { $0.lowercased() == s.lowercased() }) {
                        cleaned[k] = .string(matched)
                    } else if let alias = normalizeEnumAlias(filterName: step.filterName, key: k, raw: s) {
                        cleaned[k] = .string(alias)
                    } else {
                        errors.append("\(step.filterName).\(k) = '\(s)' not in \(options).")
                    }
                } else {
                    errors.append("\(step.filterName).\(k) expects numeric value, got '\(s)'.")
                }
            case .boolean(let b):
                cleaned[k] = .boolean(b)
            }
        }

        // Fill required enum key if omitted
        if step.filterName == "HSLAdjust" && cleaned["channel"] == nil {
            cleaned["channel"] = .string("blues")
        } else if step.filterName == "ApplyLUT" && cleaned["lut"] == nil {
            cleaned["lut"] = .string("CinemaPrint")
        }

        let updated = FilterStep(
            id: step.id,
            filterName: step.filterName,
            target: step.target,
            parameters: cleaned,
            isEnabled: step.isEnabled,
            customMask: step.customMask,
            depthMask: step.depthMask,
            objectMask: step.objectMask
        )
        return (updated, errors)
    }

    private func normalizeEnumAlias(filterName: String, key: String, raw: String) -> String? {
        let lower = raw.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if filterName == "HSLAdjust" && key == "channel" {
            let map: [String: String] = [
                "red": "reds", "reds": "reds",
                "orange": "oranges", "oranges": "oranges", "skin": "oranges",
                "yellow": "yellows", "yellows": "yellows",
                "green": "greens", "greens": "greens", "foliage": "greens",
                "cyan": "cyans", "cyans": "cyans", "aqua": "cyans", "teal": "cyans",
                "blue": "blues", "blues": "blues", "sky": "blues",
                "purple": "purples", "purples": "purples", "violet": "purples",
                "magenta": "magentas", "magentas": "magentas", "pink": "magentas"
            ]
            return map[lower]
        }
        if filterName == "ApplyLUT" && key == "lut" {
            // Map both clean canonical names and legacy v8 LoRA tokens / saved recipes cleanly
            if lower.contains("cinema") || lower.contains("2383") || lower.contains("kodak") { return "CinemaPrint" }
            if lower.contains("emerald") || lower.contains("3513") || lower.contains("fuji") { return "EmeraldPrint" }
            if lower.contains("tungsten") || lower.contains("800") || lower.contains("cinestill") { return "Tungsten800" }
            if lower.contains("portrait") || lower.contains("portra") { return "WarmPortrait400" }
            if lower.contains("silver") || lower.contains("mono") || lower.contains("hp5") || lower.contains("ilford") { return "SilverMono400" }
            if lower.contains("teal") { return "TealOrangePro" }
        }
        return nil
    }

    // MARK: - GPU Filter Execution

    func apply(
        filterName: String,
        parameters: [String: ScalarValue],
        to image: CIImage,
        extent: CGRect,
        depthMap: CIImage? = nil
    ) -> CIImage? {
        let resScale = min(max(max(extent.width, extent.height) / 1000.0, 0.5), 4.0)

        switch filterName {
        case "HSLAdjust":
            guard let kernel = hslKernel else { return nil }
            let channel = parameters["channel"]?.stringValue ?? "blues"
            let (targetHue, halfWidth) = hueBandSpec(for: channel)
            let hueShift = Float(parameters["hue"]?.doubleValue ?? 0.0)
            let satDelta = Float(parameters["saturation"]?.doubleValue ?? 0.0)
            let lumDelta = Float(parameters["luminance"]?.doubleValue ?? 0.0)
            return kernel.apply(
                extent: extent,
                arguments: [image, targetHue, halfWidth, hueShift, satDelta, lumDelta]
            )?.cropped(to: extent)

        case "SplitTone":
            guard let kernel = splitToneKernel else { return nil }
            let sHue = Float(parameters["shadowHue"]?.doubleValue ?? 210.0)
            let sSat = Float(parameters["shadowSat"]?.doubleValue ?? 0.0)
            let hHue = Float(parameters["highlightHue"]?.doubleValue ?? 40.0)
            let hSat = Float(parameters["highlightSat"]?.doubleValue ?? 0.0)
            let bal = Float(parameters["balance"]?.doubleValue ?? 0.0)
            return kernel.apply(
                extent: extent,
                arguments: [image, sHue, sSat, hHue, hSat, bal]
            )?.cropped(to: extent)

        case "FilmGrain":
            guard let kernel = filmGrainKernel else { return nil }
            let amount = Float(parameters["amount"]?.doubleValue ?? 0.25)
            let size = Float((parameters["size"]?.doubleValue ?? 1.2) * resScale)
            let halation = parameters["halation"]?.doubleValue ?? 0.0

            var working = image
            // Optional tungsten-style red highlight halation before grain
            if halation > 0.01, let hKernel = halationKernel,
               let haloRaw = hKernel.apply(extent: extent, arguments: [working, Float(0.76)])?.cropped(to: extent) {
                let haloBlur = haloRaw
                    .clampedToExtent()
                    .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 14.0 * resScale])
                    .cropped(to: extent)
                let scaledHalo = haloBlur.applyingFilter("CIColorMatrix", parameters: [
                    "inputRVector": CIVector(x: halation * 0.85, y: 0, z: 0, w: 0),
                    "inputGVector": CIVector(x: 0, y: halation * 0.85, z: 0, w: 0),
                    "inputBVector": CIVector(x: 0, y: 0, z: halation * 0.85, w: 0),
                    "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 1)
                ])
                if let added = CIFilter(name: "CIAdditionCompositing", parameters: [
                    kCIInputImageKey: scaledHalo,
                    kCIInputBackgroundImageKey: working
                ])?.outputImage?.cropped(to: extent) {
                    working = added
                }
            }

            if amount > 0.005 {
                return kernel.apply(
                    extent: extent,
                    arguments: [working, amount, size]
                )?.cropped(to: extent)
            }
            return working

        case "Dehaze":
            guard let kernel = dehazeKernel else { return nil }
            let amount = Float(parameters["amount"]?.doubleValue ?? 0.35)
            let clarity = Float(parameters["clarity"]?.doubleValue ?? 0.0)
            let darkBlur = image
                .clampedToExtent()
                .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 18.0 * resScale])
                .cropped(to: extent)
            let localBlur = image
                .clampedToExtent()
                .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 10.0 * resScale])
                .cropped(to: extent)
            return kernel.apply(
                extent: extent,
                arguments: [image, darkBlur, localBlur, amount, clarity]
            )?.cropped(to: extent)

        case "ApplyLUT":
            let rawLut = parameters["lut"]?.stringValue ?? "CinemaPrint"
            let lutName = Self.lutNames.contains(rawLut)
                ? rawLut
                : (normalizeEnumAlias(filterName: "ApplyLUT", key: "lut", raw: rawLut) ?? "CinemaPrint")
            let intensity = min(max(parameters["intensity"]?.doubleValue ?? 0.75, 0.0), 1.0)
            guard let cubeData = lutDataByName[lutName] ?? lutDataByName["CinemaPrint"],
                  let lutOut = CIFilter(name: "CIColorCubeWithColorSpace", parameters: [
                      kCIInputImageKey: image,
                      "inputCubeDimension": lutDimension,
                      "inputCubeData": cubeData,
                      "inputColorSpace": srgbColorSpace
                  ])?.outputImage?.cropped(to: extent) else {
                return nil
            }
            if intensity < 0.999 {
                return CIFilter(name: "CIDissolveTransition", parameters: [
                    kCIInputImageKey: image,
                    kCIInputTargetImageKey: lutOut,
                    kCIInputTimeKey: intensity
                ])?.outputImage?.cropped(to: extent) ?? lutOut
            }
            return lutOut

        case "TiltShift":
            guard let maskKernel = tiltShiftMaskKernel else { return nil }
            let radius = (parameters["radius"]?.doubleValue ?? 14.0) * resScale
            let focusY = Float(min(max(parameters["focusY"]?.doubleValue ?? 0.50, 0.0), 1.0))
            let bandWidth = Float(min(max(parameters["bandWidth"]?.doubleValue ?? 0.22, 0.05), 0.60))
            let angleDeg = parameters["angle"]?.doubleValue ?? 0.0
            let angleRad = Float(angleDeg * .pi / 180.0)

            guard let blurMask = maskKernel.apply(
                extent: extent,
                arguments: [
                    Float(extent.origin.x),
                    Float(extent.origin.y),
                    Float(extent.width),
                    Float(extent.height),
                    focusY,
                    bandWidth,
                    angleRad
                ]
            )?.cropped(to: extent) else {
                return nil
            }

            return CIFilter(name: "CIMaskedVariableBlur", parameters: [
                kCIInputImageKey: image.clampedToExtent(),
                "inputMask": blurMask,
                kCIInputRadiusKey: radius
            ])?.outputImage?.cropped(to: extent)

        case "DirectionalLight":
            guard let kernel = directionalLightKernel else { return nil }
            let lightX = Float(min(max(parameters["lightX"]?.doubleValue ?? 0.15, 0.0), 1.0))
            let lightY = Float(min(max(parameters["lightY"]?.doubleValue ?? 0.85, 0.0), 1.0))
            let intensity = Float(min(max(parameters["intensity"]?.doubleValue ?? 0.55, 0.0), 1.0))
            let warmth = Float(min(max(parameters["warmth"]?.doubleValue ?? 0.45, -1.0), 1.0))
            let spread = Float(min(max(parameters["spread"]?.doubleValue ?? 0.85, 0.20), 1.50))
            let relief = Float(min(max(parameters["relief"]?.doubleValue ?? 0.35, 0.0), 1.0))

            let clamped = image.clampedToExtent()
            let stepPx = max(1.0, resScale * 1.5)
            let shiftedRight = clamped.transformed(by: CGAffineTransform(translationX: -stepPx, y: 0)).cropped(to: extent)
            let shiftedUp = clamped.transformed(by: CGAffineTransform(translationX: 0, y: -stepPx)).cropped(to: extent)

            return kernel.apply(
                extent: extent,
                arguments: [
                    image,
                    shiftedRight,
                    shiftedUp,
                    Float(extent.origin.x),
                    Float(extent.origin.y),
                    Float(extent.width),
                    Float(extent.height),
                    lightX,
                    lightY,
                    intensity,
                    warmth,
                    spread,
                    relief
                ]
            )?.cropped(to: extent)

        case "PerspectiveTilt":
            let v = min(max(parameters["vertical"]?.doubleValue ?? 0.0, -0.40), 0.40)
            let h = min(max(parameters["horizontal"]?.doubleValue ?? 0.0, -0.40), 0.40)
            let rotDeg = min(max(parameters["rotateDeg"]?.doubleValue ?? 0.0, -25.0), 25.0)
            if abs(v) < 1e-4 && abs(h) < 1e-4 && abs(rotDeg) < 1e-3 {
                return image
            }

            var working = image
            let w = extent.width
            let hgt = extent.height
            let ox = extent.origin.x
            let oy = extent.origin.y

            if abs(v) > 1e-4 || abs(h) > 1e-4 {
                // Positive vertical expands top corners outward (corrects upward camera tilt / leaning buildings);
                // negative vertical pulls top inward (dramatic upward wide-angle taper).
                let topInset = -v * w * 0.28
                let botInset = v * w * 0.28
                let leftInset = -h * hgt * 0.28
                let rightInset = h * hgt * 0.28

                let tl = CIVector(x: ox + max(0, topInset) - max(0, -topInset), y: oy + hgt - max(0, leftInset) + max(0, -leftInset))
                let tr = CIVector(x: ox + w - max(0, topInset) + max(0, -topInset), y: oy + hgt - max(0, rightInset) + max(0, -rightInset))
                let bl = CIVector(x: ox + max(0, botInset) - max(0, -botInset), y: oy + max(0, leftInset) - max(0, -leftInset))
                let br = CIVector(x: ox + w - max(0, botInset) + max(0, -botInset), y: oy + max(0, rightInset) - max(0, -rightInset))

                if let persp = CIFilter(name: "CIPerspectiveTransform", parameters: [
                    kCIInputImageKey: working,
                    "inputTopLeft": tl,
                    "inputTopRight": tr,
                    "inputBottomLeft": bl,
                    "inputBottomRight": br
                ])?.outputImage {
                    // Auto-zoom cleanly inside the inscribed safe rectangle so zero black triangles appear
                    let zoomV = 1.0 / max(1.0 - abs(v) * 0.62, 0.50)
                    let zoomH = 1.0 / max(1.0 - abs(h) * 0.62, 0.50)
                    let safeZoom = max(zoomV, zoomH)
                    let cx = extent.midX
                    let cy = extent.midY
                    let zoomTx = CGAffineTransform(translationX: cx, y: cy)
                        .scaledBy(x: safeZoom, y: safeZoom)
                        .translatedBy(x: -cx, y: -cy)
                    working = persp.clampedToExtent().transformed(by: zoomTx).cropped(to: extent)
                }
            }

            if abs(rotDeg) > 1e-3 {
                let rad = rotDeg * .pi / 180.0
                let absCos = abs(cos(rad))
                let absSin = abs(sin(rad))
                let scaleX = (w * absCos + hgt * absSin) / max(w, 1.0)
                let scaleY = (hgt * absCos + w * absSin) / max(hgt, 1.0)
                let rotZoom = max(scaleX, scaleY)
                let cx = extent.midX
                let cy = extent.midY
                let rotTx = CGAffineTransform(translationX: cx, y: cy)
                    .scaledBy(x: rotZoom, y: rotZoom)
                    .rotated(by: rad)
                    .translatedBy(x: -cx, y: -cy)
                working = working.clampedToExtent().transformed(by: rotTx).cropped(to: extent)
            }

            return working.cropped(to: extent)

        case "DepthBokeh":
            guard let depthMap,
                  let cocKernel = depthCoCMaskKernel else {
                return image
            }
            let alignedDepth = alignImage(depthMap, to: extent)
            let focusDepth = Float(min(max(parameters["focusDepth"]?.doubleValue ?? 0.18, 0.0), 1.0))
            let aperture = Float(min(max(parameters["aperture"]?.doubleValue ?? 1.8, 0.4), 4.0))
            let focusBand = Float(min(max(parameters["focusBand"]?.doubleValue ?? 0.12, 0.02), 0.40))
            let radius = (parameters["radius"]?.doubleValue ?? 16.0) * resScale

            guard let cocMask = cocKernel.apply(
                extent: extent,
                arguments: [alignedDepth, focusDepth, aperture, focusBand]
            )?.cropped(to: extent) else {
                return image
            }

            return CIFilter(name: "CIMaskedVariableBlur", parameters: [
                kCIInputImageKey: image.clampedToExtent(),
                "inputMask": cocMask,
                kCIInputRadiusKey: radius
            ])?.outputImage?.cropped(to: extent) ?? image

        default:
            return nil
        }
    }

    // MARK: - Pure-GPU Parametric Masks (Zero Apple ML)

    func generateGPUMask(for target: String, image: CIImage, extent: CGRect) -> CIImage? {
        if target == "highlights", let kernel = lumaMaskKernel {
            return kernel.apply(extent: extent, arguments: [image, Float(1.0)])?.cropped(to: extent)
        }
        if target == "shadows", let kernel = lumaMaskKernel {
            return kernel.apply(extent: extent, arguments: [image, Float(0.0)])?.cropped(to: extent)
        }
        if target.hasPrefix("color:"), let kernel = colorRangeMaskKernel {
            let colorName = String(target.dropFirst("color:".count))
            let (hueDeg, halfWidth) = hueBandSpec(for: colorName)
            guard let rawMask = kernel.apply(
                extent: extent,
                arguments: [image, hueDeg, halfWidth, Float(0.14)]
            )?.cropped(to: extent) else {
                return nil
            }
            return rawMask
                .clampedToExtent()
                .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 1.5])
                .cropped(to: extent)
        }
        return nil
    }

    // MARK: - Nano Banana 3 Depth Map Normalization, Edge Snapping & Layer Masks

    /// Aligns any perception map cleanly onto `extent` (handling proxy vs. full-resolution renders).
    func alignImage(_ source: CIImage, to extent: CGRect) -> CIImage {
        let srcExt = source.extent
        guard !srcExt.isEmpty, !extent.isEmpty else { return source }
        if abs(srcExt.origin.x - extent.origin.x) < 0.5,
           abs(srcExt.origin.y - extent.origin.y) < 0.5,
           abs(srcExt.width - extent.width) < 0.5,
           abs(srcExt.height - extent.height) < 0.5 {
            return source.cropped(to: extent)
        }
        let sx = extent.width / max(srcExt.width, 1.0)
        let sy = extent.height / max(srcExt.height, 1.0)
        return source
            .transformed(by: CGAffineTransform(translationX: -srcExt.origin.x, y: -srcExt.origin.y))
            .transformed(by: CGAffineTransform(scaleX: sx, y: sy))
            .transformed(by: CGAffineTransform(translationX: extent.origin.x, y: extent.origin.y))
            .cropped(to: extent)
    }

    /// Normalizes a raw Nano Banana 3 depth PNG (`0.0 = near ... 1.0 = far`) and runs Apple's
    /// `CIGuidedFilter` against the full-res original photo so depth boundaries snap sharply to real edges.
    func normalizeAndRefineDepthMap(
        _ rawDepth: CIImage,
        guideImage: CIImage,
        extent: CGRect,
        whiteIsNear: Bool = true
    ) -> CIImage? {
        guard let decodeKernel = depthDecodeNormalizedKernel else { return nil }
        let alignedRaw = alignImage(rawDepth, to: extent)
        guard let normalized = decodeKernel.apply(
            extent: extent,
            arguments: [alignedRaw, Float(whiteIsNear ? 1.0 : 0.0)]
        )?.cropped(to: extent) else {
            return nil
        }

        // Edge-aware joint refinement via Apple's built-in CIGuidedFilter (eliminates 1K->24MP depth halos!).
        // CRITICAL: CIGuidedFilter returns all zeros on infinite (`clampedToExtent()`) inputs — both inputs
        // MUST have exact finite extents aligned at origin (0, 0).
        let alignedGuide = alignImage(guideImage, to: extent)
        let toOrigin = CGAffineTransform(translationX: -extent.origin.x, y: -extent.origin.y)
        let backFromOrigin = CGAffineTransform(translationX: extent.origin.x, y: extent.origin.y)
        let localRect = CGRect(origin: .zero, size: extent.size)
        let finiteNorm = normalized.transformed(by: toOrigin).cropped(to: localRect)
        let finiteGuide = alignedGuide.transformed(by: toOrigin).cropped(to: localRect)

        if let guided = CIFilter(name: "CIGuidedFilter", parameters: [
            kCIInputImageKey: finiteNorm,
            "inputGuideImage": finiteGuide,
            kCIInputRadiusKey: 4.0,
            "inputEpsilon": 0.002
        ])?.outputImage?.cropped(to: localRect) {
            return guided.transformed(by: backFromOrigin).cropped(to: extent)
        }

        return normalized
    }

    /// Slices a normalized depth map (`0.0 = near ... 1.0 = far`) into a smooth band mask at 60fps on Metal.
    func generateDepthRangeMask(
        depthMap: CIImage,
        range: DepthRangeMask,
        extent: CGRect
    ) -> CIImage? {
        guard let kernel = depthRangeMaskKernel else { return nil }
        let aligned = alignImage(depthMap, to: extent)
        guard let rawMask = kernel.apply(
            extent: extent,
            arguments: [
                aligned,
                Float(range.minDepth),
                Float(range.maxDepth),
                Float(range.feather),
                Float(range.isInverted ? 1.0 : 0.0)
            ]
        )?.cropped(to: extent) else {
            return nil
        }
        return rawMask
            .clampedToExtent()
            .applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 1.0])
            .cropped(to: extent)
    }

    /// Renders a cinema darkroom depth heatmap preview (warm gold near -> teal mid -> deep indigo far).
    func renderDepthHeatmap(depthMap: CIImage, extent: CGRect) -> CIImage? {
        guard let kernel = depthHeatmapPreviewKernel else { return nil }
        let aligned = alignImage(depthMap, to: extent)
        return kernel.apply(extent: extent, arguments: [aligned])?.cropped(to: extent)
    }

    // MARK: - Nano Banana 3 Object Mask Extraction & Edge-Snapped Refinement

    /// Extracts an object mask from a flat-color NB3 segmentation map (if `targetRGB != nil`) or
    /// a white-on-black referring segmentation PNG (if `targetRGB == nil`), then snaps boundaries
    /// cleanly to full-resolution photo edges via finite-extent `CIGuidedFilter`.
    func extractAndRefineObjectMask(
        from rawSegImage: CIImage,
        targetRGB: (r: Float, g: Float, b: Float)?,
        guideImage: CIImage,
        extent: CGRect,
        tolerance: Float = 0.36
    ) -> CIImage? {
        let alignedRaw = alignImage(rawSegImage, to: extent)
        let extracted: CIImage?
        if let rgb = targetRGB {
            guard let kernel = objectColorExtractKernel else { return nil }
            extracted = kernel.apply(
                extent: extent,
                arguments: [alignedRaw, rgb.r, rgb.g, rgb.b, tolerance]
            )?.cropped(to: extent)
        } else {
            guard let kernel = objectWhiteMaskExtractKernel else { return nil }
            extracted = kernel.apply(extent: extent, arguments: [alignedRaw])?.cropped(to: extent)
        }
        guard let rawMask = extracted else { return nil }

        // Edge-aware joint refinement with strictly finite origin-aligned extents
        let alignedGuide = alignImage(guideImage, to: extent)
        let toOrigin = CGAffineTransform(translationX: -extent.origin.x, y: -extent.origin.y)
        let backFromOrigin = CGAffineTransform(translationX: extent.origin.x, y: extent.origin.y)
        let localRect = CGRect(origin: .zero, size: extent.size)
        let finiteMask = rawMask.transformed(by: toOrigin).cropped(to: localRect)
        let finiteGuide = alignedGuide.transformed(by: toOrigin).cropped(to: localRect)

        if let guided = CIFilter(name: "CIGuidedFilter", parameters: [
            kCIInputImageKey: finiteMask,
            "inputGuideImage": finiteGuide,
            kCIInputRadiusKey: 3.0,
            "inputEpsilon": 0.0015
        ])?.outputImage?.cropped(to: localRect) {
            return guided.transformed(by: backFromOrigin).cropped(to: extent)
        }
        return rawMask
    }

    private func hueBandSpec(for name: String) -> (centerDeg: Float, halfWidthDeg: Float) {
        switch name.lowercased() {
        case "red", "reds":         return (0.0, 26.0)
        case "orange", "oranges":   return (28.0, 24.0)
        case "yellow", "yellows":   return (58.0, 26.0)
        case "green", "greens":     return (122.0, 44.0)
        case "cyan", "cyans":       return (182.0, 30.0)
        case "blue", "blues":       return (226.0, 38.0)
        case "purple", "purples":   return (278.0, 32.0)
        case "magenta", "magentas": return (322.0, 30.0)
        default:                    return (220.0, 38.0)
        }
    }

    // MARK: - Procedural 32x32x32 Cinema Film Stock 3D LUT Generator

    private static func generateCinemaLUT(named name: String, size: Int) -> Data {
        var cube = [Float](repeating: 0, count: size * size * size * 4)
        let denom = Float(size - 1)

        func sCurve(_ x: Float, _ strength: Float) -> Float {
            let c = min(max(x, 0.0), 1.0)
            let s = c * c * (3.0 - 2.0 * c)
            return c + (s - c) * strength
        }

        var offset = 0
        for bIdx in 0..<size {
            let bIn = Float(bIdx) / denom
            for gIdx in 0..<size {
                let gIn = Float(gIdx) / denom
                for rIdx in 0..<size {
                    let rIn = Float(rIdx) / denom
                    var r = rIn, g = gIn, b = bIn
                    let luma = 0.2126 * r + 0.7152 * g + 0.0722 * b
                    let shadowW = max(0.0, 1.0 - luma * 1.8)
                    let highW = max(0.0, (luma - 0.45) * 1.8)

                    switch name {
                    case "CinemaPrint":
                        // Classic motion-picture print stock: deep teal shadows, rich warm highlights, gentle S-curve
                        r = sCurve(r, 0.42)
                        g = sCurve(g, 0.40)
                        b = sCurve(b, 0.45)
                        r += highW * 0.055 - shadowW * 0.028
                        g += highW * 0.022 + shadowW * 0.008
                        b += shadowW * 0.055 - highW * 0.045
                        // Subtle film toe lift
                        r = 0.015 + r * 0.97
                        g = 0.018 + g * 0.965
                        b = 0.022 + b * 0.955

                    case "EmeraldPrint":
                        // Cinema green-rich print: lush emerald greens, cool cyan shadows, creamy skin highlights
                        r = sCurve(r, 0.34)
                        g = sCurve(g, 0.36)
                        b = sCurve(b, 0.38)
                        r += highW * 0.032 - shadowW * 0.024
                        g += shadowW * 0.030 + highW * 0.018
                        b += shadowW * 0.038 - highW * 0.025
                        r = 0.012 + r * 0.975
                        g = 0.018 + g * 0.972
                        b = 0.016 + b * 0.965

                    case "Tungsten800":
                        // Tungsten-balanced 800-speed night stock: cool electric cyan/blue shadows, warm tungsten highlights
                        r = sCurve(r, 0.38)
                        g = sCurve(g, 0.35)
                        b = sCurve(b, 0.30)
                        r += highW * 0.070 - shadowW * 0.040
                        g += shadowW * 0.020 + highW * 0.010
                        b += shadowW * 0.085 - highW * 0.035

                    case "WarmPortrait400":
                        // Warm 400-speed color negative: airy lifted shadows, pastel warmth, soft highlight rolloff
                        r = 0.035 + sCurve(r, 0.16) * 0.945
                        g = 0.030 + sCurve(g, 0.16) * 0.945
                        b = 0.024 + sCurve(b, 0.18) * 0.930
                        r += highW * 0.035 + shadowW * 0.012
                        g += highW * 0.018
                        b -= highW * 0.028

                    case "SilverMono400":
                        // Classic 400-speed silver monochrome: punchy silver midtones, velvety shadows, rich tonal separation
                        let bwRaw = 0.32 * r + 0.56 * g + 0.12 * b
                        let bw = 0.025 + sCurve(bwRaw, 0.52) * 0.955
                        r = bw
                        g = bw
                        b = bw * 0.99

                    case "TealOrangePro":
                        // Modern blockbuster Teal & Orange 3D cube with protected warm skin tones
                        r = sCurve(r, 0.45)
                        g = sCurve(g, 0.42)
                        b = sCurve(b, 0.46)
                        let warmth = max(0.0, r - b)
                        r += highW * 0.065 + warmth * 0.045 - shadowW * 0.045
                        g += shadowW * 0.020 + highW * 0.012
                        b += shadowW * 0.075 - highW * 0.060 - warmth * 0.040

                    default:
                        break
                    }

                    cube[offset + 0] = min(max(r, 0.0), 1.0)
                    cube[offset + 1] = min(max(g, 0.0), 1.0)
                    cube[offset + 2] = min(max(b, 0.0), 1.0)
                    cube[offset + 3] = 1.0
                    offset += 4
                }
            }
        }
        return Data(bytes: cube, count: cube.count * MemoryLayout<Float>.size)
    }
}
