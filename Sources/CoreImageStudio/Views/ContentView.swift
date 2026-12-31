import PhotosUI
import SwiftUI
import UniformTypeIdentifiers
import PromptRoomCore

enum LeftDrawerTab: String, CaseIterable, Identifiable {
    case layers = "Scene Layers"
    case saved = "My Looks"

    var id: String { rawValue }
}

struct SaveLookSheetRequest: Identifiable {
    let id = UUID()
    let turnID: UUID?
    let defaultName: String
    let filterCount: Int
    let hasGenerative: Bool
}


struct ContentView: View {
    @Bindable var viewModel: StudioViewModel
    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var isShowingPhotosPicker: Bool = false
    @State private var saveLookRequest: SaveLookSheetRequest?

    private var windowSubtitle: String {
        let cropSuffix = viewModel.hasAppliedCrop ? " · Cropped" : ""
        if viewModel.imagePixelDimensions.isEmpty {
            return viewModel.selectedImageName + cropSuffix
        }
        let compactDims = viewModel.imagePixelDimensions.replacingOccurrences(of: " × ", with: "×")
        return "\(viewModel.selectedImageName) · \(compactDims)\(cropSuffix)"
    }

    var body: some View {
        HStack(spacing: 0) {
            // Zone 1: Collapsible Left Drawer (Scene Layers: Foundation Scopes, NB3 Depth, NB3 Objects, Manual Region + My Looks)
            if viewModel.isShowingLayersDrawer {
                SceneLayersDrawerView(
                    activeScopeTarget: viewModel.activeScopeTarget,
                    activeCustomMask: viewModel.activeCustomMask,
                    hasDepthMap: viewModel.hasDepthMap,
                    isFetchingDepthMap: viewModel.isFetchingDepthMap,
                    activeDepthMask: viewModel.activeDepthMask,
                    isShowingDepthHeatmap: viewModel.isShowingDepthHeatmap,
                    detectedObjectLayers: viewModel.detectedObjectLayers,
                    customObjectLayers: viewModel.customObjectLayers,
                    isDetectingObjects: viewModel.isDetectingObjects,
                    isIsolatingCustomObject: viewModel.isIsolatingCustomObject,
                    customObjectQueryText: $viewModel.customObjectQueryText,
                    activeObjectMask: viewModel.activeObjectMask,
                    isActiveScopeInverted: viewModel.isActiveScopeInverted,
                    isShowingMaskOverlay: viewModel.isShowingMaskOverlay,
                    isLoadingMaskOverlay: viewModel.isLoadingMaskOverlay,
                    savedLooks: viewModel.savedLooks,
                    selectedImageName: viewModel.selectedImageName,
                    isProcessing: viewModel.isProcessing,
                    onSelectFullImage: { viewModel.selectFullImageScope() },
                    onSelectFoundationScope: { target in viewModel.selectFoundationScope(target) },
                    onToggleMaskOverlay: { viewModel.toggleMaskOverlay() },
                    onToggleInvertActiveMask: { viewModel.toggleActiveMaskInvert() },
                    onFetchNB3SceneLayers: { viewModel.fetchNB3ObjectsAndDepth() },
                    onFetchNB3Depth: { viewModel.fetchNB3DepthMap() },
                    onSelectDepthPreset: { preset in viewModel.selectDepthPreset(preset) },
                    onOpenDepthTool: { viewModel.beginDepthTool() },
                    onToggleDepthHeatmap: { viewModel.toggleDepthHeatmapPreview() },
                    onDetectNB3Objects: { viewModel.detectNB3ObjectLayers() },
                    onIsolateCustomObject: { query in viewModel.isolateCustomObjectLayer(query) },
                    onRemoveCustomObject: { layer in viewModel.removeCustomObjectLayer(layer) },
                    onSelectDetectedObject: { layer in viewModel.selectDetectedObject(layer) },
                    onOpenObjectsTool: { viewModel.beginObjectsTool() },
                    onBeginDrawMask: { viewModel.beginMaskTool() },
                    onClearCustomMask: { viewModel.clearCustomMask() },
                    onApplySavedLook: { viewModel.applySavedLook($0) },
                    onDeleteSavedLook: { viewModel.deleteSavedLook(id: $0) },
                    onRenameSavedLook: { viewModel.renameSavedLook(id: $0, newName: $1) },
                    onExportSavedLook: { viewModel.exportSavedLook($0) },
                    onImportSavedLook: { viewModel.importSavedLookFromPanel() },
                    onPasteJSON: { viewModel.pasteFilterJSONFromClipboard() },
                    onSelectSample: { viewModel.loadSamplePhoto($0) },
                    onClose: {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            viewModel.isShowingLayersDrawer = false
                        }
                    }
                )
                .frame(width: 256)
                .transition(.move(edge: .leading).combined(with: .opacity))

                Rectangle()
                    .fill(PromptRoomTheme.hairline)
                    .frame(width: 1)
            }

            // Zone 2: Center Dark Studio Photo Canvas (90° square frame, Zoom/Pan, Original/Split/Mask Overlay, Crop & Custom Masks)
            ImageCanvasSection(
                displayedImage: viewModel.displayedNSImage,
                originalImage: viewModel.effectiveOriginalNSImage,
                cropBackgroundImage: viewModel.cropBackgroundNSImage,
                maskOverlayImage: viewModel.maskOverlayNSImage,
                hasEdits: !viewModel.promptTurns.isEmpty,
                hasAppliedCrop: viewModel.hasAppliedCrop,
                isComparingOriginal: viewModel.isComparingOriginal,
                isSplitComparing: viewModel.isSplitComparing,
                isShowingMaskOverlay: viewModel.isShowingMaskOverlay,
                activeCanvasTool: viewModel.activeCanvasTool,
                draftCropRect: $viewModel.draftCropRect,
                selectedCropAspect: viewModel.selectedCropAspect,
                originalImageAspect: viewModel.originalImageAspectRatio,
                activeImageAspect: viewModel.activeImageAspectRatio,
                activeCustomMask: Binding(
                    get: { viewModel.activeCustomMask },
                    set: { newVal in
                        if let newVal {
                            viewModel.updateCustomMask(newVal)
                        } else {
                            viewModel.clearCustomMask()
                        }
                    }
                ),
                selectedMaskShape: viewModel.selectedMaskShape,
                hasDepthMap: viewModel.hasDepthMap,
                depthMapModelName: viewModel.depthMapModelName,
                isFetchingDepthMap: viewModel.isFetchingDepthMap,
                isShowingDepthHeatmap: viewModel.isShowingDepthHeatmap,
                lastSampledDepth: viewModel.lastSampledDepth,
                activeDepthMask: Binding(
                    get: { viewModel.activeDepthMask },
                    set: { newVal in
                        if let newVal {
                            viewModel.updateActiveDepthMask(newVal)
                        } else {
                            viewModel.clearActiveDepthMask()
                        }
                    }
                ),
                detectedObjectLayers: viewModel.allObjectLayers,
                isDetectingObjects: viewModel.isDetectingObjects,
                activeObjectMask: Binding(
                    get: { viewModel.activeObjectMask },
                    set: { newVal in
                        if let newVal {
                            viewModel.updateActiveObjectMask(newVal)
                        } else {
                            viewModel.clearActiveObjectMask()
                        }
                    }
                ),
                splitPosition: $viewModel.splitPosition,
                zoomScale: $viewModel.zoomScale,
                panOffset: $viewModel.panOffset,
                isProcessing: viewModel.isProcessing,
                processingStatusText: viewModel.processingStatusText,
                onToggleOriginal: {
                    if viewModel.isComparingOriginal {
                        viewModel.isComparingOriginal = false
                    } else {
                        viewModel.isSplitComparing = false
                        viewModel.isShowingMaskOverlay = false
                        viewModel.isComparingOriginal = true
                    }
                },
                onToggleSplit: {
                    if viewModel.isSplitComparing {
                        viewModel.isSplitComparing = false
                    } else {
                        viewModel.isComparingOriginal = false
                        viewModel.isShowingMaskOverlay = false
                        viewModel.isSplitComparing = true
                    }
                },
                onBeginCrop: { viewModel.beginCropMode() },
                onSelectCropAspect: { viewModel.applyCropAspectPreset($0) },
                onResetDraftCrop: { viewModel.resetDraftCrop() },
                onCancelCrop: { viewModel.cancelCropMode() },
                onApplyCrop: { viewModel.applyDraftCrop() },
                onBeginMaskTool: { viewModel.beginMaskTool() },
                onSelectMaskShape: { viewModel.selectCustomMaskShape($0) },
                onResetLasso: { viewModel.resetLassoPath() },
                onClearCustomMask: { viewModel.clearCustomMask() },
                onFinishMaskTool: { viewModel.finishMaskTool() },
                onBeginDepthTool: { viewModel.beginDepthTool() },
                onFetchNB3Depth: { viewModel.fetchNB3DepthMap() },
                onToggleDepthHeatmap: { viewModel.toggleDepthHeatmapPreview() },
                onFlipDepthPolarity: { viewModel.flipDepthPolarity() },
                onSampleDepthPoint: { viewModel.sampleDepthAtCanvasPoint($0) },
                onApplyThreeLayerDepthGrade: { viewModel.applyThreeLayerDepthGrade() },
                onClearDepthMask: { viewModel.clearActiveDepthMask() },
                onFinishDepthTool: { viewModel.finishDepthTool() },
                onBeginObjectsTool: { viewModel.beginObjectsTool() },
                onDetectNB3Objects: { viewModel.detectNB3ObjectLayers() },
                onClearObjectMask: { viewModel.clearActiveObjectMask() },
                onFinishObjectsTool: { viewModel.finishObjectsTool() },
                onCancelProcessing: { viewModel.cancelCurrentOperation() },
                onOpenGenerateImage: { viewModel.isShowingGenerateImage = true },
                onZoomIn: { viewModel.zoomIn() },
                onZoomOut: { viewModel.zoomOut() },
                onZoomFit: { viewModel.zoomToFit() },
                onDropURL: { url in viewModel.loadImage(from: url) }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            Rectangle()
                .fill(PromptRoomTheme.hairline)
                .frame(width: 1)

            // Zone 3: Right Edit Pipeline & Streamlined Prompt Composer
            UnifiedInspectorView(
                viewModel: viewModel,
                onOpenSaveLook: { turnID in
                    openSaveLookSheet(for: turnID)
                },
                onOpenGeminiSettings: {
                    viewModel.isShowingGeminiSettings = true
                }
            )
            .frame(width: 416)
        }
        .background(PromptRoomTheme.canvasBg)
        .navigationTitle("PromptRoom")
        .navigationSubtitle(windowSubtitle)
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        viewModel.isShowingLayersDrawer.toggle()
                    }
                } label: {
                    Label("Layers", systemImage: "sidebar.left")
                }
                .help(viewModel.isShowingLayersDrawer ? "Hide Scene Layers & My Looks (⇧⌘P)" : "Show Scene Layers & My Looks (⇧⌘P)")

                Menu {
                    Button {
                        viewModel.openFilesystemPanel()
                    } label: {
                        Label("Open File…", systemImage: "folder")
                    }

                    Button {
                        isShowingPhotosPicker = true
                    } label: {
                        Label("Photos Library…", systemImage: "photo.on.rectangle")
                    }

                    Divider()

                    Menu("Try Sample Photo") {
                        ForEach(BundledSamplePhoto.allCases) { sample in
                            Button {
                                viewModel.loadSamplePhoto(sample)
                            } label: {
                                Text("\(sample.displayName) — \(sample.subtitle)")
                            }
                        }
                    }
                } label: {
                    Label("Photo", systemImage: "photo.badge.plus")
                }
                .help("Open a photo from Finder, Apple Photos, or bundled samples (⌘O)")

                Button {
                    viewModel.isShowingGenerateImage = true
                } label: {
                    Label("AI Generate", systemImage: "wand.and.stars")
                }
                .disabled(viewModel.isProcessing)
                .help("Generate a fresh base photograph with Gemini Nano Banana (⇧⌘G)")
            }

            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    viewModel.undo()
                } label: {
                    Label("Undo", systemImage: "arrow.uturn.backward")
                }
                .disabled(!viewModel.canUndo || viewModel.isProcessing)
                .help("Undo (⌘Z)")

                Button {
                    viewModel.redo()
                } label: {
                    Label("Redo", systemImage: "arrow.uturn.forward")
                }
                .disabled(!viewModel.canRedo || viewModel.isProcessing)
                .help("Redo (⇧⌘Z)")
            }

            ToolbarItem(placement: .primaryAction) {
                HStack(spacing: 8) {
                    // State-aware BYOK onboarding CTA: visible until a Gemini API key is configured, then graduates into the Session HUD
                    if !viewModel.hasGeminiAPIKey {
                        Button {
                            viewModel.isShowingGeminiSettings = true
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: "key.fill")
                                    .font(.system(size: 10.5, weight: .semibold))
                                    .foregroundStyle(PromptRoomTheme.sparkleGold)
                                Text("Add Gemini Key")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(PromptRoomTheme.textPrimary)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(PromptRoomTheme.sparkleGold.opacity(0.14), in: Capsule())
                            .overlay(Capsule().stroke(PromptRoomTheme.sparkleGold.opacity(0.45), lineWidth: 1))
                        }
                        .buttonStyle(.plain)
                        .help("Add your Google AI Studio Gemini API key for AI Generate & generative pixel edits (⌘,)")
                    }

                    // Unified Session HUD Capsule (Gemma 4 Local + Gemini Cloud + Session Ops + Popover)
                    SessionHUDToolbarPill(
                        modelState: viewModel.modelState,
                        routingMode: $viewModel.routingMode,
                        customGeminiModel: Binding(
                            get: { viewModel.customGeminiModel },
                            set: { newCustom in
                                viewModel.customGeminiModel = newCustom
                                GeminiSettingsStore.customModelOverride = newCustom
                            }
                        ),
                        hasGeminiKey: viewModel.hasGeminiAPIKey,
                        effectiveGeminiModel: viewModel.effectiveGeminiModelName,
                        localRunCount: viewModel.sessionLocalRunCount,
                        cloudRunCount: viewModel.sessionCloudRunCount,
                        totalOps: viewModel.sessionTotalOps,
                        onCancelDownload: { viewModel.cancelModelDownload() },
                        onResumeDownload: { viewModel.resumeModelDownload() },
                        onRetryModel: { viewModel.retryModelLoad() },
                        onOpenGeminiSettings: { viewModel.isShowingGeminiSettings = true }
                    )
                }
                .padding(.leading, 4)
                .padding(.trailing, 8)
            }

            ToolbarItem(placement: .primaryAction) {
                // Copy / Export Menu
                Menu {
                    Button {
                        viewModel.copyCurrentImageToClipboard()
                    } label: {
                        Label("Copy Image to Clipboard", systemImage: "doc.on.doc")
                    }

                    Button {
                        viewModel.isShowingExportSheet = true
                    } label: {
                        Label("Export (JPEG / HEIC / PNG)…", systemImage: "arrow.down.doc")
                    }

                    Divider()

                    Button {
                        viewModel.saveToPhotosLibrary()
                    } label: {
                        Label("Save to Apple Photos", systemImage: "photo.badge.arrow.down")
                    }
                } label: {
                    Label("Export", systemImage: "square.and.arrow.up")
                }
                .menuIndicator(.hidden)
                .disabled(viewModel.displayedNSImage == nil)
                .help("Copy image (⇧⌘C), export JPEG/HEIC/PNG (⇧⌘E), or save to Photos")
            }
        }
        .photosPicker(
            isPresented: $isShowingPhotosPicker,
            selection: $selectedPhotoItem,
            matching: .images,
            photoLibrary: .shared()
        )
        .sheet(isPresented: $viewModel.isShowingGeminiSettings) {
            GeminiSettingsSheet(
                hasExistingKey: viewModel.hasGeminiAPIKey,
                selectedModel: viewModel.selectedGeminiModel,
                customModel: viewModel.customGeminiModel,
                confirmBeforeCloud: viewModel.confirmBeforeCloudEdit,
                onSave: { newKey, model, custom, confirm in
                    viewModel.saveGeminiSettings(
                        apiKeyInput: newKey,
                        model: model,
                        customModel: custom,
                        confirmBeforeCloud: confirm
                    )
                },
                onClearKey: {
                    viewModel.clearGeminiAPIKey()
                },
                onImportKeychain: {
                    viewModel.importGeminiKeyFromKeychain()
                }
            )
        }
        .sheet(isPresented: $viewModel.isShowingGenerateImage) {
            GenerateImageSheet(
                hasGeminiKey: viewModel.hasGeminiAPIKey,
                effectiveModelName: viewModel.effectiveGeminiModelName,
                onGenerate: { prompt, aspectRatio in
                    viewModel.generateNewBaseImage(prompt: prompt, aspectRatio: aspectRatio)
                },
                onOpenGeminiSettings: {
                    viewModel.isShowingGenerateImage = false
                    viewModel.isShowingGeminiSettings = true
                }
            )
        }
        .sheet(isPresented: $viewModel.isShowingExportSheet) {
            ExportImageSheet(
                viewModel: viewModel
            )
        }
        .sheet(item: $saveLookRequest) { req in
            SaveLookSheet(
                request: req,
                onSave: { name, notes, includeGen in
                    if let turnID = req.turnID {
                        viewModel.saveTurnAsLook(turnId: turnID, name: name, notes: notes, includeGenerative: includeGen)
                    } else {
                        viewModel.saveCurrentLook(name: name, notes: notes, includeGenerative: includeGen)
                    }
                }
            )
        }
        .onChange(of: selectedPhotoItem) { _, newItem in
            guard let newItem else { return }
            Task {
                if let data = try? await newItem.loadTransferable(type: Data.self) {
                    viewModel.loadImage(from: data, name: "Photos Library Selection")
                }
            }
        }
        .task {
            await viewModel.preloadModel()
        }
    }

    private func openSaveLookSheet(for turnID: UUID?) {
        if let turnID, let turn = viewModel.promptTurns.first(where: { $0.id == turnID }) {
            let filterCount = turn.filterSteps.filter(\.isEnabled).count
            let hasGen = turn.generativeEdit?.isEnabled == true
            guard filterCount > 0 || hasGen else { return }
            saveLookRequest = SaveLookSheetRequest(
                turnID: turnID,
                defaultName: turn.userPrompt.prefix(40).description,
                filterCount: filterCount,
                hasGenerative: hasGen
            )
        } else {
            let filterCount = viewModel.activeFilterStack.filter(\.isEnabled).count
            let hasGen = viewModel.hasEnabledGenerativeEdits
            guard filterCount > 0 || hasGen else { return }
            let defaultTitle = viewModel.promptTurns.last?.userPrompt.prefix(36).description ?? "My Custom Look"
            saveLookRequest = SaveLookSheetRequest(
                turnID: nil,
                defaultName: defaultTitle,
                filterCount: filterCount,
                hasGenerative: hasGen
            )
        }
    }
}

