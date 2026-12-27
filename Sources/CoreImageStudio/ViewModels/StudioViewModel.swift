import AppKit
import CoreImage
import ImageIO
import Observation
import Photos
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

@MainActor
@Observable
final class StudioViewModel {
    var displayedNSImage: NSImage?
    var originalNSImage: NSImage?
    var selectedImageName: String = "Street Portrait"
    var imagePixelDimensions: String = ""
    var promptText: String = ""
    var isProcessing: Bool = false
    var processingStatusText: String = "Running Gemma 4 E4B & Core Image…"
    var modelState: ModelLoadState = .idle
    var errorMessage: String?
    var lastFailedPrompt: String?
    var successMessage: String?

    // MARK: - Canvas Ergonomics (Compare, Split Wipe, Mask Overlay, Zoom & Pan)

    var isComparingOriginal: Bool = false
    var isSplitComparing: Bool = false
    var isShowingMaskOverlay: Bool = false
    var selectedMaskOverlayTarget: String = "subject"
    var maskOverlayNSImage: NSImage?
    var isLoadingMaskOverlay: Bool = false
    var splitPosition: CGFloat = 0.5
    var zoomScale: CGFloat = 1.0
    var panOffset: CGSize = .zero

    // MARK: - Workspace Drawer, Sheet & Focus Triggers (Shared with Native macOS Menu Bar Commands)

    var isShowingLayersDrawer: Bool = true
    var isShowingExportSheet: Bool = false
    var isShowingGeminiSettings: Bool = false
    var isShowingGenerateImage: Bool = false
    var focusPromptRequestID: Int = 0

    /// Active foundation scope selected from the Scene Layers panel (`subject`, `background`, `face`, `top`, `highlights`, `shadows`),
    /// or `nil` for Full Image (or when a Drawn Region / NB3 Depth / NB3 Object mask is active).
    var activeScopeTarget: String? = nil

    // MARK: - AI Routing & Session Telemetry

    /// When enabled, every prompt runs through Gemma 4's native Vision Tower to inspect the current photo first.
    var useVisionForPrompt: Bool = false
    var routingMode: EditRoutingMode = .auto
    var pendingCloudEdit: PendingCloudEdit?

    /// Glass-box local vs. cloud session counters & token telemetry.
    var sessionLocalRunCount: Int = 0
    var sessionCloudRunCount: Int = 0
    var sessionPromptTokens: Int = 0
    var sessionCompletionTokens: Int = 0

    private(set) var sessionTotalOps: Int = 0
    private(set) var availableMaskOverlayTargets: [String] = ["subject", "background", "face", "top"]

    // MARK: - Interactive Crop, Custom Shape Mask & NB3 Depth Layers State

    var activeCanvasTool: CanvasToolMode = .none
    var appliedCropRect: NormalizedRect? = nil
    var draftCropRect: NormalizedRect = .full
    var selectedCropAspect: CropAspectPreset = .free
    var cropBackgroundNSImage: NSImage? = nil
    var croppedOriginalNSImage: NSImage? = nil

    var activeCustomMask: CustomMaskRegion? = nil {
        didSet {
            if (oldValue?.isValid ?? false) != (activeCustomMask?.isValid ?? false) {
                refreshAvailableMaskOverlayTargets()
            }
        }
    }
    var selectedMaskShape: CustomMaskShape = .oval
    var inspectedCustomMask: CustomMaskRegion? = nil

    // Nano Banana 3 cached depth map & active depth layer band
    var hasDepthMap: Bool = false {
        didSet {
            if oldValue != hasDepthMap {
                refreshAvailableMaskOverlayTargets()
            }
        }
    }
    var depthMapModelName: String? = nil
    var depthMapElapsedSec: Double? = nil
    var isFetchingDepthMap: Bool = false
    var activeDepthMask: DepthRangeMask? = nil
    var inspectedDepthMask: DepthRangeMask? = nil
    var isShowingDepthHeatmap: Bool = false
    var lastSampledDepth: Double? = nil

    // Nano Banana 3 detected object layers & active object mask
    var detectedObjectLayers: [DetectedObjectLayer] = [] {
        didSet {
            if oldValue != detectedObjectLayers {
                refreshAvailableMaskOverlayTargets()
            }
        }
    }
    var customObjectLayers: [DetectedObjectLayer] = [] {
        didSet {
            if oldValue != customObjectLayers {
                refreshAvailableMaskOverlayTargets()
            }
        }
    }
    var isDetectingObjects: Bool = false
    var isIsolatingCustomObject: Bool = false
    var activeObjectMask: ObjectLayerMask? = nil
    var inspectedObjectMask: ObjectLayerMask? = nil
    var customObjectQueryText: String = ""

    /// Combined custom + auto-detected object layers for prompt context, mask lookup, and inspector sheets.
    var allObjectLayers: [DetectedObjectLayer] {
        var result: [DetectedObjectLayer] = []
        var seen: Set<String> = []
        for layer in customObjectLayers where seen.insert(layer.id).inserted {
            result.append(layer)
        }
        for layer in detectedObjectLayers where seen.insert(layer.id).inserted {
            result.append(layer)
        }
        return result
    }

    var hasDetectedObjects: Bool { !allObjectLayers.isEmpty }

    var hasAppliedCrop: Bool {
        guard let crop = appliedCropRect else { return false }
        return !crop.isFull
    }

    var effectiveOriginalNSImage: NSImage? {
        croppedOriginalNSImage ?? originalNSImage
    }

    var activeImageAspectRatio: Double {
        let baseImg: CIImage?
        if activeCanvasTool == .crop {
            baseImg = originalCIImage
        } else if let currentCIImage {
            baseImg = currentCIImage
        } else if let originalCIImage {
            baseImg = CoreImageProcessor.shared.applyCrop(appliedCropRect, to: originalCIImage)
        } else {
            baseImg = nil
        }
        guard let ext = baseImg?.extent, ext.width > 1, ext.height > 1 else { return 1.5 }
        return Double(ext.width / ext.height)
    }

    var originalImageAspectRatio: Double {
        guard let ext = originalCIImage?.extent, ext.width > 1, ext.height > 1 else { return 1.5 }
        return Double(ext.width / ext.height)
    }

    // MARK: - BYOK Gemini Settings State

    var hasGeminiAPIKey: Bool = GeminiSettingsStore.hasAPIKey()
    var selectedGeminiModel: GeminiImageModel = GeminiSettingsStore.selectedModel
    var customGeminiModel: String = GeminiSettingsStore.customModelOverride
    var confirmBeforeCloudEdit: Bool = GeminiSettingsStore.confirmBeforeCloudEdit

    var effectiveGeminiModelName: String {
        let custom = customGeminiModel.trimmingCharacters(in: .whitespacesAndNewlines)
        return custom.isEmpty ? selectedGeminiModel.rawValue : custom
    }

    // MARK: - Timeline, Undo/Redo & Saved Looks State

    var promptTurns: [PromptTurn] = []
    var activeFilterStack: [FilterStep] = []
    var savedLooks: [SavedLookRecipe] = []

    private struct UndoSnapshot {
        let turns: [PromptTurn]
        let cropRect: NormalizedRect?
    }

    private var undoStack: [UndoSnapshot] = []
    private var redoStack: [UndoSnapshot] = []

    var canUndo: Bool { !undoStack.isEmpty }
    var canRedo: Bool { !redoStack.isEmpty }

    var hasEnabledEdits: Bool {
        promptTurns.contains(where: \.isAnyEnabled) || hasAppliedCrop
    }

    var hasEnabledGenerativeEdits: Bool {
        promptTurns.contains { $0.generativeEdit?.isEnabled == true }
    }

    private var originalCIImage: CIImage?
    private var originalProxyCIImage: CIImage?
    private var currentCIImage: CIImage?
    private var baseImageID = UUID()

    /// In-memory raster checkpoints, fast proxy copies, pre-edit bases (for masked blending), and fresh mask IDs for Gemini generative edits keyed by `PromptTurn.id`.
    private var generativeResultsByTurnID: [UUID: CIImage] = [:]
    private var generativeProxyByTurnID: [UUID: CIImage] = [:]
    private var generativeBaseByTurnID: [UUID: CIImage] = [:]
    private var generativeBaseProxyByTurnID: [UUID: CIImage] = [:]
    private var generativeMaskIDsByTurnID: [UUID: UUID] = [:]
    private var generativeCropByTurnID: [UUID: NormalizedRect?] = [:]

    /// Coalesced 60-120Hz live Metal proxy scrubbing + full-res settle tasks, plus cancellable active operation handle.
    private var activeOperationTask: Task<Void, Never>?
    private var modelLoadTask: Task<Void, Never>?
    private var coalescedProxyRenderTask: Task<Void, Never>?
    private var hasPendingCoalescedProxyRender: Bool = false
    private var isInteractiveSliderEditing: Bool = false
    private var didRecordInteractiveUndoSnapshot: Bool = false
    private var fullResSettleTask: Task<Void, Never>?
    private var renderTask: Task<Void, Never>?
    private var maskOverlayTask: Task<Void, Never>?
    private var cropPreviewTask: Task<Void, Never>?
    private var croppedOriginalTask: Task<Void, Never>?
    private var renderGeneration: UInt64 = 0
    private var simulatedProgressStart: Double = 0.0
    private var hasCompletedSimulatedRun: Bool = false

    var isLocalAIReady: Bool {
        modelState.isReady
    }

    private static let exportCIContext = CIContext(options: [
        .workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB) as Any,
        .cacheIntermediates: false
    ])

    private static let filterDisplayNames: [String: String] = {
        var map: [String: String] = [:]
        for item in CoreImageProcessor.singleImageCatalog {
            map[item.filterName] = item.displayName
        }
        return map
    }()

    static func friendlyName(forFilterNamed filterName: String) -> String {
        if let found = filterDisplayNames[filterName] {
            return found
        }
        return filterName.replacingOccurrences(of: "CI", with: "")
    }

    init() {
        savedLooks = SavedLookStore.shared.loadAll()
        loadSamplePhoto(.portraitStreet)
    }

    /// Pre-loads the native MLX Metal model and Core Image LoRA adapter in the background at app launch.
    /// Auto-starts download if uncached AND disk space (>= 7.5 GB) passes pre-flight check; otherwise pauses with a clear low-disk notice.
    func preloadModel() async {
        guard case .idle = modelState else { return }
        startModelLoadOrDownload()
    }

    func retryModelLoad() {
        startModelLoadOrDownload()
    }

    func resumeModelDownload() {
        startModelLoadOrDownload()
    }

    func cancelModelDownload() {
        modelLoadTask?.cancel()
        modelLoadTask = nil
        Task {
            await GemmaModelService.shared.cancelModelLoading()
        }
        let avail = GemmaModelService.availableDiskSpaceBytes()
        modelState = .paused(
            reason: "Download skipped — resume anytime to enable local AI prompting.",
            isLowDisk: false,
            availableBytes: avail
        )
    }

    private func startModelLoadOrDownload() {
        modelLoadTask?.cancel()
        let args = CommandLine.arguments
        let simulateLowDisk = args.contains("--simulate-low-disk") && !hasCompletedSimulatedRun
        let simulateFirstRun = args.contains("--simulate-first-run") && !hasCompletedSimulatedRun

        let isCached = !simulateFirstRun && !simulateLowDisk && GemmaModelService.shared.isBaseModelCachedLocally()
        if !isCached {
            let availableBytes: Int64? = simulateLowDisk ? 3_200_000_000 : GemmaModelService.availableDiskSpaceBytes()
            if let avail = availableBytes, avail < GemmaModelService.minimumRequiredDiskBytes {
                let fmt = ByteCountFormatter()
                fmt.countStyle = .file
                fmt.allowedUnits = [.useGB]
                let availStr = fmt.string(fromByteCount: avail)
                modelState = .paused(
                    reason: "Needs at least 7.5 GB free disk space for Gemma 4 (~5.1 GB). Only \(availStr) available.",
                    isLowDisk: true,
                    availableBytes: avail
                )
                return
            }
        }

        modelLoadTask = Task { [weak self] in
            guard let self else { return }
            if simulateFirstRun {
                await self.runSimulatedFirstRunDownload()
                guard !Task.isCancelled else { return }
                self.hasCompletedSimulatedRun = true
            }
            await self.loadModelInternal()
        }
    }

    private func runSimulatedFirstRunDownload() async {
        let totalBytes = GemmaModelService.estimatedDownloadBytes
        let steps = 40
        let startStep = Int((simulatedProgressStart * Double(steps)).rounded())
        for idx in startStep...steps {
            guard !Task.isCancelled else { return }
            let frac = Double(idx) / Double(steps)
            simulatedProgressStart = frac
            let done = Int64(Double(totalBytes) * frac)
            let speed: Double = 285_000_000.0
            let remSec = Double(max(0, totalBytes - done)) / speed
            modelState = .downloading(ModelDownloadProgress(
                fraction: frac,
                completedBytes: done,
                totalBytes: totalBytes,
                bytesPerSecond: speed,
                estimatedSecondsRemaining: remSec
            ))
            try? await Task.sleep(for: .milliseconds(320))
        }
        guard !Task.isCancelled else { return }
        modelState = .loading(message: "Loading Gemma 4 E4B Vision weights on Metal…", step: 2)
        try? await Task.sleep(for: .milliseconds(700))
        guard !Task.isCancelled else { return }
        modelState = .loading(message: "Injecting Core Image v10 LoRA adapter…", step: 3)
        try? await Task.sleep(for: .milliseconds(500))
    }

    private func loadModelInternal() async {
        do {
            _ = try await GemmaModelService.shared.ensureModelLoaded { [weak self] newState in
                Task { @MainActor [weak self] in
                    self?.modelState = newState
                }
            }
        } catch is CancellationError {
            return
        } catch {
            if !Task.isCancelled {
                modelState = .failed(error.localizedDescription)
            }
        }
    }

    // MARK: - Canvas Zoom & Pan Controls

    func zoomIn() {
        zoomScale = min(5.0, (zoomScale * 1.25 * 100).rounded() / 100)
    }

    func zoomOut() {
        zoomScale = max(0.5, (zoomScale / 1.25 * 100).rounded() / 100)
        if zoomScale <= 1.01 {
            panOffset = .zero
        }
    }

    func zoomToFit() {
        zoomScale = 1.0
        panOffset = .zero
    }

    func zoomActualSize() {
        zoomScale = 2.0
    }

    func requestFocusPrompt() {
        focusPromptRequestID &+= 1
    }

    // MARK: - Interactive Crop & Custom Shape / Lasso Mask Controls

    func beginCropMode() {
        guard let originalCIImage else { return }
        if activeCanvasTool == .crop {
            cancelCropMode()
            return
        }
        zoomToFit()
        isComparingOriginal = false
        isSplitComparing = false
        isShowingMaskOverlay = false
        maskOverlayTask?.cancel()
        maskOverlayNSImage = nil
        isLoadingMaskOverlay = false
        inspectedCustomMask = nil

        draftCropRect = appliedCropRect ?? .full
        if appliedCropRect == nil {
            selectedCropAspect = .free
        }
        activeCanvasTool = .crop

        // Seed immediately to prevent flicker, then render uncropped edited stack on Metal
        cropBackgroundNSImage = hasAppliedCrop ? (originalNSImage ?? displayedNSImage) : displayedNSImage
        cropPreviewTask?.cancel()
        let snapshot = buildTimelineEvalSegments(original: originalCIImage, useProxy: false, ignoreCrop: true)
        if snapshot.isIdentity {
            cropBackgroundNSImage = originalNSImage
            return
        }
        cropPreviewTask = Task { [weak self] in
            guard let (_, ns) = try? await Self.evaluateSegments(snapshot.segments, fallbackBase: originalCIImage),
                  !Task.isCancelled, let self, self.activeCanvasTool == .crop else { return }
            self.cropBackgroundNSImage = ns
        }
    }

    func cancelCropMode() {
        cropPreviewTask?.cancel()
        activeCanvasTool = .none
        cropBackgroundNSImage = nil
    }

    func applyCropAspectPreset(_ preset: CropAspectPreset) {
        selectedCropAspect = preset
        if preset == .original {
            draftCropRect = .full
            return
        }
        let imgAspect = originalImageAspectRatio
        guard let targetPixelAspect = preset.targetAspectRatio(originalImageAspect: imgAspect) else {
            return
        }
        // Compute the largest box of `targetPixelAspect` that fits inside the full original image [0, 1] x [0, 1]
        // so switching between ratios (e.g., 9:16 -> 16:9 -> Original) never ratchets the crop progressively smaller.
        let normRatio = targetPixelAspect / max(0.05, imgAspect)
        let centerX = draftCropRect.midX
        let centerY = draftCropRect.midY

        let newW: Double
        let newH: Double
        if normRatio >= 1.0 {
            newW = 1.0
            newH = 1.0 / normRatio
        } else {
            newH = 1.0
            newW = normRatio
        }
        let newX = max(0.0, min(1.0 - newW, centerX - newW * 0.5))
        let newY = max(0.0, min(1.0 - newH, centerY - newH * 0.5))
        draftCropRect = NormalizedRect(x: newX, y: newY, width: newW, height: newH).clamped()
    }

    func resetDraftCrop() {
        selectedCropAspect = .free
        draftCropRect = .full
    }

    func applyDraftCrop() {
        guard originalCIImage != nil else { return }
        cropPreviewTask?.cancel()
        let clamped = draftCropRect.clamped()
        let nextCrop: NormalizedRect? = clamped.isFull ? nil : clamped

        if nextCrop != appliedCropRect {
            recordUndoSnapshot()
            appliedCropRect = nextCrop
            // Clear stale custom mask coordinates when frame geometry changes
            if activeCustomMask != nil {
                activeCustomMask = nil
                inspectedCustomMask = nil
            }
            refreshCropDerivedMetadata()
            reapplyTimeline(useProxy: false)
        }
        activeCanvasTool = .none
        cropBackgroundNSImage = nil
    }

    func resetCrop() {
        guard hasAppliedCrop else {
            cancelCropMode()
            return
        }
        cropPreviewTask?.cancel()
        recordUndoSnapshot()
        appliedCropRect = nil
        draftCropRect = .full
        selectedCropAspect = .free
        activeCanvasTool = .none
        cropBackgroundNSImage = nil
        refreshCropDerivedMetadata()
        reapplyTimeline(useProxy: false)
    }

    private func refreshCropDerivedMetadata() {
        guard let originalCIImage else { return }
        let croppedBase = CoreImageProcessor.shared.applyCrop(appliedCropRect, to: originalCIImage)
        let ext = croppedBase.extent.integral
        imagePixelDimensions = "\(Int(ext.width)) × \(Int(ext.height))"

        croppedOriginalTask?.cancel()
        guard let crop = appliedCropRect, !crop.isFull else {
            croppedOriginalNSImage = nil
            return
        }
        croppedOriginalTask = Task { [weak self] in
            let rendered = await CoreImageProcessor.shared.renderNSImage(from: croppedBase)
            guard !Task.isCancelled, let self, self.appliedCropRect == crop else { return }
            self.croppedOriginalNSImage = rendered
        }
    }

    func beginMaskTool(shape: CustomMaskShape? = nil) {
        guard originalCIImage != nil else { return }
        if activeCanvasTool == .mask && shape == nil {
            finishMaskTool()
            return
        }
        cropPreviewTask?.cancel()
        cropBackgroundNSImage = nil
        zoomToFit()
        isComparingOriginal = false
        isSplitComparing = false
        activeScopeTarget = nil
        activeDepthMask = nil
        activeObjectMask = nil
        inspectedCustomMask = nil

        let chosenShape = shape ?? activeCustomMask?.shape ?? selectedMaskShape
        selectedMaskShape = chosenShape
        if activeCustomMask == nil || (shape != nil && activeCustomMask?.shape != chosenShape) {
            let prevFeather = activeCustomMask?.feather ?? 0.18
            let prevInvert = activeCustomMask?.isInverted ?? false
            var region = CustomMaskRegion.defaultRegion(for: chosenShape, imageAspect: activeImageAspectRatio)
            region.feather = prevFeather
            region.isInverted = prevInvert
            activeCustomMask = region
        }
        activeCanvasTool = .mask
    }

    func selectCustomMaskShape(_ shape: CustomMaskShape) {
        selectedMaskShape = shape
        let prevFeather = activeCustomMask?.feather ?? 0.18
        let prevInvert = activeCustomMask?.isInverted ?? false
        var region = CustomMaskRegion.defaultRegion(for: shape, imageAspect: activeImageAspectRatio)
        if let prev = activeCustomMask, shape != .lasso, prev.shape != .lasso {
            if shape.isAspectLocked {
                let side = min(prev.rect.width, prev.rect.height)
                let aspect = max(0.05, activeImageAspectRatio)
                let w = aspect >= 1.0 ? side / aspect : side
                let h = aspect >= 1.0 ? side : side * aspect
                region.rect = NormalizedRect(
                    x: max(0, min(1 - w, prev.rect.midX - w * 0.5)),
                    y: max(0, min(1 - h, prev.rect.midY - h * 0.5)),
                    width: w,
                    height: h
                ).clamped()
            } else {
                region.rect = prev.rect.clamped()
            }
        }
        region.feather = prevFeather
        region.isInverted = prevInvert
        activeCustomMask = region
        if isShowingMaskOverlay && selectedMaskOverlayTarget == "region" {
            refreshMaskOverlay()
        }
    }

    func updateCustomMask(_ region: CustomMaskRegion) {
        activeCustomMask = region
        if isShowingMaskOverlay && (selectedMaskOverlayTarget == "region" || inspectedCustomMask != nil) {
            inspectedCustomMask = nil
            selectedMaskOverlayTarget = "region"
            refreshMaskOverlay()
        }
    }

    func resetLassoPath() {
        guard var region = activeCustomMask else { return }
        region.shape = .lasso
        region.lassoPoints = []
        activeCustomMask = region
    }

    func finishMaskTool() {
        activeCanvasTool = .none
        if let region = activeCustomMask, !region.isValid {
            activeCustomMask = nil
        } else if activeCustomMask?.isValid == true {
            requestFocusPrompt()
        }
    }

    func clearCustomMask() {
        activeCustomMask = nil
        inspectedCustomMask = nil
        if activeCanvasTool == .mask {
            activeCanvasTool = .none
        }
        if isShowingMaskOverlay && selectedMaskOverlayTarget == "region" {
            isShowingMaskOverlay = false
            maskOverlayTask?.cancel()
            maskOverlayNSImage = nil
            isLoadingMaskOverlay = false
        }
    }

    func toggleCustomMaskOverlay(_ region: CustomMaskRegion) {
        if isShowingMaskOverlay && inspectedCustomMask == region {
            isShowingMaskOverlay = false
            inspectedCustomMask = nil
            maskOverlayTask?.cancel()
            maskOverlayNSImage = nil
            isLoadingMaskOverlay = false
            return
        }
        if activeCanvasTool != .none {
            activeCanvasTool = .none
            cropBackgroundNSImage = nil
        }
        isComparingOriginal = false
        isSplitComparing = false
        inspectedCustomMask = region
        inspectedDepthMask = nil
        isShowingDepthHeatmap = false
        selectedMaskOverlayTarget = "region"
        isShowingMaskOverlay = true
        refreshMaskOverlay()
    }

    // MARK: - Nano Banana 3 Depth Layers Tool

    func beginDepthTool() {
        guard originalCIImage != nil else { return }
        if activeCanvasTool == .crop {
            cancelCropMode()
        }
        isComparingOriginal = false
        isSplitComparing = false
        activeCanvasTool = .depth
        activeScopeTarget = nil
        inspectedCustomMask = nil
        inspectedDepthMask = nil

        if hasDepthMap {
            if activeDepthMask == nil {
                activeDepthMask = .near
            }
            selectedMaskOverlayTarget = isShowingDepthHeatmap ? "depth:map" : "depth:range"
            isShowingMaskOverlay = true
            refreshMaskOverlay()
        }
    }

    func finishDepthTool() {
        activeCanvasTool = .none
        isShowingDepthHeatmap = false
        if isShowingMaskOverlay && selectedMaskOverlayTarget.hasPrefix("depth:") {
            isShowingMaskOverlay = false
            maskOverlayTask?.cancel()
            maskOverlayNSImage = nil
            isLoadingMaskOverlay = false
        }
        if activeDepthMask?.isValid == true && hasDepthMap {
            requestFocusPrompt()
        }
    }

    func clearActiveDepthMask() {
        activeDepthMask = nil
        inspectedDepthMask = nil
        isShowingDepthHeatmap = false
        lastSampledDepth = nil
        if activeCanvasTool == .depth {
            activeCanvasTool = .none
        }
        if isShowingMaskOverlay && selectedMaskOverlayTarget.hasPrefix("depth:") {
            isShowingMaskOverlay = false
            maskOverlayTask?.cancel()
            maskOverlayNSImage = nil
            isLoadingMaskOverlay = false
        }
    }

    func selectDepthPreset(_ preset: DepthLayerPreset) {
        let prevInvert = activeDepthMask?.isInverted ?? false
        var mask = DepthRangeMask.forPreset(preset)
        mask.isInverted = prevInvert
        activeDepthMask = mask
        activeScopeTarget = nil
        activeObjectMask = nil
        activeCustomMask = nil
        inspectedDepthMask = nil
        isShowingDepthHeatmap = false
        if hasDepthMap {
            selectedMaskOverlayTarget = "depth:range"
            isShowingMaskOverlay = true
            refreshMaskOverlay()
        }
    }

    func updateActiveDepthMask(_ mask: DepthRangeMask) {
        activeDepthMask = mask
        inspectedDepthMask = nil
        isShowingDepthHeatmap = false
        if hasDepthMap {
            selectedMaskOverlayTarget = "depth:range"
            isShowingMaskOverlay = true
            refreshMaskOverlay()
        }
    }

    func toggleDepthHeatmapPreview() {
        guard hasDepthMap else { return }
        isShowingDepthHeatmap.toggle()
        inspectedDepthMask = nil
        inspectedCustomMask = nil
        isComparingOriginal = false
        isSplitComparing = false
        selectedMaskOverlayTarget = isShowingDepthHeatmap ? "depth:map" : "depth:range"
        isShowingMaskOverlay = true
        refreshMaskOverlay()
    }

    func flipDepthPolarity() {
        guard hasDepthMap else { return }
        let maskID = currentImageCacheID
        Task { [weak self] in
            let ok = await CoreImageProcessor.shared.flipDepthMapPolarity(sourceID: maskID)
            guard ok, let self else { return }
            self.refreshMaskOverlay()
            if self.activeFilterStack.contains(where: { $0.isEnabled && ($0.depthMask != nil || $0.target.hasPrefix("depth:") || $0.filterName == "DepthBokeh") }) {
                self.reapplyTimeline(useProxy: false)
            }
        }
    }

    func toggleDepthMaskOverlay(_ mask: DepthRangeMask) {
        guard hasDepthMap else { return }
        if isShowingMaskOverlay && inspectedDepthMask == mask && !isShowingDepthHeatmap {
            isShowingMaskOverlay = false
            inspectedDepthMask = nil
            maskOverlayTask?.cancel()
            maskOverlayNSImage = nil
            isLoadingMaskOverlay = false
            return
        }
        if activeCanvasTool != .none && activeCanvasTool != .depth {
            activeCanvasTool = .none
            cropBackgroundNSImage = nil
        }
        isComparingOriginal = false
        isSplitComparing = false
        isShowingDepthHeatmap = false
        inspectedCustomMask = nil
        inspectedDepthMask = mask
        selectedMaskOverlayTarget = "depth:range"
        isShowingMaskOverlay = true
        refreshMaskOverlay()
    }

    func sampleDepthAtCanvasPoint(_ point: NormalizedPoint) {
        guard hasDepthMap else { return }
        let (maskID, _, cropRect) = activeMaskSourceForCurrentState()
        let prevWidth = max(0.12, (activeDepthMask?.maxDepth ?? 0.34) - (activeDepthMask?.minDepth ?? 0.0))
        let prevFeather = activeDepthMask?.feather ?? 0.08
        let prevInvert = activeDepthMask?.isInverted ?? false

        Task { [weak self] in
            guard let sampled = await CoreImageProcessor.shared.sampleNormalizedDepth(
                at: point,
                sourceID: maskID,
                cropRect: cropRect
            ) else {
                return
            }
            guard let self else { return }
            self.lastSampledDepth = sampled
            var mask = DepthRangeMask.centered(at: sampled, width: min(prevWidth, 0.36), feather: prevFeather)
            mask.isInverted = prevInvert
            self.activeDepthMask = mask
            self.inspectedDepthMask = nil
            self.isShowingDepthHeatmap = false
            self.selectedMaskOverlayTarget = "depth:range"
            self.isShowingMaskOverlay = true
            self.refreshMaskOverlay()
        }
    }

    /// Fetches both the Nano Banana 3 depth map and auto-detected object layers concurrently in parallel
    /// (1 button, 2 parallel NB3 calls with in-flight stagger), populating each section progressively as its response returns.
    func fetchNB3ObjectsAndDepth() {
        let shouldFetchDepth = !hasDepthMap && !isFetchingDepthMap
        let shouldFetchObjects = detectedObjectLayers.isEmpty && !isDetectingObjects && !isIsolatingCustomObject
        let refetchAll = hasDepthMap && !detectedObjectLayers.isEmpty && !isFetchingDepthMap && !isDetectingObjects && !isIsolatingCustomObject

        let runDepth = shouldFetchDepth || refetchAll
        let runObjects = shouldFetchObjects || refetchAll
        guard runDepth || runObjects else { return }

        guard GeminiSettingsStore.hasAPIKey() else {
            isShowingGeminiSettings = true
            errorMessage = "Add your BYOK Gemini API key to fetch Nano Banana 3 objects & depth map."
            return
        }
        guard originalCIImage != nil else { return }
        let (maskID, cleanBase) = uncroppedMaskSourceForNB3()
        let preservedCustomIDs = Set(customObjectLayers.map(\.id))

        errorMessage = nil
        successMessage = nil
        if runDepth { isFetchingDepthMap = true }
        if runObjects { isDetectingObjects = true }

        let t0 = Date()
        Task { [weak self] in
            async let depthOutcome: (succeeded: Bool, error: String?) = {
                guard runDepth else { return (false, nil) }
                defer {
                    Task { @MainActor [weak self] in
                        self?.isFetchingDepthMap = false
                    }
                }
                do {
                    let depthResult = try await GeminiImageEditService.shared.fetchDepthMap(
                        for: cleanBase,
                        model: nil
                    )
                    let ok = await CoreImageProcessor.shared.setDepthMap(
                        rawDepth: depthResult.rawDepthImage,
                        guideImage: cleanBase,
                        sourceID: maskID,
                        whiteIsNear: true
                    )
                    return await MainActor.run { [weak self] in
                        guard let self, self.currentImageCacheID == maskID else { return (false, nil) }
                        if ok {
                            self.hasDepthMap = true
                            self.depthMapModelName = depthResult.modelName
                            self.depthMapElapsedSec = depthResult.elapsedSec
                            self.sessionCloudRunCount += 1
                            return (true, nil)
                        } else {
                            return (false, "Could not normalize the returned Nano Banana 3 depth map.")
                        }
                    }
                } catch {
                    return (false, error.localizedDescription)
                }
            }()

            async let objectsOutcome: (count: Int, error: String?) = {
                guard runObjects else { return (0, nil) }
                defer {
                    Task { @MainActor [weak self] in
                        self?.isDetectingObjects = false
                    }
                }
                do {
                    let result = try await GeminiImageEditService.shared.detectObjectLayers(for: cleanBase)
                    let verified = await CoreImageProcessor.shared.registerObjectLayers(
                        rawSegImage: result.rawSegmentationImage,
                        entries: result.entries,
                        guideImage: cleanBase,
                        sourceID: maskID,
                        preservingIDs: preservedCustomIDs
                    )
                    return await MainActor.run { [weak self] in
                        guard let self, self.currentImageCacheID == maskID else { return (0, nil) }
                        if verified.isEmpty {
                            return (0, "No distinct object masks were returned.")
                        } else {
                            self.detectedObjectLayers = verified
                            self.sessionCloudRunCount += 1
                            return (verified.count, nil)
                        }
                    }
                } catch {
                    return (0, error.localizedDescription)
                }
            }()

            let (depthRes, objectsRes) = await (depthOutcome, objectsOutcome)

            await MainActor.run { [weak self] in
                guard let self, self.currentImageCacheID == maskID else { return }
                let elapsed = Date().timeIntervalSince(t0)
                var readyParts: [String] = []
                if depthRes.succeeded { readyParts.append("depth map") }
                if objectsRes.count > 0 { readyParts.append("\(objectsRes.count) object layer(s)") }

                let errors = [
                    depthRes.error.map { "Depth: \($0)" },
                    objectsRes.error.map { "Objects: \($0)" }
                ].compactMap { $0 }

                if !readyParts.isEmpty && errors.isEmpty {
                    self.successMessage = String(
                        format: "NB3 ready (%@ in %.1fs) · pick any depth plane or object layer on the left.",
                        readyParts.joined(separator: " + "),
                        elapsed
                    )
                } else if !readyParts.isEmpty && !errors.isEmpty {
                    self.successMessage = "NB3 loaded \(readyParts.joined(separator: " + "))."
                    self.errorMessage = errors.joined(separator: " · ")
                } else if !errors.isEmpty {
                    self.errorMessage = errors.joined(separator: " · ")
                }
            }
        }
    }

    /// Fetches a pixel-aligned depth map once from Gemini Nano Banana 3 (`gemini-nano-banana-3`),
    /// normalizes + edge-snaps it via `CIGuidedFilter`, and caches it locally for 60fps depth-layer editing.
    func fetchNB3DepthMap() {
        guard !isFetchingDepthMap else { return }
        guard GeminiSettingsStore.hasAPIKey() else {
            isShowingGeminiSettings = true
            errorMessage = "Add your BYOK Gemini API key to fetch a Nano Banana 3 depth map."
            return
        }
        let (maskID, cleanBase) = uncroppedMaskSourceForNB3()
        guard originalCIImage != nil else { return }

        errorMessage = nil
        successMessage = nil
        isFetchingDepthMap = true

        Task { [weak self] in
            defer {
                Task { @MainActor [weak self] in
                    self?.isFetchingDepthMap = false
                }
            }
            do {
                let depthResult = try await GeminiImageEditService.shared.fetchDepthMap(
                    for: cleanBase,
                    model: nil
                )
                let ok = await CoreImageProcessor.shared.setDepthMap(
                    rawDepth: depthResult.rawDepthImage,
                    guideImage: cleanBase,
                    sourceID: maskID,
                    whiteIsNear: true
                )
                guard let self else { return }
                if ok {
                    self.hasDepthMap = true
                    self.depthMapModelName = depthResult.modelName
                    self.depthMapElapsedSec = depthResult.elapsedSec
                    self.sessionCloudRunCount += 1
                    if self.activeDepthMask == nil {
                        self.activeDepthMask = .near
                    }
                    self.isShowingDepthHeatmap = false
                    self.selectedMaskOverlayTarget = "depth:range"
                    self.isShowingMaskOverlay = true
                    self.successMessage = String(
                        format: "NB3 depth map ready (%dx%d in %.1fs) · click photo or drag Near/Far to slice 3D layers locally.",
                        depthResult.width,
                        depthResult.height,
                        depthResult.elapsedSec
                    )
                    self.refreshMaskOverlay()
                } else {
                    self.errorMessage = "Could not normalize the returned Nano Banana 3 depth map."
                }
            } catch {
                self?.errorMessage = error.localizedDescription
            }
        }
    }

    /// Loads a local grayscale or NB3 depth PNG from disk for instant offline experimentation.
    func importDepthMapFromDisk() {
        guard originalCIImage != nil else { return }
        let panel = NSOpenPanel()
        panel.title = "Import Depth Map PNG"
        panel.message = "Select a grayscale or Nano Banana 3 depth map PNG aligned to this photo (white = near, black = far)."
        panel.allowedContentTypes = [.png, .jpeg, .tiff, .image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false

        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let data = try? Data(contentsOf: url),
              let rawCI = CIImage(data: data, options: [.colorSpace: NSNull(), .applyOrientationProperty: true]) else {
            errorMessage = "Could not read depth map image at \(url.lastPathComponent)."
            return
        }

        let (uncroppedID, uncroppedBase) = uncroppedMaskSourceForNB3()
        let (_, croppedBase, activeCrop) = activeMaskSourceForCurrentState()
        let useCroppedMatch: Bool
        if let activeCrop, !activeCrop.isFull,
           uncroppedBase.extent.height > 1, croppedBase.extent.height > 1, rawCI.extent.height > 1 {
            let rawAspect = Double(rawCI.extent.width / rawCI.extent.height)
            let uncropAspect = Double(uncroppedBase.extent.width / uncroppedBase.extent.height)
            let cropAspect = Double(croppedBase.extent.width / croppedBase.extent.height)
            useCroppedMatch = abs(rawAspect - cropAspect) < abs(rawAspect - uncropAspect) * 0.5
        } else {
            useCroppedMatch = false
        }
        let targetGuide = useCroppedMatch ? croppedBase : uncroppedBase
        let registeredCrop = useCroppedMatch ? activeCrop : nil

        Task { [weak self] in
            let ok = await CoreImageProcessor.shared.setDepthMap(
                rawDepth: rawCI,
                guideImage: targetGuide,
                sourceID: uncroppedID,
                whiteIsNear: true,
                registeredCropRect: registeredCrop
            )
            guard let self else { return }
            if ok {
                self.hasDepthMap = true
                self.depthMapModelName = "Imported (\(url.lastPathComponent))"
                self.depthMapElapsedSec = 0.05
                if self.activeDepthMask == nil {
                    self.activeDepthMask = .near
                }
                self.isShowingDepthHeatmap = false
                self.selectedMaskOverlayTarget = "depth:range"
                self.isShowingMaskOverlay = true
                self.successMessage = "Imported depth map (\(url.lastPathComponent)) · slice Near / Mid / Far locally on Metal."
                self.refreshMaskOverlay()
            } else {
                self.errorMessage = "Failed to align depth map to current photograph."
            }
        }
    }

    /// Applies an instant 3-layer non-destructive local Metal showcase across Near, Mid, and Far depth planes.
    func applyThreeLayerDepthGrade() {
        guard originalCIImage != nil, hasDepthMap else {
            errorMessage = "Fetch or import a depth map first to stylize Near, Mid, and Far depth layers."
            return
        }
        cancelInFlightProxyAndSettleTasks()
        errorMessage = nil
        recordUndoSnapshot()

        let nearWarmStep = FilterStep(
            filterName: "CITemperatureAndTint",
            target: "depth:near",
            parameters: ["temperature": .number(7200.0), "tint": .number(4.0)],
            isEnabled: true,
            depthMask: .near
        )
        let nearCrispStep = FilterStep(
            filterName: "CISharpenLuminance",
            target: "depth:near",
            parameters: ["sharpness": .number(0.45)],
            isEnabled: true,
            depthMask: .near
        )
        let midClarityStep = FilterStep(
            filterName: "Dehaze",
            target: "depth:mid",
            parameters: ["amount": .number(0.14), "clarity": .number(0.28)],
            isEnabled: true,
            depthMask: .mid
        )
        let farCoolStep = FilterStep(
            filterName: "CITemperatureAndTint",
            target: "depth:far",
            parameters: ["temperature": .number(5300.0), "tint": .number(-4.0)],
            isEnabled: true,
            depthMask: .far
        )
        let farAtmosphereStep = FilterStep(
            filterName: "Dehaze",
            target: "depth:far",
            parameters: ["amount": .number(-0.28), "clarity": .number(-0.10)],
            isEnabled: true,
            depthMask: .far
        )
        let farBokehStep = FilterStep(
            filterName: "DepthBokeh",
            target: "full",
            parameters: [
                "focusDepth": .number(0.16),
                "aperture": .number(1.9),
                "focusBand": .number(0.14),
                "radius": .number(14.0)
            ],
            isEnabled: true
        )

        let steps = [nearWarmStep, nearCrispStep, midClarityStep, farCoolStep, farAtmosphereStep, farBokehStep]
        let rawJSON = (try? String(data: JSONEncoder().encode(steps), encoding: .utf8)) ?? "[]"
        let turn = PromptTurn(
            userPrompt: "3D Depth Layers · Warm Near, Crisp Mid, Cool Misty Far",
            rawJSON: rawJSON,
            filterSteps: steps,
            generativeEdit: nil,
            routeKind: .filters,
            latencySec: 0.02,
            wasReset: false,
            statusNote: "Styled 3 independent depth planes locally on Metal (click any MASK: DEPTH pill to inspect)."
        )
        promptTurns.append(turn)
        syncActiveFilterStack()
        activeCanvasTool = .none
        isShowingMaskOverlay = false
        isShowingDepthHeatmap = false
        reapplyTimeline(useProxy: false)
    }

    /// Updates a specific step's depth band live (60fps proxy scrub + full-res settle).
    func updateStepDepthMask(stepId: UUID, newMask: DepthRangeMask) {
        var didChange = false
        for turnIdx in promptTurns.indices {
            for stepIdx in promptTurns[turnIdx].filterSteps.indices {
                if promptTurns[turnIdx].filterSteps[stepIdx].id == stepId {
                    if promptTurns[turnIdx].filterSteps[stepIdx].depthMask == newMask { return }
                    promptTurns[turnIdx].filterSteps[stepIdx].depthMask = newMask
                    promptTurns[turnIdx].filterSteps[stepIdx].target = "depth:range"
                    didChange = true
                    break
                }
            }
            if didChange { break }
        }
        guard didChange else { return }
        syncActiveFilterStack()
        if isShowingMaskOverlay && inspectedDepthMask != nil {
            inspectedDepthMask = newMask
            refreshMaskOverlay()
        }

        scheduleCoalescedProxyRender()
    }

    // MARK: - Nano Banana 3 Object Layers Tool (1-Call Segmentation & Referring Isolation)

    func beginObjectsTool() {
        guard originalCIImage != nil else { return }
        if activeCanvasTool == .crop {
            cancelCropMode()
        }
        isComparingOriginal = false
        isSplitComparing = false
        isShowingDepthHeatmap = false
        activeCanvasTool = .objects
        activeScopeTarget = nil
        inspectedCustomMask = nil
        inspectedDepthMask = nil
        inspectedObjectMask = nil

        if !allObjectLayers.isEmpty {
            if activeObjectMask == nil, let first = allObjectLayers.first {
                activeObjectMask = ObjectLayerMask(layer: first)
            }
            if let active = activeObjectMask {
                selectedMaskOverlayTarget = active.objectID
                isShowingMaskOverlay = true
                refreshMaskOverlay()
            }
        }
    }

    func finishObjectsTool() {
        activeCanvasTool = .none
        if isShowingMaskOverlay && selectedMaskOverlayTarget.hasPrefix("object:") {
            isShowingMaskOverlay = false
            maskOverlayTask?.cancel()
            maskOverlayNSImage = nil
            isLoadingMaskOverlay = false
        }
        if activeObjectMask?.isValid == true {
            requestFocusPrompt()
        }
    }

    func clearActiveObjectMask() {
        activeObjectMask = nil
        inspectedObjectMask = nil
        if activeCanvasTool == .objects {
            activeCanvasTool = .none
        }
        if isShowingMaskOverlay && selectedMaskOverlayTarget.hasPrefix("object:") {
            isShowingMaskOverlay = false
            maskOverlayTask?.cancel()
            maskOverlayNSImage = nil
            isLoadingMaskOverlay = false
        }
    }

    func selectDetectedObject(_ layer: DetectedObjectLayer) {
        let prevFeather = activeObjectMask?.feather ?? 0.08
        let keepInverted = (activeObjectMask?.objectID == layer.id) ? (activeObjectMask?.isInverted ?? false) : false
        activeObjectMask = ObjectLayerMask(layer: layer, feather: prevFeather, isInverted: keepInverted)
        activeDepthMask = nil
        activeCustomMask = nil
        activeScopeTarget = nil
        inspectedCustomMask = nil
        inspectedDepthMask = nil
        inspectedObjectMask = nil
        isShowingDepthHeatmap = false
        isComparingOriginal = false
        isSplitComparing = false
        selectedMaskOverlayTarget = layer.id
        isShowingMaskOverlay = true
        refreshMaskOverlay()
    }

    // MARK: - Unified Scene Layer Scope Selection (Foundation Vision & GPU Scopes)

    var isActiveScopeInverted: Bool {
        if let cm = activeCustomMask, cm.isValid { return cm.isInverted }
        if let om = activeObjectMask, om.isValid { return om.isInverted }
        if hasDepthMap, let dm = activeDepthMask, dm.isValid { return dm.isInverted }
        if let scope = activeScopeTarget { return scope.hasPrefix("!") }
        return false
    }

    func toggleActiveMaskInvert() {
        if var cm = activeCustomMask, cm.isValid {
            cm.isInverted.toggle()
            updateCustomMask(cm)
        } else if var om = activeObjectMask, om.isValid {
            om.isInverted.toggle()
            updateActiveObjectMask(om)
        } else if hasDepthMap, var dm = activeDepthMask, dm.isValid {
            dm.isInverted.toggle()
            updateActiveDepthMask(dm)
        } else if let scope = activeScopeTarget, scope != "full" {
            let flipped = FilterStep.toggledInvertedTarget(scope)
            activeScopeTarget = flipped
            selectedMaskOverlayTarget = flipped
            isShowingMaskOverlay = true
            refreshMaskOverlay()
        }
    }

    func selectFullImageScope() {
        activeScopeTarget = nil
        activeCustomMask = nil
        activeDepthMask = nil
        activeObjectMask = nil
        inspectedCustomMask = nil
        inspectedDepthMask = nil
        inspectedObjectMask = nil
        isShowingDepthHeatmap = false
        isShowingMaskOverlay = false
        maskOverlayTask?.cancel()
        maskOverlayNSImage = nil
        isLoadingMaskOverlay = false
        if activeCanvasTool == .mask || activeCanvasTool == .depth || activeCanvasTool == .objects {
            activeCanvasTool = .none
        }
    }

    func selectFoundationScope(_ target: String) {
        if target == "full" {
            selectFullImageScope()
            return
        }
        if activeCanvasTool == .crop {
            cancelCropMode()
        }
        activeCanvasTool = .none
        activeScopeTarget = target
        activeCustomMask = nil
        activeDepthMask = nil
        activeObjectMask = nil
        inspectedCustomMask = nil
        inspectedDepthMask = nil
        inspectedObjectMask = nil
        isShowingDepthHeatmap = false
        isComparingOriginal = false
        isSplitComparing = false
        selectedMaskOverlayTarget = target
        isShowingMaskOverlay = true
        refreshMaskOverlay()
    }

    func clearFoundationScope() {
        activeScopeTarget = nil
        if isShowingMaskOverlay {
            isShowingMaskOverlay = false
            maskOverlayTask?.cancel()
            maskOverlayNSImage = nil
            isLoadingMaskOverlay = false
        }
    }

    func populatePromptDraft(_ text: String) {
        promptText = text
        requestFocusPrompt()
    }

    func updateActiveObjectMask(_ mask: ObjectLayerMask) {
        activeObjectMask = mask
        inspectedObjectMask = nil
        isShowingDepthHeatmap = false
        selectedMaskOverlayTarget = mask.objectID
        isShowingMaskOverlay = true
        refreshMaskOverlay()
    }

    func toggleObjectMaskOverlay(_ mask: ObjectLayerMask) {
        if isShowingMaskOverlay && inspectedObjectMask == mask {
            isShowingMaskOverlay = false
            inspectedObjectMask = nil
            maskOverlayTask?.cancel()
            maskOverlayNSImage = nil
            isLoadingMaskOverlay = false
            return
        }
        if activeCanvasTool != .none && activeCanvasTool != .objects {
            activeCanvasTool = .none
            cropBackgroundNSImage = nil
        }
        isComparingOriginal = false
        isSplitComparing = false
        isShowingDepthHeatmap = false
        inspectedCustomMask = nil
        inspectedDepthMask = nil
        inspectedObjectMask = mask
        selectedMaskOverlayTarget = mask.objectID
        isShowingMaskOverlay = true
        refreshMaskOverlay()
    }

    /// 1-call Nano Banana 3 object detection: fetches flat-color segmentation map + JSON labels,
    /// extracts & edge-snaps every detected object via `CIGuidedFilter`, and caches them locally.
    func detectNB3ObjectLayers() {
        guard !isDetectingObjects && !isIsolatingCustomObject else { return }
        guard GeminiSettingsStore.hasAPIKey() else {
            isShowingGeminiSettings = true
            errorMessage = "Add your BYOK Gemini API key to detect object layers with Nano Banana 3."
            return
        }
        let (maskID, cleanBase) = uncroppedMaskSourceForNB3()
        guard originalCIImage != nil else { return }
        let preservedCustomIDs = Set(customObjectLayers.map(\.id))

        errorMessage = nil
        successMessage = nil
        isDetectingObjects = true

        Task { [weak self] in
            defer {
                Task { @MainActor [weak self] in
                    self?.isDetectingObjects = false
                }
            }
            do {
                let result = try await GeminiImageEditService.shared.detectObjectLayers(for: cleanBase)
                let verified = await CoreImageProcessor.shared.registerObjectLayers(
                    rawSegImage: result.rawSegmentationImage,
                    entries: result.entries,
                    guideImage: cleanBase,
                    sourceID: maskID,
                    preservingIDs: preservedCustomIDs
                )
                guard let self else { return }
                if verified.isEmpty {
                    self.errorMessage = "Nano Banana 3 did not return distinct object masks for this photo. Try typing a specific object name in Isolate."
                    return
                }
                self.detectedObjectLayers = verified
                self.sessionCloudRunCount += 1
                if let first = verified.first {
                    self.selectDetectedObject(first)
                }
                self.successMessage = String(
                    format: "Detected %d object layer(s) in %.1fs · click any pill and apply local filters or prompts.",
                    verified.count,
                    result.elapsedSec
                )
            } catch {
                self?.errorMessage = error.localizedDescription
            }
        }
    }

    /// Referring segmentation for a specific user-typed object (e.g., "jacket", "coffee cup", "sky").
    func isolateCustomObjectLayer(_ rawQuery: String) {
        let query = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, !isDetectingObjects, !isIsolatingCustomObject else { return }
        guard GeminiSettingsStore.hasAPIKey() else {
            isShowingGeminiSettings = true
            errorMessage = "Add your BYOK Gemini API key to isolate objects with Nano Banana 3."
            return
        }
        let (maskID, cleanBase) = uncroppedMaskSourceForNB3()
        guard originalCIImage != nil else { return }

        errorMessage = nil
        successMessage = nil
        isIsolatingCustomObject = true

        Task { [weak self] in
            defer {
                Task { @MainActor [weak self] in
                    self?.isIsolatingCustomObject = false
                }
            }
            do {
                let result = try await GeminiImageEditService.shared.fetchSingleObjectMask(
                    for: cleanBase,
                    objectPrompt: query
                )
                let slug = GeminiImageEditService.slugify(query)
                let autoIDs = Set(self?.detectedObjectLayers.map(\.id) ?? [])
                var objID = "object:\(slug)"
                if autoIDs.contains(objID) {
                    objID = "object:\(slug)_custom"
                }
                let paletteIdx = (self?.allObjectLayers.count ?? 0) % GeminiImageEditService.segmentationPalette.count
                let hex = GeminiImageEditService.segmentationPalette[paletteIdx].hex
                let prettyLabel = query.prefix(1).uppercased() + query.dropFirst()

                let layer = await CoreImageProcessor.shared.registerSingleObjectMask(
                    rawMaskImage: result.rawMaskImage,
                    id: objID,
                    label: prettyLabel,
                    hexColor: hex,
                    guideImage: cleanBase,
                    sourceID: maskID
                )
                guard let self else { return }
                guard let layer else {
                    self.errorMessage = "Could not find \"\(query)\" in this photograph."
                    return
                }
                self.sessionCloudRunCount += 1
                if let existingIdx = self.customObjectLayers.firstIndex(where: { $0.id == layer.id }) {
                    self.customObjectLayers[existingIdx] = layer
                } else {
                    self.customObjectLayers.insert(layer, at: 0)
                }
                self.customObjectQueryText = ""
                self.selectDetectedObject(layer)
                self.successMessage = String(
                    format: "Isolated \"%@\" in %.1fs · local filters and prompts now target only this object.",
                    layer.label,
                    result.elapsedSec
                )
            } catch {
                self?.errorMessage = error.localizedDescription
            }
        }
    }

    func removeCustomObjectLayer(_ layer: DetectedObjectLayer) {
        customObjectLayers.removeAll { $0.id == layer.id }
        if activeObjectMask?.objectID == layer.id {
            clearActiveObjectMask()
        } else if isShowingMaskOverlay && selectedMaskOverlayTarget == layer.id {
            isShowingMaskOverlay = false
            maskOverlayTask?.cancel()
            maskOverlayNSImage = nil
            isLoadingMaskOverlay = false
        }
    }

    // MARK: - Segmentation & GPU Mask Rubylith Overlay Inspection

    func toggleMaskOverlay(target: String? = nil) {
        if activeCanvasTool == .crop {
            cancelCropMode()
        }
        if let target, target != "full" {
            if isShowingMaskOverlay && selectedMaskOverlayTarget == target && inspectedCustomMask == nil && inspectedDepthMask == nil && inspectedObjectMask == nil {
                isShowingMaskOverlay = false
                isShowingDepthHeatmap = false
                maskOverlayTask?.cancel()
                maskOverlayNSImage = nil
                isLoadingMaskOverlay = false
                return
            }
            inspectedCustomMask = nil
            inspectedDepthMask = nil
            inspectedObjectMask = nil
            isShowingDepthHeatmap = (target == "depth:map")
            isComparingOriginal = false
            isSplitComparing = false
            selectedMaskOverlayTarget = target
            isShowingMaskOverlay = true
            refreshMaskOverlay()
            return
        }

        if isShowingMaskOverlay {
            isShowingMaskOverlay = false
            inspectedCustomMask = nil
            inspectedDepthMask = nil
            inspectedObjectMask = nil
            isShowingDepthHeatmap = false
            maskOverlayTask?.cancel()
            maskOverlayNSImage = nil
            isLoadingMaskOverlay = false
        } else {
            inspectedCustomMask = nil
            inspectedDepthMask = nil
            inspectedObjectMask = nil
            isShowingDepthHeatmap = false
            isComparingOriginal = false
            isSplitComparing = false
            if let cm = activeCustomMask, cm.isValid {
                selectedMaskOverlayTarget = "region"
            } else if let om = activeObjectMask, om.isValid {
                selectedMaskOverlayTarget = om.objectID
            } else if hasDepthMap, let dm = activeDepthMask, dm.isValid {
                selectedMaskOverlayTarget = "depth:range"
            } else if let firstActiveStep = activeFilterStack.reversed().first(where: { $0.isEnabled && ($0.target != "full" || $0.customMask?.isValid == true || $0.depthMask?.isValid == true || $0.objectMask?.isValid == true) }) {
                if let stepObj = firstActiveStep.objectMask, stepObj.isValid {
                    inspectedObjectMask = stepObj
                    selectedMaskOverlayTarget = stepObj.objectID
                } else if let stepMask = firstActiveStep.customMask, stepMask.isValid {
                    inspectedCustomMask = stepMask
                    selectedMaskOverlayTarget = "region"
                } else if let stepDepth = firstActiveStep.depthMask, stepDepth.isValid {
                    inspectedDepthMask = stepDepth
                    selectedMaskOverlayTarget = "depth:range"
                } else {
                    selectedMaskOverlayTarget = firstActiveStep.target
                }
            } else if !availableMaskOverlayTargets.contains(selectedMaskOverlayTarget) {
                selectedMaskOverlayTarget = availableMaskOverlayTargets.first ?? "subject"
            }
            isShowingMaskOverlay = true
            refreshMaskOverlay()
        }
    }

    func selectMaskOverlayTarget(_ target: String) {
        guard target != "full" else { return }
        inspectedCustomMask = nil
        inspectedDepthMask = nil
        inspectedObjectMask = nil
        isShowingDepthHeatmap = (target == "depth:map")
        selectedMaskOverlayTarget = target
        isComparingOriginal = false
        isSplitComparing = false
        isShowingMaskOverlay = true
        refreshMaskOverlay()
    }

    func refreshMaskOverlay() {
        maskOverlayTask?.cancel()
        guard isShowingMaskOverlay else {
            maskOverlayNSImage = nil
            isLoadingMaskOverlay = false
            return
        }
        guard let displayCI = currentCIImage ?? originalCIImage else { return }
        let target = selectedMaskOverlayTarget
        let customMaskToRender: CustomMaskRegion? = inspectedCustomMask ?? (target == "region" ? activeCustomMask : nil)
        let depthMaskToRender: DepthRangeMask? = inspectedDepthMask ?? (target == "depth:range" ? activeDepthMask : nil)
        let objectMaskToRender: ObjectLayerMask? = inspectedObjectMask ?? (target == activeObjectMask?.objectID ? activeObjectMask : nil)
        let showHeatmap = isShowingDepthHeatmap || target == "depth:map"
        let (maskID, maskSourceImg, cropRect) = activeMaskSourceForCurrentState()
        isLoadingMaskOverlay = true

        maskOverlayTask = Task { [weak self] in
            let overlay = await CoreImageProcessor.shared.renderMaskOverlayImage(
                for: target,
                over: displayCI,
                maskSourceID: maskID,
                maskSourceImage: maskSourceImg,
                cropRect: cropRect,
                customMask: customMaskToRender,
                depthMask: depthMaskToRender,
                objectMask: objectMaskToRender,
                showDepthHeatmap: showHeatmap
            )
            guard !Task.isCancelled, let self, self.isShowingMaskOverlay, self.selectedMaskOverlayTarget == target else {
                return
            }
            self.maskOverlayNSImage = overlay
            self.isLoadingMaskOverlay = false
        }
    }

    /// Generates clean copy-pasteable Swift code reproducing the turn's Core Image / Metal filter chain.
    func copySwiftCode(forTurnId turnId: UUID) {
        guard let turn = promptTurns.first(where: { $0.id == turnId }) else { return }
        var lines: [String] = []
        lines.append("import CoreImage")
        lines.append("")
        lines.append("// PromptRoom Pipeline: \"\(turn.modelPrompt)\"")
        lines.append("var image: CIImage = inputImage")
        if let gen = turn.generativeEdit {
            lines.append("// Cloud Step (\(gen.modelName)): \"\(gen.editPrompt)\"")
        }
        for (idx, step) in turn.filterSteps.enumerated() {
            let varName = "step\(idx + 1)"
            let sortedKeys = step.parameters.keys.sorted()
            let targetNote = step.customMask.map { "custom mask: \($0.badgeLabel), feather: \(Int(($0.feather * 100).rounded()))%" } ?? "target: \(step.target)"
            if MetalFilterEngine.shared.isCustomFilter(step.filterName) {
                let paramPairs = sortedKeys.compactMap { k -> String? in
                    guard let v = step.parameters[k] else { return nil }
                    switch v {
                    case .number(let d): return "\"\(k)\": .number(\(String(format: "%.3f", d)))"
                    case .boolean(let b): return "\"\(k)\": .boolean(\(b))"
                    case .string(let s): return "\"\(k)\": .string(\"\(s)\")"
                    }
                }.joined(separator: ", ")
                lines.append("if let \(varName) = MetalFilterEngine.shared.apply(filterName: \"\(step.filterName)\", parameters: [\(paramPairs)], to: image, extent: image.extent) {")
                lines.append("    image = \(varName) // \(targetNote)")
                lines.append("}")
            } else {
                var ciPairs: [String] = []
                for k in sortedKeys {
                    guard let v = step.parameters[k] else { continue }
                    let ciKey = k.hasPrefix("input") ? k : "input" + k.prefix(1).uppercased() + k.dropFirst()
                    switch v {
                    case .number(let d): ciPairs.append("\"\(ciKey)\": \(String(format: "%.3f", d))")
                    case .boolean(let b): ciPairs.append("\"\(ciKey)\": \(b)")
                    case .string(let s): ciPairs.append("\"\(ciKey)\": \"\(s)\"")
                    }
                }
                if ciPairs.isEmpty {
                    lines.append("image = image.applyingFilter(\"\(step.filterName)\") // \(targetNote)")
                } else {
                    lines.append("image = image.applyingFilter(\"\(step.filterName)\", parameters: [\(ciPairs.joined(separator: ", "))]) // \(targetNote)")
                }
            }
        }

        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(lines.joined(separator: "\n"), forType: .string)
        successMessage = "Copied Swift Core Image snippet to clipboard."
    }

    func cancelCurrentOperation() {
        activeOperationTask?.cancel()
        activeOperationTask = nil
        isProcessing = false
        successMessage = "Cancelled in-flight edit."
    }

    // MARK: - BYOK Gemini Settings

    func saveGeminiSettings(
        apiKeyInput: String?,
        model: GeminiImageModel,
        customModel: String,
        confirmBeforeCloud: Bool
    ) {
        if let apiKeyInput {
            let trimmed = apiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                GeminiSettingsStore.saveAPIKey(trimmed)
            }
        }
        GeminiSettingsStore.selectedModel = model
        GeminiSettingsStore.customModelOverride = customModel
        GeminiSettingsStore.confirmBeforeCloudEdit = confirmBeforeCloud

        hasGeminiAPIKey = GeminiSettingsStore.hasAPIKey()
        selectedGeminiModel = GeminiSettingsStore.selectedModel
        customGeminiModel = GeminiSettingsStore.customModelOverride
        confirmBeforeCloudEdit = GeminiSettingsStore.confirmBeforeCloudEdit
        successMessage = "Saved Gemini settings (\(effectiveGeminiModelName))."
    }

    func clearGeminiAPIKey() {
        GeminiSettingsStore.deleteAPIKey()
        hasGeminiAPIKey = GeminiSettingsStore.hasAPIKey()
        successMessage = "Removed saved Gemini API key."
    }

    func importGeminiKeyFromKeychain() {
        if GeminiSettingsStore.importKeyFromLegacyKeychain() {
            hasGeminiAPIKey = GeminiSettingsStore.hasAPIKey()
            successMessage = GeminiSettingsStore.hasStableDeveloperSignature
                ? "Migrated Gemini API key to signed PromptRoom Keychain entry (no more startup prompts)."
                : "Migrated Gemini API key to local private storage."
        } else {
            errorMessage = "No legacy Gemini API key was found in macOS Keychain."
        }
    }

    // MARK: - Image Loading (Samples, Filesystem, Photos Picker, Drag & Drop, AI Generate)

    func loadSamplePhoto(_ sample: BundledSamplePhoto) {
        var candidates: [URL] = []
        if let bundled = Bundle.main.resourceURL?.appendingPathComponent("Samples/\(sample.fileName)") {
            candidates.append(bundled)
        }
        if let devRoot = ProcessInfo.processInfo.environment["PROMPTROOM_DEV_ROOT"], !devRoot.isEmpty {
            candidates.append(URL(fileURLWithPath: "\(devRoot)/Resources/Samples/\(sample.fileName)"))
            candidates.append(URL(fileURLWithPath: "\(devRoot)/macApp/Resources/Samples/\(sample.fileName)"))
        }
        for url in candidates {
            if FileManager.default.fileExists(atPath: url.path),
               let ciImg = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]) {
                setNewBaseImage(ciImg, name: sample.displayName)
                return
            }
        }
        loadBuiltInFallbackGradient()
    }

    func openFilesystemPanel() {
        let panel = NSOpenPanel()
        panel.title = "Choose an Image"
        panel.allowedContentTypes = [.image, .jpeg, .png, .heic, .tiff]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false

        if panel.runModal() == .OK, let url = panel.url {
            loadImage(from: url)
        }
    }

    func loadImage(from url: URL) {
        let accessed = url.startAccessingSecurityScopedResource()
        defer {
            if accessed {
                url.stopAccessingSecurityScopedResource()
            }
        }

        guard let ciImg = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]) else {
            errorMessage = "Could not load image from \(url.lastPathComponent)."
            return
        }

        setNewBaseImage(ciImg, name: url.lastPathComponent)
    }

    func loadImage(from data: Data, name: String = "Photos Picker Image") {
        guard let ciImg = CIImage(data: data, options: [.applyOrientationProperty: true]) else {
            errorMessage = "Could not decode selected photo data."
            return
        }

        setNewBaseImage(ciImg, name: name)
    }

    /// Generates a brand-new base photograph via Gemini Nano Banana (BYOK) and loads it onto the canvas.
    func generateNewBaseImage(prompt: String, aspectRatio: String?) {
        let trimmed = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isProcessing else { return }

        errorMessage = nil
        successMessage = nil

        activeOperationTask?.cancel()
        activeOperationTask = Task {
            isProcessing = true
            processingStatusText = "Generating image with Gemini (\(effectiveGeminiModelName))…"
            defer {
                isProcessing = false
                activeOperationTask = nil
            }

            do {
                let t0 = Date()
                let result = try await GeminiImageEditService.shared.generateImage(
                    prompt: trimmed,
                    aspectRatio: aspectRatio,
                    model: effectiveGeminiModelName
                )
                try Task.checkCancellation()
                let dt = Date().timeIntervalSince(t0)
                sessionCloudRunCount += 1
                let shortTitle = trimmed.count > 34 ? String(trimmed.prefix(34)) + "…" : trimmed
                setNewBaseImage(result.image, name: "AI: \(shortTitle)")
                successMessage = "Generated \(result.width)×\(result.height) image in \(String(format: "%.1fs", dt))."
            } catch is CancellationError {
                return
            } catch {
                lastFailedPrompt = trimmed
                errorMessage = error.localizedDescription
            }
        }
    }

    private func loadBuiltInFallbackGradient() {
        let rect = CGRect(x: 0, y: 0, width: 960, height: 640)
        let grad = CIFilter(
            name: "CILinearGradient",
            parameters: [
                "inputPoint0": CIVector(x: 0, y: 640),
                "inputPoint1": CIVector(x: 960, y: 0),
                "inputColor0": CIColor(red: 0.96, green: 0.42, blue: 0.25),
                "inputColor1": CIColor(red: 0.16, green: 0.28, blue: 0.68)
            ]
        )?.outputImage?.cropped(to: rect)
        setNewBaseImage(grad ?? CIImage(color: .gray).cropped(to: rect), name: "Sample Gradient")
    }

    private static func makeProxyCIImage(from image: CIImage, maxDimension: CGFloat = 1280) -> CIImage {
        let ext = image.extent
        guard !ext.isEmpty, ext.width.isFinite, ext.height.isFinite else { return image }
        let maxSide = max(ext.width, ext.height)
        guard maxSide > maxDimension else { return image }
        let scale = maxDimension / maxSide
        return image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
    }

    private func setNewBaseImage(_ ciImage: CIImage, name: String) {
        cancelInFlightProxyAndSettleTasks()
        renderTask?.cancel()
        cropPreviewTask?.cancel()
        croppedOriginalTask?.cancel()
        renderGeneration &+= 1
        let generation = renderGeneration
        baseImageID = UUID()
        originalCIImage = ciImage
        originalProxyCIImage = Self.makeProxyCIImage(from: ciImage)
        currentCIImage = ciImage
        selectedImageName = name
        let ext = ciImage.extent.integral
        imagePixelDimensions = "\(Int(ext.width)) × \(Int(ext.height))"
        promptTurns.removeAll()
        activeFilterStack.removeAll()
        undoStack.removeAll()
        redoStack.removeAll()
        generativeResultsByTurnID.removeAll()
        generativeProxyByTurnID.removeAll()
        generativeBaseByTurnID.removeAll()
        generativeBaseProxyByTurnID.removeAll()
        generativeMaskIDsByTurnID.removeAll()
        generativeCropByTurnID.removeAll()
        pendingCloudEdit = nil
        activeCanvasTool = .none
        appliedCropRect = nil
        draftCropRect = .full
        selectedCropAspect = .free
        cropBackgroundNSImage = nil
        croppedOriginalNSImage = nil
        activeCustomMask = nil
        inspectedCustomMask = nil
        activeScopeTarget = nil
        hasDepthMap = false
        depthMapModelName = nil
        depthMapElapsedSec = nil
        isFetchingDepthMap = false
        activeDepthMask = nil
        inspectedDepthMask = nil
        isShowingDepthHeatmap = false
        lastSampledDepth = nil
        detectedObjectLayers.removeAll()
        customObjectLayers.removeAll()
        isDetectingObjects = false
        isIsolatingCustomObject = false
        activeObjectMask = nil
        inspectedObjectMask = nil
        customObjectQueryText = ""
        isComparingOriginal = false
        isSplitComparing = false
        isShowingMaskOverlay = false
        maskOverlayTask?.cancel()
        maskOverlayNSImage = nil
        isLoadingMaskOverlay = false
        zoomScale = 1.0
        panOffset = .zero
        errorMessage = nil
        syncActiveFilterStack()

        renderTask = Task { [weak self] in
            await CoreImageProcessor.shared.invalidateMaskCache()
            let rendered = await CoreImageProcessor.shared.renderNSImage(from: ciImage)
            guard !Task.isCancelled, let self, self.renderGeneration == generation else { return }
            self.originalNSImage = rendered
            self.displayedNSImage = rendered
        }
    }

    // MARK: - Undo / Redo Snapshot Helpers

    private func recordUndoSnapshot() {
        undoStack.append(UndoSnapshot(turns: promptTurns, cropRect: appliedCropRect))
        if undoStack.count > 40 {
            undoStack.removeFirst()
        }
        redoStack.removeAll()
    }

    func undo() {
        cancelInFlightProxyAndSettleTasks()
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(UndoSnapshot(turns: promptTurns, cropRect: appliedCropRect))
        let cropChanged = appliedCropRect != previous.cropRect
        promptTurns = previous.turns
        appliedCropRect = previous.cropRect
        if cropChanged {
            draftCropRect = appliedCropRect ?? .full
            refreshCropDerivedMetadata()
        }
        syncActiveFilterStack()
        reapplyTimeline(useProxy: false)
    }

    func redo() {
        cancelInFlightProxyAndSettleTasks()
        guard let next = redoStack.popLast() else { return }
        undoStack.append(UndoSnapshot(turns: promptTurns, cropRect: appliedCropRect))
        let cropChanged = appliedCropRect != next.cropRect
        promptTurns = next.turns
        appliedCropRect = next.cropRect
        if cropChanged {
            draftCropRect = appliedCropRect ?? .full
            refreshCropDerivedMetadata()
        }
        syncActiveFilterStack()
        reapplyTimeline(useProxy: false)
    }

    func undoLastTurn() {
        if canUndo {
            undo()
        } else {
            resetToOriginal()
        }
    }

    // MARK: - Prompt Submission & Hybrid Routing

    func submitCurrentPrompt() {
        let text = promptText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isProcessing else { return }
        if !isLocalAIReady && routingMode != .aiEdit {
            errorMessage = "Gemma 4 is still setting up. Switch route to Gemini AI or add a manual CIFilter while it finishes."
            return
        }
        promptText = ""

        activeOperationTask?.cancel()
        activeOperationTask = Task {
            await processUserPrompt(text, forceVision: useVisionForPrompt, modeOverride: nil)
            activeOperationTask = nil
        }
    }

    /// Curated Presets auto-decide whether they require Vision (`usesVision`) and stay 100% local Core Image.
    func applyQuickPrompt(_ preset: String, displayTitle: String? = nil, usesVision: Bool = false) {
        guard !isProcessing else { return }
        guard isLocalAIReady else {
            errorMessage = "Presets unlock automatically once Gemma 4 finishes setting up. Try Subject Mask, CIFilter, or Gemini AI meanwhile."
            return
        }
        activeOperationTask?.cancel()
        activeOperationTask = Task {
            await processUserPrompt(
                preset,
                displayPromptOverride: displayTitle,
                forceVision: usesVision,
                modeOverride: .filtersOnly
            )
            activeOperationTask = nil
        }
    }

    /// Applies a pre-compiled deterministic preset stack immediately on Metal (zero LLM latency, works even before Gemma 4 finishes downloading).
    func applyInstantPreset(title: String, promptDescription: String, steps: [FilterStep]) {
        guard let baseImage = currentCIImage ?? originalCIImage else {
            errorMessage = "Please select an image first."
            return
        }
        guard !isProcessing else { return }

        let freshSteps = steps.map { $0.clonedWithNewID() }
        errorMessage = nil
        pendingCloudEdit = nil
        activeOperationTask?.cancel()
        activeOperationTask = Task {
            let t0 = Date()
            isProcessing = true
            processingStatusText = "Rendering \(title) on Metal…"
            defer {
                isProcessing = false
                activeOperationTask = nil
            }

            do {
                recordUndoSnapshot()
                let (activeMaskID, activeMaskImg, activeCrop) = activeMaskSourceForCurrentState()
                let result = try await CoreImageProcessor.shared.applyAndRender(
                    steps: freshSteps,
                    to: baseImage,
                    maskSourceID: activeMaskID,
                    maskSourceImage: activeMaskImg,
                    cropRect: activeCrop,
                    promptContext: promptDescription
                )
                try Task.checkCancellation()

                let dt = Date().timeIntervalSince(t0)
                sessionLocalRunCount += 1
                currentCIImage = result.image
                displayedNSImage = result.nsImage

                let rawJSON = (try? String(data: JSONEncoder().encode(freshSteps), encoding: .utf8)) ?? "[]"
                let turn = PromptTurn(
                    userPrompt: title,
                    modelPrompt: promptDescription,
                    plannedTasks: [],
                    translatedIntent: nil,
                    rawJSON: rawJSON,
                    filterSteps: freshSteps,
                    generativeEdit: nil,
                    routeKind: .manual,
                    latencySec: dt,
                    llmLatencySec: nil,
                    visionLatencySec: result.visionLatencySec > 0.001 ? result.visionLatencySec : nil,
                    gpuLatencySec: result.gpuLatencySec,
                    wasReset: false,
                    statusNote: "Applied \(result.appliedNames.count) instant Metal filter(s)."
                )
                promptTurns.append(turn)
                syncActiveFilterStack()
                if isShowingMaskOverlay {
                    refreshMaskOverlay()
                }
            } catch is CancellationError {
                return
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func autoEnhanceWithVision() {
        applyQuickPrompt("Auto enhance this photo", displayTitle: "Smart Balance", usesVision: true)
    }

    /// Loads a turn's prompt back into the composer for quick iteration.
    func loadTurnPromptIntoComposer(turnId: UUID) {
        guard let turn = promptTurns.first(where: { $0.id == turnId }) else { return }
        promptText = turn.modelPrompt
        requestFocusPrompt()
    }

    /// 1-click escape hatch: re-runs a filter-only turn directly through Gemini Nano Banana AI Edit.
    func retryTurnWithAIEdit(turnId: UUID) {
        guard !isProcessing,
              let idx = promptTurns.firstIndex(where: { $0.id == turnId }) else { return }
        let promptToRetry = promptTurns[idx].modelPrompt
        let displayTitle = promptTurns[idx].userPrompt

        recordUndoSnapshot()
        for sIdx in promptTurns[idx].filterSteps.indices {
            promptTurns[idx].filterSteps[sIdx].isEnabled = false
        }
        syncActiveFilterStack()

        activeOperationTask?.cancel()
        activeOperationTask = Task {
            await reapplyTimelineSync()
            await processUserPrompt(
                promptToRetry,
                displayPromptOverride: displayTitle,
                forceVision: false,
                modeOverride: .aiEdit
            )
            activeOperationTask = nil
        }
    }

    func approvePendingCloudEdit() {
        guard let pending = pendingCloudEdit, !isProcessing else { return }
        pendingCloudEdit = nil
        activeOperationTask?.cancel()
        activeOperationTask = Task {
            await executeGenerativeAndFilters(
                displayPrompt: pending.displayPrompt,
                modelPrompt: pending.modelPrompt,
                plannedTasks: pending.plannedTasks,
                generativePrompt: pending.generativePrompt,
                followUpFilterSteps: pending.followUpFilterSteps,
                rawJSON: pending.rawJSON,
                translatedIntent: pending.translatedIntent,
                wasResetFirst: pending.wasResetFirst,
                customMask: pending.customMask,
                llmLatencySec: pending.llmLatencySec,
                promptTokens: pending.promptTokens,
                completionTokens: pending.completionTokens
            )
            activeOperationTask = nil
        }
    }

    func fallbackPendingCloudEditToFilters() {
        guard let pending = pendingCloudEdit, !isProcessing else { return }
        pendingCloudEdit = nil
        activeOperationTask?.cancel()
        activeOperationTask = Task {
            await runModelAndApplyPlan(
                modelPrompt: pending.modelPrompt,
                displayPrompt: pending.displayPrompt,
                wasResetFirst: pending.wasResetFirst,
                forceVision: useVisionForPrompt,
                effectiveMode: .filtersOnly
            )
            activeOperationTask = nil
        }
    }

    func cancelPendingCloudEdit() {
        pendingCloudEdit = nil
    }

    func processUserPrompt(
        _ rawPrompt: String,
        displayPromptOverride: String? = nil,
        forceVision: Bool = false,
        modeOverride: EditRoutingMode? = nil
    ) async {
        guard originalCIImage != nil else {
            errorMessage = "Please select an image first."
            return
        }

        errorMessage = nil
        pendingCloudEdit = nil
        let effectiveMode = modeOverride ?? routingMode
        let shownPrompt = displayPromptOverride ?? rawPrompt
        let intent = GemmaModelService.shared.classifyIntent(for: rawPrompt)

        switch intent {
        case .cancelAllPrevious:
            resetToOriginal()
            return

        case .undoLast:
            undoLastTurn()
            return

        case .cancelPreviousAndApply(let newPrompt):
            resetToOriginal()
            await runModelAndApplyPlan(
                modelPrompt: newPrompt,
                displayPrompt: shownPrompt,
                wasResetFirst: true,
                forceVision: forceVision,
                effectiveMode: effectiveMode
            )

        case .applyOnTop(let prompt):
            await runModelAndApplyPlan(
                modelPrompt: prompt,
                displayPrompt: shownPrompt,
                wasResetFirst: false,
                forceVision: forceVision,
                effectiveMode: effectiveMode
            )
        }
    }

    private func runModelAndApplyPlan(
        modelPrompt: String,
        displayPrompt: String,
        wasResetFirst: Bool,
        forceVision: Bool,
        effectiveMode: EditRoutingMode
    ) async {
        guard let baseImage = currentCIImage ?? originalCIImage else { return }

        let t0 = Date()
        isProcessing = true
        processingStatusText = effectiveMode == .aiEdit
            ? "Sending edit to Gemini Nano Banana…"
            : (forceVision ? "Inspecting photo with Gemma 4 Vision…" : "Compiling filters with Gemma 4 E4B on Metal…")

        do {
            let trailingStack = wasResetFirst ? [] : trailingFiltersAfterLatestGenerativeCheckpoint()
            let scopedRegionCandidate: CustomMaskRegion? = (activeCustomMask?.isValid == true) ? activeCustomMask : nil
            let hasExplicitActiveScope = (scopedRegionCandidate != nil)
                || (activeObjectMask?.isValid == true)
                || (hasDepthMap && activeDepthMask?.isValid == true)
                || (activeScopeTarget != nil)
            var availableLayers: [String] = []
            if !hasExplicitActiveScope {
                if hasDepthMap {
                    availableLayers.append(contentsOf: ["depth:near", "depth:mid", "depth:far"])
                }
                for obj in allObjectLayers where !availableLayers.contains(obj.id) {
                    availableLayers.append(obj.id)
                }
            }

            let plan = try await GemmaModelService.shared.fetchEditPlan(
                for: modelPrompt,
                image: baseImage,
                activeStack: trailingStack,
                availableLayerTargets: availableLayers,
                forceVision: forceVision,
                routingMode: effectiveMode,
                onStateChange: { [weak self] newState in
                    Task { @MainActor [weak self] in
                        self?.modelState = newState
                    }
                }
            )
            try Task.checkCancellation()

            if let pTok = plan.promptTokenCount { sessionPromptTokens += pTok }
            if let gTok = plan.generationTokenCount { sessionCompletionTokens += gTok }

            let scopedRegion: CustomMaskRegion? = (activeCustomMask?.isValid == true) ? activeCustomMask : nil

            if let genPrompt = plan.generativePrompt,
               effectiveMode == .auto,
               confirmBeforeCloudEdit {
                isProcessing = false
                pendingCloudEdit = PendingCloudEdit(
                    displayPrompt: displayPrompt,
                    modelPrompt: modelPrompt,
                    plannedTasks: plan.plannedTasks,
                    generativePrompt: genPrompt,
                    followUpFilterSteps: plan.filterSteps,
                    rawJSON: plan.rawJSON,
                    translatedIntent: plan.translatedIntent,
                    wasResetFirst: wasResetFirst,
                    customMask: scopedRegion,
                    llmLatencySec: plan.llmLatencySec,
                    promptTokens: plan.promptTokenCount,
                    completionTokens: plan.generationTokenCount
                )
                return
            }

            if let genPrompt = plan.generativePrompt {
                if activeCanvasTool == .mask {
                    activeCanvasTool = .none
                }
                isProcessing = false
                await executeGenerativeAndFilters(
                    displayPrompt: displayPrompt,
                    modelPrompt: modelPrompt,
                    plannedTasks: plan.plannedTasks,
                    generativePrompt: genPrompt,
                    followUpFilterSteps: plan.filterSteps,
                    rawJSON: plan.rawJSON,
                    translatedIntent: plan.translatedIntent,
                    wasResetFirst: wasResetFirst,
                    customMask: scopedRegion,
                    llmLatencySec: plan.llmLatencySec,
                    promptTokens: plan.promptTokenCount,
                    completionTokens: plan.generationTokenCount
                )
                return
            }

            // Pure local Core Image path
            if activeCanvasTool == .mask || activeCanvasTool == .depth || activeCanvasTool == .objects {
                activeCanvasTool = .none
            }
            let scopedObject: ObjectLayerMask? = (activeObjectMask?.isValid == true) ? activeObjectMask : nil
            let scopedDepth: DepthRangeMask? = (hasDepthMap && activeDepthMask?.isValid == true) ? activeDepthMask : nil
            let scopedFoundation: String? = activeScopeTarget

            var stepsToApply = plan.filterSteps
            var didModifyStepMasks = false
            let fullFrameOnlySpatialFilters: Set<String> = ["DepthBokeh", "PerspectiveTilt", "TiltShift"]
            let planExplicitlyTargetsDynamicLayer = stepsToApply.contains {
                $0.target.hasPrefix("depth:") || $0.target.hasPrefix("object:")
            }

            if plan.replacesActiveStack {
                let previousTrailingStack = trailingStack
                struct MaskCarryOver: Equatable {
                    let target: String
                    let customMask: CustomMaskRegion?
                    let depthMask: DepthRangeMask?
                    let objectMask: ObjectLayerMask?
                }
                let nonFullSignatures: [MaskCarryOver] = previousTrailingStack.compactMap { prev in
                    guard prev.customMask != nil || prev.depthMask != nil || prev.objectMask != nil || prev.target != "full" else {
                        return nil
                    }
                    return MaskCarryOver(
                        target: prev.target,
                        customMask: prev.customMask,
                        depthMask: prev.depthMask,
                        objectMask: prev.objectMask
                    )
                }
                let sharedSingleMask: MaskCarryOver? = {
                    guard !previousTrailingStack.isEmpty,
                          nonFullSignatures.count == previousTrailingStack.count,
                          let first = nonFullSignatures.first,
                          nonFullSignatures.allSatisfy({ $0 == first }) else {
                        return nil
                    }
                    return first
                }()

                var usedPreviousIndices = Set<Int>()
                for idx in stepsToApply.indices {
                    let stepTarget = stepsToApply[idx].target
                    let canon = CoreImageProcessor.shared.resolveCanonicalFilterName(stepsToApply[idx].filterName)
                        ?? stepsToApply[idx].filterName
                    if fullFrameOnlySpatialFilters.contains(canon) && stepTarget == "full" {
                        continue
                    }
                    let chan = (canon == "HSLAdjust") ? (stepsToApply[idx].parameters["channel"]?.stringValue ?? "") : ""

                    if stepTarget != "full" {
                        // v9 preserves `region`, `depth:*`, `object:*` targets natively; restore the matching mask geometry struct
                        var matchedIndex: Int? = previousTrailingStack.indices.first { pIdx in
                            guard !usedPreviousIndices.contains(pIdx),
                                  previousTrailingStack[pIdx].target == stepTarget else { return false }
                            let prevCanon = CoreImageProcessor.shared.resolveCanonicalFilterName(previousTrailingStack[pIdx].filterName)
                                ?? previousTrailingStack[pIdx].filterName
                            guard prevCanon == canon else { return false }
                            if canon == "HSLAdjust" {
                                return (previousTrailingStack[pIdx].parameters["channel"]?.stringValue ?? "") == chan
                            }
                            return true
                        }
                        if matchedIndex == nil {
                            matchedIndex = previousTrailingStack.indices.first { pIdx in
                                !usedPreviousIndices.contains(pIdx) && previousTrailingStack[pIdx].target == stepTarget
                            } ?? previousTrailingStack.indices.first { pIdx in
                                previousTrailingStack[pIdx].target == stepTarget
                            }
                        }
                        if let mIdx = matchedIndex {
                            usedPreviousIndices.insert(mIdx)
                            let prev = previousTrailingStack[mIdx]
                            if prev.customMask != nil || prev.depthMask != nil || prev.objectMask != nil {
                                stepsToApply[idx].customMask = prev.customMask
                                stepsToApply[idx].depthMask = prev.depthMask
                                stepsToApply[idx].objectMask = prev.objectMask
                                didModifyStepMasks = true
                            }
                        }
                    } else {
                        var matchedIndex: Int? = previousTrailingStack.indices.first { pIdx in
                            guard !usedPreviousIndices.contains(pIdx) else { return false }
                            let prevCanon = CoreImageProcessor.shared.resolveCanonicalFilterName(previousTrailingStack[pIdx].filterName)
                                ?? previousTrailingStack[pIdx].filterName
                            guard prevCanon == canon else { return false }
                            if canon == "HSLAdjust" {
                                let prevChan = previousTrailingStack[pIdx].parameters["channel"]?.stringValue ?? ""
                                return prevChan == chan
                            }
                            return true
                        }
                        if matchedIndex == nil {
                            matchedIndex = previousTrailingStack.indices.first { pIdx in
                                guard !usedPreviousIndices.contains(pIdx) else { return false }
                                let prevCanon = CoreImageProcessor.shared.resolveCanonicalFilterName(previousTrailingStack[pIdx].filterName)
                                    ?? previousTrailingStack[pIdx].filterName
                                return prevCanon == canon
                            }
                        }

                        if let mIdx = matchedIndex {
                            usedPreviousIndices.insert(mIdx)
                            let prev = previousTrailingStack[mIdx]
                            if prev.customMask != nil || prev.depthMask != nil || prev.objectMask != nil || prev.target != "full" {
                                stepsToApply[idx].target = prev.target
                                stepsToApply[idx].customMask = prev.customMask
                                stepsToApply[idx].depthMask = prev.depthMask
                                stepsToApply[idx].objectMask = prev.objectMask
                                didModifyStepMasks = true
                            }
                        } else if let shared = sharedSingleMask {
                            stepsToApply[idx].target = shared.target
                            stepsToApply[idx].customMask = shared.customMask
                            stepsToApply[idx].depthMask = shared.depthMask
                            stepsToApply[idx].objectMask = shared.objectMask
                            didModifyStepMasks = true
                        }
                    }
                }
            } else if !planExplicitlyTargetsDynamicLayer,
                      (scopedRegion != nil || scopedObject != nil || scopedDepth != nil || scopedFoundation != nil) {
                for idx in stepsToApply.indices where stepsToApply[idx].target == "full" {
                    let canon = CoreImageProcessor.shared.resolveCanonicalFilterName(stepsToApply[idx].filterName)
                        ?? stepsToApply[idx].filterName
                    if fullFrameOnlySpatialFilters.contains(canon) {
                        continue
                    }
                    if let scopedRegion {
                        stepsToApply[idx].target = "region"
                        stepsToApply[idx].customMask = scopedRegion
                        stepsToApply[idx].depthMask = nil
                        stepsToApply[idx].objectMask = nil
                        didModifyStepMasks = true
                    } else if let scopedObject {
                        stepsToApply[idx].target = scopedObject.objectID
                        stepsToApply[idx].objectMask = scopedObject
                        stepsToApply[idx].depthMask = nil
                        didModifyStepMasks = true
                    } else if let scopedDepth {
                        stepsToApply[idx].target = "depth:range"
                        stepsToApply[idx].depthMask = scopedDepth
                        stepsToApply[idx].objectMask = nil
                        didModifyStepMasks = true
                    } else if let scopedFoundation {
                        stepsToApply[idx].target = scopedFoundation
                        didModifyStepMasks = true
                    }
                }
            }

            // Bind dynamic NB3 depth-band and object-layer geometry structs onto any step emitted with `depth:near|mid|far` or `object:<slug>`
            for idx in stepsToApply.indices {
                let tgt = stepsToApply[idx].target
                if stepsToApply[idx].depthMask == nil && hasDepthMap {
                    if let scopedDepth,
                       tgt == "depth:range" || tgt == "depth:\(scopedDepth.matchedPreset.rawValue.lowercased())" {
                        stepsToApply[idx].depthMask = scopedDepth
                        didModifyStepMasks = true
                    } else {
                        switch tgt {
                        case "depth:near":
                            stepsToApply[idx].depthMask = .near
                            didModifyStepMasks = true
                        case "depth:mid":
                            stepsToApply[idx].depthMask = .mid
                            didModifyStepMasks = true
                        case "depth:far":
                            stepsToApply[idx].depthMask = .far
                            didModifyStepMasks = true
                        default:
                            break
                        }
                    }
                }
                if stepsToApply[idx].objectMask == nil,
                   tgt.hasPrefix("object:") {
                    if let scopedObject, scopedObject.objectID == tgt {
                        stepsToApply[idx].objectMask = scopedObject
                        didModifyStepMasks = true
                    } else if let matchedLayer = allObjectLayers.first(where: { $0.id == tgt }) {
                        stepsToApply[idx].objectMask = ObjectLayerMask(layer: matchedLayer)
                        didModifyStepMasks = true
                    }
                }
            }

            let finalSteps = stepsToApply
            let finalRawJSON = didModifyStepMasks
                ? ((try? String(data: JSONEncoder().encode(finalSteps), encoding: .utf8)) ?? plan.rawJSON)
                : plan.rawJSON

            recordUndoSnapshot()
            let (activeMaskID, activeMaskImg, activeCrop) = activeMaskSourceForCurrentState()
            let renderBase: CIImage
            if plan.replacesActiveStack {
                disableTrailingFilterTurnsAfterLatestGenerativeCheckpoint()
                renderBase = activeMaskImg
            } else {
                renderBase = baseImage
            }

            let result = try await CoreImageProcessor.shared.applyAndRender(
                steps: finalSteps,
                to: renderBase,
                maskSourceID: activeMaskID,
                maskSourceImage: activeMaskImg,
                cropRect: activeCrop,
                promptContext: modelPrompt
            )
            try Task.checkCancellation()

            let dt = Date().timeIntervalSince(t0)
            sessionLocalRunCount += 1
            currentCIImage = result.image
            displayedNSImage = result.nsImage

            let note: String?
            if let scopedRegion {
                note = "Applied \(result.appliedNames.count) filter(s) scoped to \(scopedRegion.badgeLabel.lowercased()) mask."
            } else if let scopedObject {
                note = "Applied \(result.appliedNames.count) filter(s) scoped to \(scopedObject.displayLabel) object mask."
            } else if let scopedDepth {
                note = "Applied \(result.appliedNames.count) filter(s) scoped to \(scopedDepth.shortPresetLabel.lowercased())."
            } else if let scopedFoundation {
                let label = PromptRoomTheme.maskDisplayLabel(for: scopedFoundation).lowercased()
                note = "Applied \(result.appliedNames.count) filter(s) scoped to \(label) layer."
            } else if plan.replacesActiveStack {
                note = "Refined active stack (\(result.appliedNames.count) filter(s) now active)."
            } else if wasResetFirst {
                note = "Cleared previous edits and applied \(result.appliedNames.count) filter(s)."
            } else if !result.skippedNames.isEmpty {
                note = "Applied \(result.appliedNames.count) filter(s); skipped \(result.skippedNames.joined(separator: ", "))."
            } else {
                note = nil
            }

            let turn = PromptTurn(
                userPrompt: displayPrompt,
                modelPrompt: modelPrompt,
                plannedTasks: plan.plannedTasks,
                translatedIntent: plan.translatedIntent,
                rawJSON: finalRawJSON,
                filterSteps: finalSteps,
                generativeEdit: nil,
                routeKind: .filters,
                latencySec: dt,
                llmLatencySec: plan.llmLatencySec,
                visionLatencySec: result.visionLatencySec > 0.001 ? result.visionLatencySec : nil,
                gpuLatencySec: result.gpuLatencySec,
                promptTokens: plan.promptTokenCount,
                completionTokens: plan.generationTokenCount,
                wasReset: wasResetFirst,
                statusNote: note
            )
            promptTurns.append(turn)
            syncActiveFilterStack()
            if isShowingMaskOverlay {
                refreshMaskOverlay()
            }
            lastFailedPrompt = nil
            isProcessing = false
        } catch is CancellationError {
            isProcessing = false
            return
        } catch {
            isProcessing = false
            lastFailedPrompt = displayPrompt
            errorMessage = error.localizedDescription
        }
    }

    private func executeGenerativeAndFilters(
        displayPrompt: String,
        modelPrompt: String,
        plannedTasks: [String],
        generativePrompt: String,
        followUpFilterSteps: [FilterStep],
        rawJSON: String,
        translatedIntent: String?,
        wasResetFirst: Bool,
        customMask: CustomMaskRegion? = nil,
        llmLatencySec: Double? = nil,
        promptTokens: Int? = nil,
        completionTokens: Int? = nil
    ) async {
        let (_, cleanBase, _) = activeMaskSourceForCurrentState()
        guard let inputImage = originalCIImage != nil ? cleanBase : currentCIImage else { return }

        let activeMask: CustomMaskRegion? = (customMask?.isValid == true) ? customMask : nil
        let visualGuideCI: CIImage? = activeMask.flatMap {
            CoreImageProcessor.shared.renderVisualMaskGuideImage(for: $0, over: inputImage)
        }

        let t0 = Date()
        isProcessing = true
        if let activeMask {
            processingStatusText = "Generating masked edit (\(activeMask.badgeLabel.lowercased())) with Gemini (\(effectiveGeminiModelName))…"
        } else {
            processingStatusText = "Generating edit with Gemini (\(effectiveGeminiModelName))…"
        }
        defer { isProcessing = false }

        do {
            let genResult = try await GeminiImageEditService.shared.editImage(
                inputImage,
                prompt: generativePrompt,
                model: effectiveGeminiModelName,
                maskGuideImage: visualGuideCI,
                maskDescription: activeMask?.badgeLabel.lowercased(),
                maskIsInverted: activeMask?.isInverted ?? false
            )
            try Task.checkCancellation()

            recordUndoSnapshot()
            let turnID = UUID()
            let newMaskID = UUID()
            generativeResultsByTurnID[turnID] = genResult.image
            generativeProxyByTurnID[turnID] = Self.makeProxyCIImage(from: genResult.image)
            generativeBaseByTurnID[turnID] = inputImage
            generativeBaseProxyByTurnID[turnID] = Self.makeProxyCIImage(from: inputImage)
            generativeMaskIDsByTurnID[turnID] = newMaskID
            generativeCropByTurnID[turnID] = appliedCropRect

            let scopedFollowUpSteps: [FilterStep]
            if let activeMask, !followUpFilterSteps.isEmpty {
                scopedFollowUpSteps = followUpFilterSteps.map { step in
                    var updated = step
                    updated.target = "region"
                    updated.customMask = activeMask
                    return updated
                }
            } else {
                scopedFollowUpSteps = followUpFilterSteps
            }

            let priorFilterCount = activeFilterStack.filter(\.isEnabled).count
            let genInfo = GenerativeEditInfo(
                editPrompt: generativePrompt,
                modelName: genResult.modelName,
                outputWidth: genResult.width,
                outputHeight: genResult.height,
                responseText: genResult.responseText,
                isEnabled: true,
                customMask: activeMask,
                enforceMaskBlend: activeMask != nil
            )

            let maskNote = activeMask.map { " · masked to \($0.badgeLabel.lowercased()) (full-res preserved outside)" } ?? ""
            let totalFilterCount = priorFilterCount + scopedFollowUpSteps.count
            let appliedSummary: String
            if !scopedFollowUpSteps.isEmpty {
                appliedSummary = "Gemini edit (\(genResult.width)×\(genResult.height))\(maskNote) + \(scopedFollowUpSteps.count) new filter(s)"
                    + (priorFilterCount > 0 ? " (preserved \(priorFilterCount) prior filter(s))." : ".")
            } else if priorFilterCount > 0 {
                appliedSummary = "Gemini edit (\(genResult.width)×\(genResult.height))\(maskNote) · preserved \(priorFilterCount) active filter(s) on top."
            } else {
                appliedSummary = "Gemini edit (\(genResult.width)×\(genResult.height))\(maskNote)."
            }

            let dt = Date().timeIntervalSince(t0)
            sessionCloudRunCount += 1
            if !scopedFollowUpSteps.isEmpty {
                sessionLocalRunCount += 1
            }

            let turn = PromptTurn(
                id: turnID,
                userPrompt: displayPrompt,
                modelPrompt: modelPrompt,
                plannedTasks: plannedTasks,
                translatedIntent: translatedIntent,
                rawJSON: rawJSON,
                filterSteps: scopedFollowUpSteps,
                generativeEdit: genInfo,
                routeKind: scopedFollowUpSteps.isEmpty ? .generative : .hybrid,
                latencySec: dt,
                llmLatencySec: llmLatencySec,
                promptTokens: promptTokens,
                completionTokens: completionTokens,
                wasReset: wasResetFirst,
                statusNote: appliedSummary
            )
            promptTurns.append(turn)
            syncActiveFilterStack()

            if totalFilterCount > 0 {
                processingStatusText = "Re-applying \(totalFilterCount) Core Image filter(s) on top…"
            }
            await reapplyTimelineSync()
            if isShowingMaskOverlay {
                refreshMaskOverlay()
            }
            lastFailedPrompt = nil
        } catch is CancellationError {
            return
        } catch {
            lastFailedPrompt = displayPrompt
            errorMessage = error.localizedDescription
        }
    }

    // MARK: - Saved Looks ("My Looks") & JSON Recipe Paste/Copy

    func saveCurrentLook(name: String, notes: String, includeGenerative: Bool) {
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return }

        var nodes: [SavedLookNode] = []
        var pendingSteps: [FilterStep] = []

        for turn in promptTurns {
            if includeGenerative, let gen = turn.generativeEdit, gen.isEnabled {
                if !pendingSteps.isEmpty {
                    nodes.append(.filters(id: UUID(), steps: pendingSteps))
                    pendingSteps.removeAll()
                }
                nodes.append(.generativePrompt(id: UUID(), prompt: gen.editPrompt))
            }
            let enabledSteps = turn.filterSteps.filter(\.isEnabled).map { $0.clonedWithNewID() }
            pendingSteps.append(contentsOf: enabledSteps)
        }
        if !pendingSteps.isEmpty {
            nodes.append(.filters(id: UUID(), steps: pendingSteps))
        }

        guard !nodes.isEmpty else {
            errorMessage = "Nothing enabled to save as a look."
            return
        }

        let recipe = SavedLookRecipe(
            name: trimmedName,
            notes: notes.trimmingCharacters(in: .whitespacesAndNewlines),
            nodes: nodes
        )
        savedLooks.insert(recipe, at: 0)
        persistSavedLooks()
        successMessage = "Saved look \"\(trimmedName)\" (\(recipe.summaryText))."
    }

    func saveTurnAsLook(turnId: UUID, name: String, notes: String, includeGenerative: Bool) {
        guard let turn = promptTurns.first(where: { $0.id == turnId }) else { return }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { return }

        var nodes: [SavedLookNode] = []
        if includeGenerative, let gen = turn.generativeEdit, gen.isEnabled {
            nodes.append(.generativePrompt(id: UUID(), prompt: gen.editPrompt))
        }
        let enabledSteps = turn.filterSteps.filter(\.isEnabled).map { $0.clonedWithNewID() }
        if !enabledSteps.isEmpty {
            nodes.append(.filters(id: UUID(), steps: enabledSteps))
        }

        guard !nodes.isEmpty else {
            errorMessage = "That turn has no enabled edits to save."
            return
        }

        let recipe = SavedLookRecipe(
            name: trimmedName,
            notes: notes.trimmingCharacters(in: .whitespacesAndNewlines),
            nodes: nodes
        )
        savedLooks.insert(recipe, at: 0)
        persistSavedLooks()
        successMessage = "Saved look \"\(trimmedName)\" (\(recipe.summaryText))."
    }

    func applySavedLook(_ recipe: SavedLookRecipe) {
        guard let baseImage = currentCIImage ?? originalCIImage, !isProcessing else { return }
        errorMessage = nil

        if !recipe.includesGenerativeEdit {
            let steps = recipe.allFilterStepsCloned
            guard !steps.isEmpty else { return }

            recordUndoSnapshot()
            let rawJSON = (try? String(data: JSONEncoder().encode(steps), encoding: .utf8)) ?? "[]"
            let turn = PromptTurn(
                userPrompt: recipe.name,
                translatedIntent: recipe.notes.isEmpty ? nil : recipe.notes,
                rawJSON: rawJSON,
                filterSteps: steps,
                generativeEdit: nil,
                routeKind: .savedLook,
                latencySec: 0.02,
                wasReset: false,
                statusNote: "Applied saved recipe (\(steps.count) filter(s)) — instant local Core Image."
            )
            promptTurns.append(turn)
            syncActiveFilterStack()
            reapplyTimeline(useProxy: false)
            return
        }

        activeOperationTask?.cancel()
        activeOperationTask = Task {
            isProcessing = true
            defer {
                isProcessing = false
                activeOperationTask = nil
            }

            let (_, cleanBase, _) = activeMaskSourceForCurrentState()
            var workingImage = originalCIImage != nil ? cleanBase : baseImage
            var (workingMaskID, workingMaskImg, workingCrop) = activeMaskSourceForCurrentState()

            do {
                recordUndoSnapshot()
                let t0 = Date()
                var pendingGenPrompt: String?
                var pendingGenResult: GenerativeEditResult?
                var pendingGenTurnID: UUID?

                for node in recipe.nodes {
                    try Task.checkCancellation()
                    switch node {
                    case .generativePrompt(_, let prompt):
                        if let prevGen = pendingGenResult, let prevPrompt = pendingGenPrompt, let prevID = pendingGenTurnID {
                            let info = GenerativeEditInfo(
                                editPrompt: prevPrompt,
                                modelName: prevGen.modelName,
                                outputWidth: prevGen.width,
                                outputHeight: prevGen.height,
                                responseText: prevGen.responseText,
                                isEnabled: true
                            )
                            promptTurns.append(PromptTurn(
                                id: prevID,
                                userPrompt: recipe.name,
                                rawJSON: "[]",
                                filterSteps: [],
                                generativeEdit: info,
                                routeKind: .savedLook,
                                latencySec: Date().timeIntervalSince(t0),
                                statusNote: "Replayed AI Edit step from saved look."
                            ))
                        }

                        processingStatusText = "Replaying AI Edit in \"\(recipe.name)\" via Gemini…"
                        let genResult = try await GeminiImageEditService.shared.editImage(
                            workingImage,
                            prompt: prompt,
                            model: effectiveGeminiModelName
                        )
                        try Task.checkCancellation()
                        sessionCloudRunCount += 1
                        let tid = UUID()
                        let mid = UUID()
                        generativeResultsByTurnID[tid] = genResult.image
                        generativeProxyByTurnID[tid] = Self.makeProxyCIImage(from: genResult.image)
                        generativeMaskIDsByTurnID[tid] = mid
                        workingImage = genResult.image
                        workingMaskID = mid
                        workingMaskImg = genResult.image
                        workingCrop = nil
                        pendingGenPrompt = prompt
                        pendingGenResult = genResult
                        pendingGenTurnID = tid

                    case .filters(_, let rawSteps):
                        let steps = rawSteps.map { $0.clonedWithNewID() }
                        processingStatusText = "Applying \(steps.count) saved Core Image filter(s)…"
                        let rendered = try await CoreImageProcessor.shared.applyAndRender(
                            steps: steps,
                            to: workingImage,
                            maskSourceID: workingMaskID,
                            maskSourceImage: workingMaskImg,
                            cropRect: workingCrop
                        )
                        workingImage = rendered.image

                        let rawJSON = (try? String(data: JSONEncoder().encode(steps), encoding: .utf8)) ?? "[]"
                        if let genRes = pendingGenResult, let genPrompt = pendingGenPrompt, let tid = pendingGenTurnID {
                            let info = GenerativeEditInfo(
                                editPrompt: genPrompt,
                                modelName: genRes.modelName,
                                outputWidth: genRes.width,
                                outputHeight: genRes.height,
                                responseText: genRes.responseText,
                                isEnabled: true
                            )
                            promptTurns.append(PromptTurn(
                                id: tid,
                                userPrompt: recipe.name,
                                translatedIntent: recipe.notes.isEmpty ? nil : recipe.notes,
                                rawJSON: rawJSON,
                                filterSteps: steps,
                                generativeEdit: info,
                                routeKind: .hybrid,
                                latencySec: Date().timeIntervalSince(t0),
                                statusNote: "Applied saved AI + \(steps.count) Core Image filter(s)."
                            ))
                            pendingGenResult = nil
                            pendingGenPrompt = nil
                            pendingGenTurnID = nil
                        } else {
                            promptTurns.append(PromptTurn(
                                userPrompt: recipe.name,
                                translatedIntent: recipe.notes.isEmpty ? nil : recipe.notes,
                                rawJSON: rawJSON,
                                filterSteps: steps,
                                generativeEdit: nil,
                                routeKind: .savedLook,
                                latencySec: 0.02,
                                statusNote: "Applied \(steps.count) saved Core Image filter(s)."
                            ))
                        }
                    }
                }

                if let genRes = pendingGenResult, let genPrompt = pendingGenPrompt, let tid = pendingGenTurnID {
                    let info = GenerativeEditInfo(
                        editPrompt: genPrompt,
                        modelName: genRes.modelName,
                        outputWidth: genRes.width,
                        outputHeight: genRes.height,
                        responseText: genRes.responseText,
                        isEnabled: true
                    )
                    promptTurns.append(PromptTurn(
                        id: tid,
                        userPrompt: recipe.name,
                        translatedIntent: recipe.notes.isEmpty ? nil : recipe.notes,
                        rawJSON: "[]",
                        filterSteps: [],
                        generativeEdit: info,
                        routeKind: .generative,
                        latencySec: Date().timeIntervalSince(t0),
                        statusNote: "Applied saved Gemini AI Edit (\(genRes.width)×\(genRes.height))."
                    ))
                }

                syncActiveFilterStack()
                await reapplyTimelineSync()
            } catch is CancellationError {
                return
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    func pasteFilterJSONFromClipboard() {
        guard originalCIImage != nil else { return }
        guard let str = NSPasteboard.general.string(forType: .string)?.trimmingCharacters(in: .whitespacesAndNewlines),
              let data = str.data(using: .utf8) else {
            errorMessage = "Clipboard does not contain valid filter JSON."
            return
        }

        // Support either a full `SavedLookRecipe` JSON or a raw `[FilterStep]` array!
        if let recipe = try? SavedLookStore.shared.importRecipe(from: data) {
            applySavedLook(recipe)
            successMessage = "Applied pasted recipe \"\(recipe.name)\"."
            return
        }

        if let steps = try? JSONDecoder().decode([FilterStep].self, from: data), !steps.isEmpty {
            recordUndoSnapshot()
            let cloned = steps.map { $0.clonedWithNewID() }
            let turn = PromptTurn(
                userPrompt: "Pasted JSON Recipe",
                rawJSON: str,
                filterSteps: cloned,
                routeKind: .savedLook,
                latencySec: 0.01,
                statusNote: "Applied \(cloned.count) filter(s) from clipboard JSON."
            )
            promptTurns.append(turn)
            syncActiveFilterStack()
            reapplyTimeline(useProxy: false)
            successMessage = "Applied \(cloned.count) filter(s) from clipboard JSON."
            return
        }

        errorMessage = "Could not parse clipboard text as a PromptRoom recipe or [FilterStep] JSON."
    }

    func copyRecipeJSON(forTurnId turnId: UUID) {
        guard let turn = promptTurns.first(where: { $0.id == turnId }) else { return }
        let pretty = Self.prettyPrintedJSON(for: turn)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(pretty, forType: .string)
        successMessage = "Copied recipe JSON for \"\(turn.userPrompt)\" to clipboard."
    }

    static func prettyPrintedJSON(for turn: PromptTurn) -> String {
        if !turn.filterSteps.isEmpty {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            if let data = try? encoder.encode(turn.filterSteps),
               let str = String(data: data, encoding: .utf8) {
                return str
            }
        }
        if let rawData = turn.rawJSON.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: rawData),
           let pretty = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]),
           let str = String(data: pretty, encoding: .utf8) {
            return str
        }
        return turn.rawJSON
    }

    func deleteSavedLook(id: UUID) {
        savedLooks.removeAll { $0.id == id }
        persistSavedLooks()
    }

    func renameSavedLook(id: UUID, newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let idx = savedLooks.firstIndex(where: { $0.id == id }) else { return }
        savedLooks[idx].name = trimmed
        persistSavedLooks()
    }

    func exportSavedLook(_ recipe: SavedLookRecipe) {
        guard let data = try? SavedLookStore.shared.exportJSON(for: recipe) else {
            errorMessage = "Could not encode saved look."
            return
        }
        let panel = NSSavePanel()
        panel.title = "Export Saved Look"
        panel.allowedContentTypes = [.json]
        let safeName = recipe.name.replacingOccurrences(of: " ", with: "-").lowercased()
        panel.nameFieldStringValue = "\(safeName).cirecipe.json"
        if panel.runModal() == .OK, let url = panel.url {
            do {
                try data.write(to: url)
                successMessage = "Exported look to \(url.lastPathComponent)."
            } catch {
                errorMessage = "Failed to export look: \(error.localizedDescription)"
            }
        }
    }

    func importSavedLookFromPanel() {
        let panel = NSOpenPanel()
        panel.title = "Import Saved Look (.json)"
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            do {
                let data = try Data(contentsOf: url)
                let recipe = try SavedLookStore.shared.importRecipe(from: data)
                savedLooks.insert(recipe, at: 0)
                persistSavedLooks()
                successMessage = "Imported look \"\(recipe.name)\" (\(recipe.summaryText))."
            } catch {
                errorMessage = "Could not import look: \(error.localizedDescription)"
            }
        }
    }

    private func persistSavedLooks() {
        do {
            try SavedLookStore.shared.persist(savedLooks)
        } catch {
            errorMessage = "Failed to save look library: \(error.localizedDescription)"
        }
    }

    // MARK: - Filter & Turn Modification (Coalesced 60–120Hz Proxy Scrubbing + Interactive Undo + Full-Res Settle)

    func beginInteractiveEdit() {
        guard !isInteractiveSliderEditing else { return }
        isInteractiveSliderEditing = true
        fullResSettleTask?.cancel()
        fullResSettleTask = nil
        if !didRecordInteractiveUndoSnapshot {
            recordUndoSnapshot()
            didRecordInteractiveUndoSnapshot = true
        }
    }

    func endInteractiveEdit() {
        isInteractiveSliderEditing = false
        didRecordInteractiveUndoSnapshot = false
        hasPendingCoalescedProxyRender = false
        coalescedProxyRenderTask?.cancel()
        coalescedProxyRenderTask = nil
        fullResSettleTask?.cancel()
        fullResSettleTask = nil
        reapplyTimeline(useProxy: false)
    }

    private func cancelInFlightProxyAndSettleTasks() {
        hasPendingCoalescedProxyRender = false
        coalescedProxyRenderTask?.cancel()
        coalescedProxyRenderTask = nil
        fullResSettleTask?.cancel()
        fullResSettleTask = nil
    }

    private func scheduleFullResSettleRender() {
        fullResSettleTask?.cancel()
        fullResSettleTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(220))
            guard !Task.isCancelled, let self, !self.isInteractiveSliderEditing else { return }
            self.reapplyTimeline(useProxy: false)
        }
    }

    private func scheduleCoalescedProxyRender() {
        guard originalCIImage != nil else { return }

        renderTask?.cancel()
        renderGeneration &+= 1

        if coalescedProxyRenderTask != nil {
            hasPendingCoalescedProxyRender = true
            if !isInteractiveSliderEditing {
                scheduleFullResSettleRender()
            }
            return
        }

        coalescedProxyRenderTask = Task { [weak self] in
            guard let self else { return }
            defer {
                self.coalescedProxyRenderTask = nil
            }

            repeat {
                self.hasPendingCoalescedProxyRender = false
                guard !Task.isCancelled, let original = self.originalCIImage else { break }

                let snapshot = self.buildTimelineEvalSegments(original: original, useProxy: true)
                if snapshot.isIdentity {
                    self.currentCIImage = original
                    self.displayedNSImage = self.originalNSImage
                    continue
                }

                do {
                    let (_, finalNS) = try await Self.evaluateSegments(snapshot.segments, fallbackBase: original)
                    guard !Task.isCancelled else { break }
                    self.displayedNSImage = finalNS
                } catch is CancellationError {
                    break
                } catch {
                    break
                }
            } while self.hasPendingCoalescedProxyRender && !Task.isCancelled
        }

        if !isInteractiveSliderEditing {
            scheduleFullResSettleRender()
        }
    }

    func deletePromptTurn(id: UUID) {
        cancelInFlightProxyAndSettleTasks()
        guard let turnIndex = promptTurns.firstIndex(where: { $0.id == id }) else { return }
        recordUndoSnapshot()
        promptTurns.remove(at: turnIndex)
        // Note: intentionally retain generativeResultsByTurnID so Undo (`⌘Z`) restores instantly without re-calling Gemini!
        syncActiveFilterStack()
        reapplyTimeline(useProxy: false)
    }

    func togglePromptTurn(id: UUID) {
        cancelInFlightProxyAndSettleTasks()
        guard let turnIndex = promptTurns.firstIndex(where: { $0.id == id }) else { return }
        guard promptTurns[turnIndex].hasAnyWork else { return }

        recordUndoSnapshot()
        let shouldEnable = !promptTurns[turnIndex].isAnyEnabled
        if promptTurns[turnIndex].generativeEdit != nil {
            promptTurns[turnIndex].generativeEdit?.isEnabled = shouldEnable
        }
        for stepIdx in promptTurns[turnIndex].filterSteps.indices {
            promptTurns[turnIndex].filterSteps[stepIdx].isEnabled = shouldEnable
        }

        syncActiveFilterStack()
        reapplyTimeline(useProxy: false)
    }

    func toggleGenerativeEdit(turnId: UUID) {
        cancelInFlightProxyAndSettleTasks()
        guard let idx = promptTurns.firstIndex(where: { $0.id == turnId }),
              promptTurns[idx].generativeEdit != nil else { return }
        recordUndoSnapshot()
        promptTurns[idx].generativeEdit?.isEnabled.toggle()
        syncActiveFilterStack()
        reapplyTimeline(useProxy: false)
    }

    func toggleGenerativeMaskEnforcement(turnId: UUID) {
        cancelInFlightProxyAndSettleTasks()
        guard let idx = promptTurns.firstIndex(where: { $0.id == turnId }),
              promptTurns[idx].generativeEdit?.customMask != nil else { return }
        recordUndoSnapshot()
        promptTurns[idx].generativeEdit?.enforceMaskBlend.toggle()
        generativeMaskIDsByTurnID[turnId] = UUID()
        reapplyTimeline(useProxy: false)
    }

    func toggleGenerativeMaskInvert(turnId: UUID) {
        cancelInFlightProxyAndSettleTasks()
        guard let idx = promptTurns.firstIndex(where: { $0.id == turnId }),
              var cm = promptTurns[idx].generativeEdit?.customMask else { return }
        recordUndoSnapshot()
        let wasInspecting = (inspectedCustomMask == cm)
        cm.isInverted.toggle()
        promptTurns[idx].generativeEdit?.customMask = cm
        generativeMaskIDsByTurnID[turnId] = UUID()
        if isShowingMaskOverlay && wasInspecting {
            inspectedCustomMask = cm
            refreshMaskOverlay()
        }
        reapplyTimeline(useProxy: false)
    }

    /// Post-apply 1-click mask inversion for any masked filter step in the pipeline inspector.
    func toggleStepMaskInvert(stepId: UUID) {
        cancelInFlightProxyAndSettleTasks()
        var found: (turnIdx: Int, stepIdx: Int)?
        for tIdx in promptTurns.indices {
            if let sIdx = promptTurns[tIdx].filterSteps.firstIndex(where: { $0.id == stepId }) {
                found = (tIdx, sIdx)
                break
            }
        }
        guard let found else { return }
        let existing = promptTurns[found.turnIdx].filterSteps[found.stepIdx]
        guard existing.canInvertMask else { return }

        recordUndoSnapshot()
        var updated = existing
        if var om = updated.objectMask {
            let wasInspecting = (inspectedObjectMask == om)
            om.isInverted.toggle()
            updated.objectMask = om
            if isShowingMaskOverlay && wasInspecting {
                inspectedObjectMask = om
            }
        } else if var dm = updated.depthMask {
            let wasInspecting = (inspectedDepthMask == dm)
            dm.isInverted.toggle()
            updated.depthMask = dm
            if isShowingMaskOverlay && wasInspecting {
                inspectedDepthMask = dm
            }
        } else if var cm = updated.customMask {
            let wasInspecting = (inspectedCustomMask == cm)
            cm.isInverted.toggle()
            updated.customMask = cm
            if isShowingMaskOverlay && wasInspecting {
                inspectedCustomMask = cm
            }
        } else if updated.target != "full" {
            let oldTarget = updated.target
            let newTarget = FilterStep.toggledInvertedTarget(oldTarget)
            updated.target = newTarget
            if isShowingMaskOverlay && inspectedCustomMask == nil && inspectedDepthMask == nil && inspectedObjectMask == nil && selectedMaskOverlayTarget == oldTarget {
                selectedMaskOverlayTarget = newTarget
            }
        }

        promptTurns[found.turnIdx].filterSteps[found.stepIdx] = updated
        syncActiveFilterStack()
        if isShowingMaskOverlay {
            refreshMaskOverlay()
        }
        reapplyTimeline(useProxy: false)
    }

    func updateGenerativeMaskFeather(turnId: UUID, feather: Double) {
        guard let idx = promptTurns.firstIndex(where: { $0.id == turnId }),
              var cm = promptTurns[idx].generativeEdit?.customMask else { return }
        let clamped = min(max(feather, 0.0), 1.0)
        if abs(cm.feather - clamped) < 1e-4 { return }
        cm.feather = clamped
        promptTurns[idx].generativeEdit?.customMask = cm

        if isShowingMaskOverlay && inspectedCustomMask != nil {
            inspectedCustomMask = cm
            refreshMaskOverlay()
        }

        scheduleCoalescedProxyRender()
    }

    func addManualFilter(_ item: CoreImageProcessor.CatalogFilterItem, target: String) {
        guard originalCIImage != nil else {
            errorMessage = "Please select an image first."
            return
        }

        cancelInFlightProxyAndSettleTasks()
        errorMessage = nil
        recordUndoSnapshot()

        let defaultParams = CoreImageProcessor.shared.defaultManualParameters(forFilterNamed: item.filterName)
        let (baseTarget, targetIsInverted) = FilterStep.unwrapInvertedTarget(target)
        let customMaskToAttach: CustomMaskRegion? = {
            guard baseTarget == "region", var cm = activeCustomMask, cm.isValid else { return nil }
            cm.isInverted = targetIsInverted
            return cm
        }()
        let objectMaskToAttach: ObjectLayerMask? = {
            guard baseTarget.hasPrefix("object:") else { return nil }
            if var active = activeObjectMask, active.objectID == baseTarget {
                active.isInverted = targetIsInverted
                return active
            }
            if let layer = allObjectLayers.first(where: { $0.id == baseTarget }) {
                return ObjectLayerMask(layer: layer, isInverted: targetIsInverted)
            }
            return nil
        }()
        let depthMaskToAttach: DepthRangeMask? = {
            guard hasDepthMap else { return nil }
            var mask: DepthRangeMask?
            switch baseTarget {
            case "depth:near": mask = .near
            case "depth:mid":  mask = .mid
            case "depth:far":  mask = .far
            case "depth:range": mask = activeDepthMask?.isValid == true ? activeDepthMask : .near
            default: mask = nil
            }
            mask?.isInverted = targetIsInverted
            return mask
        }()
        let effectiveTarget: String = {
            if baseTarget == "region" { return customMaskToAttach == nil ? "full" : "region" }
            if baseTarget.hasPrefix("object:") { return objectMaskToAttach == nil ? "full" : baseTarget }
            if baseTarget.hasPrefix("depth:") { return depthMaskToAttach == nil ? "full" : baseTarget }
            return target
        }()
        let step = FilterStep(
            filterName: item.filterName,
            target: effectiveTarget,
            parameters: defaultParams,
            isEnabled: true,
            customMask: customMaskToAttach,
            depthMask: depthMaskToAttach,
            objectMask: objectMaskToAttach
        )

        let rawJSON = (try? String(data: JSONEncoder().encode([step]), encoding: .utf8))
            ?? "[{\"filterName\":\"\(item.filterName)\",\"target\":\"\(effectiveTarget)\"}]"

        let targetLabel: String
        if let customMaskToAttach {
            targetLabel = " (\(customMaskToAttach.badgeLabel.capitalized))"
        } else if let objectMaskToAttach {
            targetLabel = " (\(objectMaskToAttach.displayLabel))"
        } else if let depthMaskToAttach {
            targetLabel = " (\(depthMaskToAttach.shortPresetLabel))"
        } else if effectiveTarget == "full" {
            targetLabel = ""
        } else {
            targetLabel = " (\(PromptRoomTheme.maskDisplayLabel(for: effectiveTarget).capitalized))"
        }
        let turn = PromptTurn(
            userPrompt: "\(item.displayName)\(targetLabel)",
            rawJSON: rawJSON,
            filterSteps: [step],
            generativeEdit: nil,
            routeKind: .manual,
            latencySec: 0.01,
            wasReset: false,
            statusNote: "Manually added \(item.filterName)"
        )

        promptTurns.append(turn)
        syncActiveFilterStack()
        reapplyTimeline(useProxy: false)
    }

    func updateParameter(stepId: UUID, parameterKey: String, newValue: ScalarValue) {
        var didChange = false
        for turnIdx in promptTurns.indices {
            for stepIdx in promptTurns[turnIdx].filterSteps.indices {
                if promptTurns[turnIdx].filterSteps[stepIdx].id == stepId {
                    let oldValue = promptTurns[turnIdx].filterSteps[stepIdx].parameters[parameterKey]
                    if let oldValue {
                        if oldValue == newValue { return }
                        if case let .number(oldNum) = oldValue, case let .number(newNum) = newValue,
                           abs(oldNum - newNum) < 1e-6 {
                            return
                        }
                    }
                    promptTurns[turnIdx].filterSteps[stepIdx].parameters[parameterKey] = newValue
                    didChange = true
                }
            }
        }
        guard didChange else { return }
        syncActiveFilterStack()
        scheduleCoalescedProxyRender()
    }

    func resetParameterToDefault(stepId: UUID, filterName: String, parameterKey: String) {
        if !isInteractiveSliderEditing {
            recordUndoSnapshot()
        }
        let info = CoreImageProcessor.shared.parameterInfo(forFilterNamed: filterName, parameterKey: parameterKey)
        updateParameter(stepId: stepId, parameterKey: parameterKey, newValue: .number(info.defaultValue))
    }

    func toggleFilterStep(id: UUID) {
        cancelInFlightProxyAndSettleTasks()
        var didModify = false
        recordUndoSnapshot()
        for turnIdx in promptTurns.indices {
            for stepIdx in promptTurns[turnIdx].filterSteps.indices {
                if promptTurns[turnIdx].filterSteps[stepIdx].id == id {
                    promptTurns[turnIdx].filterSteps[stepIdx].isEnabled.toggle()
                    didModify = true
                }
            }
        }
        if didModify {
            syncActiveFilterStack()
            reapplyTimeline(useProxy: false)
        } else {
            _ = undoStack.popLast()
        }
    }

    // MARK: - Non-Destructive Hybrid Timeline Evaluation

    private func syncActiveFilterStack() {
        let nextStack = promptTurns.flatMap(\.filterSteps)
        if activeFilterStack != nextStack {
            activeFilterStack = nextStack
        }
        let nextOps = nextStack.filter(\.isEnabled).count + promptTurns.filter { $0.generativeEdit?.isEnabled == true }.count
        if sessionTotalOps != nextOps {
            sessionTotalOps = nextOps
        }
        refreshAvailableMaskOverlayTargets()
    }

    private func refreshAvailableMaskOverlayTargets() {
        var ordered: [String] = []
        var seen: Set<String> = []
        for obj in allObjectLayers {
            if seen.insert(obj.id).inserted {
                ordered.append(obj.id)
            }
        }
        if hasDepthMap {
            for dTarget in ["depth:map", "depth:near", "depth:mid", "depth:far"] {
                if seen.insert(dTarget).inserted {
                    ordered.append(dTarget)
                }
            }
        }
        if let activeCustomMask, activeCustomMask.isValid {
            seen.insert("region")
            ordered.append("region")
        }
        for step in activeFilterStack where step.isEnabled && step.target != "full" {
            if seen.insert(step.target).inserted {
                ordered.append(step.target)
            }
        }
        for fallback in ["subject", "background", "face", "top"] {
            if seen.insert(fallback).inserted {
                ordered.append(fallback)
            }
        }
        if availableMaskOverlayTargets != ordered {
            availableMaskOverlayTargets = ordered
        }
    }

    private var currentImageCacheID: UUID {
        for turn in promptTurns.reversed() {
            if let gen = turn.generativeEdit, gen.isEnabled,
               let maskID = generativeMaskIDsByTurnID[turn.id],
               (gen.customMask == nil || !gen.enforceMaskBlend) {
                return maskID
            }
        }
        return baseImageID
    }

    private var uncroppedAppliedCropRect: NormalizedRect? {
        guard let crop = appliedCropRect, !crop.isFull else { return nil }
        for turn in promptTurns.reversed() {
            if let gen = turn.generativeEdit, gen.isEnabled,
               (gen.customMask == nil || !gen.enforceMaskBlend) {
                let genCrop = generativeCropByTurnID[turn.id] ?? nil
                return (crop == genCrop) ? nil : crop
            }
        }
        return crop
    }

    private func uncroppedMaskSourceForNB3() -> (UUID, CIImage) {
        for turn in promptTurns.reversed() {
            if let gen = turn.generativeEdit, gen.isEnabled,
               let raster = resolvedGenerativeRaster(forTurnID: turn.id, gen: gen, useProxy: false),
               let maskID = generativeMaskIDsByTurnID[turn.id],
               (gen.customMask == nil || !gen.enforceMaskBlend) {
                return (maskID, raster)
            }
        }
        return (baseImageID, originalCIImage ?? CIImage())
    }

    private func resolvedGenerativeRaster(
        forTurnID turnID: UUID,
        gen: GenerativeEditInfo,
        useProxy: Bool
    ) -> CIImage? {
        guard let rawRaster = useProxy ? (generativeProxyByTurnID[turnID] ?? generativeResultsByTurnID[turnID]) : generativeResultsByTurnID[turnID] else {
            return nil
        }
        if gen.enforceMaskBlend,
           let cm = gen.customMask,
           cm.isValid,
           let preBase = useProxy ? (generativeBaseProxyByTurnID[turnID] ?? generativeBaseByTurnID[turnID]) : generativeBaseByTurnID[turnID] {
            return CoreImageProcessor.shared.compositeMaskedGenerativeImage(
                generated: rawRaster,
                over: preBase,
                region: cm
            )
        }
        return rawRaster
    }

    private func activeMaskSourceForCurrentState() -> (maskID: UUID, image: CIImage, cropRect: NormalizedRect?) {
        let cacheID = currentImageCacheID
        let cropRect = uncroppedAppliedCropRect
        for turn in promptTurns.reversed() {
            if let gen = turn.generativeEdit, gen.isEnabled,
               let raster = resolvedGenerativeRaster(forTurnID: turn.id, gen: gen, useProxy: false) {
                let genCrop = generativeCropByTurnID[turn.id] ?? nil
                if let crop = appliedCropRect, !crop.isFull, crop != genCrop {
                    return (cacheID, CoreImageProcessor.shared.applyCrop(crop, to: raster), cropRect)
                }
                return (cacheID, raster, cropRect)
            }
        }
        let base = originalCIImage ?? CIImage()
        if let crop = appliedCropRect, !crop.isFull {
            return (cacheID, CoreImageProcessor.shared.applyCrop(crop, to: base), cropRect)
        }
        return (cacheID, base, cropRect)
    }

    private func trailingFiltersAfterLatestGenerativeCheckpoint() -> [FilterStep] {
        promptTurns.flatMap { $0.filterSteps.filter(\.isEnabled) }
    }

    private func disableTrailingFilterTurnsAfterLatestGenerativeCheckpoint() {
        for idx in promptTurns.indices {
            for sIdx in promptTurns[idx].filterSteps.indices {
                promptTurns[idx].filterSteps[sIdx].isEnabled = false
            }
        }
    }

    func reapplyTimeline(useProxy: Bool = false) {
        guard let originalCIImage else { return }

        if !useProxy {
            cancelInFlightProxyAndSettleTasks()
        }
        renderTask?.cancel()
        renderGeneration &+= 1
        let generation = renderGeneration

        let snapshot = buildTimelineEvalSegments(original: originalCIImage, useProxy: useProxy)
        if snapshot.isIdentity {
            currentCIImage = originalCIImage
            displayedNSImage = originalNSImage
            return
        }

        renderTask = Task { [weak self] in
            do {
                let (finalImg, finalNS) = try await Self.evaluateSegments(snapshot.segments, fallbackBase: originalCIImage)
                guard !Task.isCancelled, let self, self.renderGeneration == generation else { return }
                if !useProxy {
                    self.currentCIImage = finalImg
                }
                self.displayedNSImage = finalNS
                if !useProxy && self.isShowingMaskOverlay {
                    self.refreshMaskOverlay()
                }
            } catch is CancellationError {
                return
            } catch {
                return
            }
        }
    }

    private func reapplyTimelineSync() async {
        guard let originalCIImage else { return }
        let snapshot = buildTimelineEvalSegments(original: originalCIImage, useProxy: false)
        if snapshot.isIdentity {
            currentCIImage = originalCIImage
            displayedNSImage = originalNSImage
            return
        }
        if let (finalImg, finalNS) = try? await Self.evaluateSegments(snapshot.segments, fallbackBase: originalCIImage) {
            currentCIImage = finalImg
            displayedNSImage = finalNS
        }
    }

    private struct TimelineSegment: Sendable {
        let baseImage: CIImage
        let maskSourceID: UUID
        let maskSourceImage: CIImage
        let cropRect: NormalizedRect?
        let steps: [FilterStep]
    }

    private func buildTimelineEvalSegments(
        original: CIImage,
        useProxy: Bool,
        ignoreCrop: Bool = false
    ) -> (segments: [TimelineSegment], isIdentity: Bool) {
        var baseImg = useProxy ? (originalProxyCIImage ?? original) : original
        var fullResMaskImg = original
        var hasGenerative = false
        var latestGenTurnID: UUID? = nil

        for turn in promptTurns {
            if let gen = turn.generativeEdit, gen.isEnabled,
               let resolvedRaster = resolvedGenerativeRaster(forTurnID: turn.id, gen: gen, useProxy: useProxy),
               let fullResRaster = resolvedGenerativeRaster(forTurnID: turn.id, gen: gen, useProxy: false),
               generativeMaskIDsByTurnID[turn.id] != nil {
                baseImg = resolvedRaster
                fullResMaskImg = fullResRaster
                hasGenerative = true
                latestGenTurnID = turn.id
            }
        }

        var didApplyCrop = false
        if !ignoreCrop, let crop = appliedCropRect, !crop.isFull {
            let genAlreadyCropped: Bool
            if let turnID = latestGenTurnID, let genCrop = generativeCropByTurnID[turnID] {
                genAlreadyCropped = (genCrop == crop)
            } else {
                genAlreadyCropped = false
            }
            if !genAlreadyCropped {
                baseImg = CoreImageProcessor.shared.applyCrop(crop, to: baseImg)
                fullResMaskImg = CoreImageProcessor.shared.applyCrop(crop, to: fullResMaskImg)
                didApplyCrop = true
            }
        }

        let allEnabledSteps = promptTurns.flatMap { $0.filterSteps.filter(\.isEnabled) }
        if !hasGenerative && !didApplyCrop && allEnabledSteps.isEmpty {
            return ([], true)
        }

        let maskID = currentImageCacheID
        let activeCrop = ignoreCrop ? nil : uncroppedAppliedCropRect
        return ([TimelineSegment(
            baseImage: baseImg,
            maskSourceID: maskID,
            maskSourceImage: fullResMaskImg,
            cropRect: activeCrop,
            steps: allEnabledSteps
        )], false)
    }

    private static func evaluateSegments(
        _ segments: [TimelineSegment],
        fallbackBase: CIImage
    ) async throws -> (CIImage, NSImage?) {
        guard let seg = segments.first else {
            let ns = await CoreImageProcessor.shared.renderNSImage(from: fallbackBase)
            return (fallbackBase, ns)
        }

        if seg.steps.isEmpty {
            let ns = await CoreImageProcessor.shared.renderNSImage(from: seg.baseImage)
            return (seg.baseImage, ns)
        }

        let result = try await CoreImageProcessor.shared.applyAndRender(
            steps: seg.steps,
            to: seg.baseImage,
            maskSourceID: seg.maskSourceID,
            maskSourceImage: seg.maskSourceImage,
            cropRect: seg.cropRect
        )
        return (result.image, result.nsImage)
    }

    // MARK: - Reset, Clipboard Copy & Multi-Format Export (JPEG / HEIC / PNG)

    func resetToOriginal() {
        cancelInFlightProxyAndSettleTasks()
        renderTask?.cancel()
        cropPreviewTask?.cancel()
        croppedOriginalTask?.cancel()
        renderGeneration &+= 1
        guard let originalCIImage else { return }
        if !promptTurns.isEmpty || hasAppliedCrop {
            recordUndoSnapshot()
        }
        currentCIImage = originalCIImage
        displayedNSImage = originalNSImage
        appliedCropRect = nil
        draftCropRect = .full
        selectedCropAspect = .free
        cropBackgroundNSImage = nil
        croppedOriginalNSImage = nil
        activeCanvasTool = .none
        activeCustomMask = nil
        inspectedCustomMask = nil
        activeScopeTarget = nil
        activeDepthMask = nil
        inspectedDepthMask = nil
        isShowingDepthHeatmap = false
        lastSampledDepth = nil
        activeObjectMask = nil
        inspectedObjectMask = nil
        let ext = originalCIImage.extent.integral
        imagePixelDimensions = "\(Int(ext.width)) × \(Int(ext.height))"
        promptTurns.removeAll()
        syncActiveFilterStack()
        pendingCloudEdit = nil
        isComparingOriginal = false
        isSplitComparing = false
        isShowingMaskOverlay = false
        maskOverlayTask?.cancel()
        maskOverlayNSImage = nil
        isLoadingMaskOverlay = false
        errorMessage = nil
        successMessage = nil
    }

    /// Copies the currently rendered image directly to the macOS clipboard (`⌘C`) for instant paste into Slack, Slides, Figma, or Linear.
    func copyCurrentImageToClipboard() {
        guard let nsImg = displayedNSImage else {
            errorMessage = "No image to copy."
            return
        }
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects([nsImg])
        successMessage = "Copied image to clipboard (paste into Slack, Figma, or Slides)."
    }

    func renderCurrentFullResCGImage() -> CGImage? {
        guard let ciImg = currentCIImage ?? originalCIImage else { return nil }
        let ext = ciImg.extent.integral
        guard !ext.isEmpty, ext.width > 0, ext.height > 0 else { return nil }
        return Self.exportCIContext.createCGImage(ciImg, from: ext)
    }

    nonisolated static func encodeCGImage(_ cgImg: CGImage, format: ImageExportFormat, quality: Double) -> Data? {
        let utType: UTType = switch format {
        case .jpeg: .jpeg
        case .heic: .heic
        case .png: .png
        }

        let mutable = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(mutable as CFMutableData, utType.identifier as CFString, 1, nil) else {
            return nil
        }
        var options: [CFString: Any] = [:]
        if format.supportsQuality {
            options[kCGImageDestinationLossyCompressionQuality] = max(0.3, min(1.0, quality))
        }
        CGImageDestinationAddImage(dest, cgImg, options as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return mutable as Data
    }

    func encodeCurrentImage(format: ImageExportFormat, quality: Double) -> Data? {
        guard let cgImg = renderCurrentFullResCGImage() else { return nil }
        return Self.encodeCGImage(cgImg, format: format, quality: quality)
    }

    func exportPreencodedData(_ preencoded: Data?, format: ImageExportFormat, quality: Double) {
        guard let data = preencoded ?? encodeCurrentImage(format: format, quality: quality) else {
            errorMessage = "Could not encode image as \(format.rawValue)."
            return
        }

        let utType: UTType = switch format {
        case .jpeg: .jpeg
        case .heic: .heic
        case .png: .png
        }

        let baseSlug = selectedImageName
            .replacingOccurrences(of: ".jpg", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: ".jpeg", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: ".png", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: ".heic", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: " ", with: "-")
            .replacingOccurrences(of: ":", with: "")

        let savePanel = NSSavePanel()
        savePanel.title = "Export Edited Image (\(format.rawValue))"
        savePanel.allowedContentTypes = [utType]
        savePanel.nameFieldStringValue = "promptroom-\(baseSlug).\(format.fileExtension)"

        if savePanel.runModal() == .OK, let url = savePanel.url {
            do {
                try data.write(to: url)
                let sizeKB = ByteCountFormatter.string(fromByteCount: Int64(data.count), countStyle: .file)
                successMessage = "Exported \(url.lastPathComponent) (\(sizeKB))."
            } catch {
                errorMessage = "Failed to export image: \(error.localizedDescription)"
            }
        }
    }

    func exportImage(format: ImageExportFormat, quality: Double) {
        exportPreencodedData(nil, format: format, quality: quality)
    }

    func saveToFilesystem() {
        isShowingExportSheet = true
    }

    func saveToPhotosLibrary() {
        guard let data = encodeCurrentImage(format: .jpeg, quality: 0.94) else {
            errorMessage = "Could not encode image for Photos export."
            return
        }

        Task {
            let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            guard status == .authorized || status == .limited else {
                errorMessage = "Photos access was not granted. Please allow access in System Settings > Privacy & Security > Photos."
                return
            }

            do {
                try await PHPhotoLibrary.shared().performChanges {
                    let request = PHAssetCreationRequest.forAsset()
                    request.addResource(with: .photo, data: data, options: nil)
                }
                successMessage = "Saved edited image to Apple Photos."
            } catch {
                errorMessage = "Failed to save to Photos: \(error.localizedDescription)"
            }
        }
    }

    // MARK: - Diagnostics Report (Moved to Menu Bar & Card Overflow Menu)

    func copyBugReport(forTurnId turnId: UUID? = nil) {
        let turnsToReport = turnId.map { id in promptTurns.filter { $0.id == id } } ?? promptTurns

        guard !turnsToReport.isEmpty || errorMessage != nil || lastFailedPrompt != nil else {
            errorMessage = "No prompts or filter values to copy yet."
            return
        }

        var lines: [String] = []
        lines.append("=== PromptRoom Diagnostics ===")
        lines.append("Image: \(selectedImageName) (\(imagePixelDimensions))")
        lines.append("Routing Mode: \(routingMode.rawValue)")
        lines.append("Session Runs: \(sessionLocalRunCount) local, \(sessionCloudRunCount) cloud")
        lines.append("Turns: \(turnsToReport.count)")
        if let failed = lastFailedPrompt {
            lines.append("Failed Prompt: \(failed)")
        }
        if let err = errorMessage {
            lines.append("Error: \(err)")
        }
        lines.append("")

        for (idx, turn) in turnsToReport.enumerated() {
            lines.append("--- Turn \(idx + 1) [\(turn.routeKind.rawValue), \(turn.formattedLatency ?? "n/a")] ---")
            lines.append("Prompt: \(turn.userPrompt)")
            if turn.modelPrompt != turn.userPrompt {
                lines.append("Model Prompt: \(turn.modelPrompt)")
            }
            if let gen = turn.generativeEdit {
                lines.append("Gemini Edit (\(gen.modelName), \(gen.resolutionBadge), enabled=\(gen.isEnabled)): \(gen.editPrompt)")
            }
            if let intent = turn.translatedIntent {
                lines.append("Translated Intent: \(intent)")
            }
            if !turn.plannedTasks.isEmpty {
                lines.append("Planned Tasks: \(turn.plannedTasks.joined(separator: " | "))")
            }
            lines.append("Model Raw JSON: \(turn.rawJSON)")
            lines.append("Current Steps JSON: \(Self.prettyPrintedJSON(for: turn))")
            lines.append("")
        }

        let reportText = lines.joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(reportText, forType: .string)

        successMessage = turnId == nil
            ? "Copied diagnostics for \(turnsToReport.count) turn(s) to clipboard."
            : "Copied turn diagnostics to clipboard."
    }
}