// MARK: - Unified Top-Right Session HUD Pill & Telemetry Popover

private struct SessionHUDToolbarPill: View {
    let modelState: ModelLoadState
    @Binding var routingMode: EditRoutingMode
    @Binding var customGeminiModel: String
    let hasGeminiKey: Bool
    let effectiveGeminiModel: String
    let localRunCount: Int
    let cloudRunCount: Int
    let totalOps: Int
    let onCancelDownload: () -> Void
    let onResumeDownload: () -> Void
    let onRetryModel: () -> Void
    let onOpenGeminiSettings: () -> Void

    @State private var isShowingPopover: Bool = false

    private static let aiStudioURL = URL(string: "https://aistudio.google.com/welcome")!

    private var statusDotColor: Color {
        switch modelState {
        case .ready: return PromptRoomTheme.emerald
        case .downloading, .loading: return PromptRoomTheme.sparkleGold
        case .paused(_, let isLowDisk, _): return isLowDisk ? PromptRoomTheme.vermilion : PromptRoomTheme.textSecondary
        case .failed: return PromptRoomTheme.vermilion
        case .idle: return PromptRoomTheme.textTertiary
        }
    }

    private var primaryEngineTitle: String {
        switch modelState {
        case .downloading(let progress):
            return "Gemma 4 · \(progress.percentInt)%"
        case .loading:
            return "Loading Gemma 4…"
        case .paused(_, let isLowDisk, _):
            return isLowDisk ? "Gemma 4 · Low Disk" : "Gemma 4 Paused"
        case .failed:
            return "Gemma 4 Offline"
        case .idle, .ready:
            switch routingMode {
            case .filtersOnly:
                return "Gemma 4 (Local Only)"
            case .aiEdit:
                return "Gemini Cloud"
            case .auto:
                return hasGeminiKey ? "Gemma 4 + Gemini" : "Gemma 4 (Local)"
            }
        }
    }

    var body: some View {
        Button {
            isShowingPopover.toggle()
        } label: {
            HStack(spacing: 6) {
                Circle()
                    .fill(statusDotColor)
                    .frame(width: 7, height: 7)

                Text(primaryEngineTitle)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(PromptRoomTheme.textPrimary)

                if cloudRunCount > 0 {
                    Text("·")
                        .foregroundStyle(PromptRoomTheme.textTertiary)
                    Text("\(cloudRunCount) cloud")
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(PromptRoomTheme.violet)
                }

                Text("·")
                    .foregroundStyle(PromptRoomTheme.textTertiary)

                Text("\(totalOps) \(totalOps == 1 ? "op" : "ops")")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(PromptRoomTheme.textSecondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(PromptRoomTheme.cardBg, in: Capsule())
            .overlay(Capsule().stroke(PromptRoomTheme.hairline, lineWidth: 1))
        }
        .buttonStyle(.plain)
        .help("Inspect local MLX Metal & Gemini routing status, switch models, or open Gemini Key Settings (⌘,)")
        .popover(isPresented: $isShowingPopover, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Engine & Session Telemetry")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(PromptRoomTheme.textPrimary)
                    Spacer()
                    Text(cloudRunCount == 0 ? "On-Device" : "Hybrid")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(
                            (cloudRunCount == 0 ? PromptRoomTheme.emerald : PromptRoomTheme.violet).opacity(0.16),
                            in: Capsule()
                        )
                        .foregroundStyle(cloudRunCount == 0 ? PromptRoomTheme.emerald : PromptRoomTheme.violet)
                }

                // Local Engine Row
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 7) {
                        Circle()
                            .fill(statusDotColor)
                            .frame(width: 8, height: 8)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Gemma 4 E4B · MLX Metal (v10 LoRA)")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(PromptRoomTheme.textPrimary)
                            Text(localEngineSubtitle)
                                .font(.caption2)
                                .foregroundStyle(PromptRoomTheme.textSecondary)
                        }
                        Spacer()
                        switch modelState {
                        case .downloading:
                            Button("Skip", action: onCancelDownload)
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                        case .paused:
                            Button("Resume", action: onResumeDownload)
                                .buttonStyle(.borderedProminent)
                                .tint(PromptRoomTheme.cobalt)
                                .controlSize(.mini)
                        case .failed:
                            Button("Retry", action: onRetryModel)
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                        default:
                            EmptyView()
                        }
                    }

                    if case .downloading(let progress) = modelState {
                        VStack(alignment: .leading, spacing: 3) {
                            ProgressView(value: progress.fraction)
                                .progressViewStyle(.linear)
                                .tint(PromptRoomTheme.cobalt)
                            HStack {
                                Text(progress.formattedBytes)
                                    .font(.system(size: 9.5, design: .monospaced))
                                    .foregroundStyle(PromptRoomTheme.textSecondary)
                                Spacer()
                                if let speedETA = progress.formattedSpeedAndETA {
                                    Text(speedETA)
                                        .font(.system(size: 9.5, design: .monospaced))
                                        .foregroundStyle(PromptRoomTheme.textTertiary)
                                }
                            }
                        }
                    }
                }
                .padding(10)
                .background(PromptRoomTheme.cardInnerBg, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(PromptRoomTheme.hairline, lineWidth: 1))

                // Quick Routing Mode Selector
                VStack(alignment: .leading, spacing: 6) {
                    Text("ROUTING MODE")
                        .font(.system(size: 9.5, weight: .bold, design: .rounded))
                        .foregroundStyle(PromptRoomTheme.textTertiary)

                    HStack(spacing: 4) {
                        ForEach(EditRoutingMode.allCases) { mode in
                            let selected = (routingMode == mode)
                            Button {
                                routingMode = mode
                            } label: {
                                Text(mode == .filtersOnly ? "Local Only" : (mode == .aiEdit ? "Gemini AI" : "Auto"))
                                    .font(.system(size: 11, weight: selected ? .semibold : .medium))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 5)
                                    .background(
                                        selected
                                            ? (mode == .aiEdit ? PromptRoomTheme.violet : PromptRoomTheme.cobalt).opacity(0.22)
                                            : PromptRoomTheme.cardInnerBg,
                                        in: RoundedRectangle(cornerRadius: 6)
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 6)
                                            .stroke(
                                                selected
                                                    ? (mode == .aiEdit ? PromptRoomTheme.violet : PromptRoomTheme.cobalt).opacity(0.6)
                                                    : PromptRoomTheme.hairline,
                                                lineWidth: 1
                                            )
                                    )
                                    .foregroundStyle(selected ? PromptRoomTheme.textPrimary : PromptRoomTheme.textSecondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                // Session Counters Strip
                HStack(spacing: 8) {
                    metricTile(label: "LOCAL RUNS", value: "\(localRunCount)", tint: PromptRoomTheme.emerald)
                    metricTile(label: "CLOUD RUNS", value: "\(cloudRunCount)", tint: PromptRoomTheme.violet)
                }

                Divider()

                // Cloud Gemini Row (Inline Model Switcher when connected, or AI Studio link when unconfigured)
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(hasGeminiKey ? PromptRoomTheme.violet : PromptRoomTheme.sparkleGold)
                            .frame(width: 7, height: 7)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(hasGeminiKey ? "Gemini BYOK Connected" : "Gemini API Key Not Set")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(PromptRoomTheme.textPrimary)
                            if hasGeminiKey {
                                Text(effectiveGeminiModel)
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(PromptRoomTheme.textSecondary)
                            } else {
                                Link("Get a key at Google AI Studio ↗", destination: Self.aiStudioURL)
                                    .font(.caption2)
                                    .foregroundStyle(PromptRoomTheme.cobalt)
                            }
                        }
                        Spacer()
                        Button(hasGeminiKey ? "Key & Settings…" : "Add Key…") {
                            isShowingPopover = false
                            onOpenGeminiSettings()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    if hasGeminiKey {
                        HStack(spacing: 6) {
                            TextField("Custom model ID (default: \(GeminiImageModel.nanoBanana3.rawValue))", text: $customGeminiModel)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 10.5, design: .monospaced))
                                .controlSize(.small)

                            if !customGeminiModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                Button {
                                    customGeminiModel = ""
                                } label: {
                                    Image(systemName: "xmark.circle.fill")
                                        .font(.system(size: 11))
                                        .foregroundStyle(PromptRoomTheme.textSecondary)
                                }
                                .buttonStyle(.plain)
                                .help("Reset to default Nano Banana 3 (\(GeminiImageModel.nanoBanana3.rawValue))")
                            }
                        }
                    }
                }
            }
            .padding(14)
            .frame(width: 326)
            .background(PromptRoomTheme.railBg)
        }
    }

    private var localEngineSubtitle: String {
        switch modelState {
        case .idle: return "Checking local model cache…"
        case .paused(let reason, _, _): return reason
        case .downloading(let p): return "Downloading weights (\(p.percentInt)%)…"
        case .loading(let msg, _): return msg
        case .ready: return "Ready on Apple Silicon · Runs locally on Metal"
        case .failed(let reason): return reason
        }
    }

    private func metricTile(label: String, value: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.system(size: 8.5, weight: .bold, design: .rounded))
                .foregroundStyle(PromptRoomTheme.textTertiary)
            Text(value)
                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                .foregroundStyle(tint)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(PromptRoomTheme.cardInnerBg, in: RoundedRectangle(cornerRadius: 7))
        .overlay(RoundedRectangle(cornerRadius: 7).stroke(PromptRoomTheme.hairline, lineWidth: 1))
    }
}
