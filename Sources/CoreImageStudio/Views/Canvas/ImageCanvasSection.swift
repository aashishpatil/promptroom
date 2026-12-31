import SwiftUI
import UniformTypeIdentifiers
import PromptRoomCore

// MARK: - Dark Studio Photo Canvas (Square 90° Frame, Zoom/Pan, Original | Split | Rubylith Mask Overlay, Crop & Custom Masks)

struct ImageCanvasSection: View {
    let displayedImage: NSImage?
    let originalImage: NSImage?
    let cropBackgroundImage: NSImage?
    let maskOverlayImage: NSImage?
    let hasEdits: Bool
    let hasAppliedCrop: Bool
    let isComparingOriginal: Bool
    let isSplitComparing: Bool
    let isShowingMaskOverlay: Bool
    let activeCanvasTool: CanvasToolMode
    @Binding var draftCropRect: NormalizedRect
    let selectedCropAspect: CropAspectPreset
    let originalImageAspect: Double
    let activeImageAspect: Double
    @Binding var activeCustomMask: CustomMaskRegion?
    let selectedMaskShape: CustomMaskShape
    let hasDepthMap: Bool
    let depthMapModelName: String?
    let isFetchingDepthMap: Bool
    let isShowingDepthHeatmap: Bool
    let lastSampledDepth: Double?
    @Binding var activeDepthMask: DepthRangeMask?
    let detectedObjectLayers: [DetectedObjectLayer]
    let isDetectingObjects: Bool
    @Binding var activeObjectMask: ObjectLayerMask?
    @Binding var splitPosition: CGFloat
    @Binding var zoomScale: CGFloat
    @Binding var panOffset: CGSize
    let isProcessing: Bool
    let processingStatusText: String
    let onToggleOriginal: () -> Void
    let onToggleSplit: () -> Void
    let onBeginCrop: () -> Void
    let onSelectCropAspect: (CropAspectPreset) -> Void
    let onResetDraftCrop: () -> Void
    let onCancelCrop: () -> Void
    let onApplyCrop: () -> Void
    let onBeginMaskTool: () -> Void
    let onSelectMaskShape: (CustomMaskShape) -> Void
    let onResetLasso: () -> Void
    let onClearCustomMask: () -> Void
    let onFinishMaskTool: () -> Void
    let onBeginDepthTool: () -> Void
    let onFetchNB3Depth: () -> Void
    let onToggleDepthHeatmap: () -> Void
    let onFlipDepthPolarity: () -> Void
    let onSampleDepthPoint: (NormalizedPoint) -> Void
    let onApplyThreeLayerDepthGrade: () -> Void
    let onClearDepthMask: () -> Void
    let onFinishDepthTool: () -> Void
    let onBeginObjectsTool: () -> Void
    let onDetectNB3Objects: () -> Void
    let onClearObjectMask: () -> Void
    let onFinishObjectsTool: () -> Void
    let onCancelProcessing: () -> Void
    let onOpenGenerateImage: () -> Void
    let onZoomIn: () -> Void
    let onZoomOut: () -> Void
    let onZoomFit: () -> Void
    let onDropURL: (URL) -> Void

    @State private var isDropTargeted: Bool = false
    @State private var dragStartOffset: CGSize = .zero
    @State private var pinchStartZoom: CGFloat = 1.0

    private var isToolOverlayActive: Bool {
        activeCanvasTool != .none
    }

    var body: some View {
        ZStack {
            PromptRoomTheme.canvasBg
                .ignoresSafeArea()

            if let displayedImage {
                // Main Interactive Viewport (Crisp 90° square photo corners for accurate edge/vignette/crop evaluation)
                GeometryReader { geo in
                    ZStack {
                        if activeCanvasTool == .crop {
                            let cropBase = cropBackgroundImage ?? displayedImage
                            Image(nsImage: cropBase)
                                .resizable()
                                .scaledToFit()
                                .overlay {
                                    CropOverlayView(
                                        cropRect: $draftCropRect,
                                        aspectPreset: selectedCropAspect,
                                        originalImageAspect: originalImageAspect,
                                        sourcePixelSize: cropBase.size
                                    )
                                }
                                .overlay(Rectangle().stroke(PromptRoomTheme.warmPaper.opacity(0.09), lineWidth: 1))
                                .shadow(color: .black.opacity(0.50), radius: 22, y: 8)
                        } else if isSplitComparing, let orig = originalImage {
                            SplitCompareCanvasView(
                                originalImage: orig,
                                editedImage: displayedImage,
                                splitPosition: $splitPosition
                            )
                            .overlay(Rectangle().stroke(PromptRoomTheme.warmPaper.opacity(0.09), lineWidth: 1))
                            .shadow(color: .black.opacity(0.50), radius: 22, y: 8)
                        } else {
                            let shown: NSImage = {
                                if isComparingOriginal { return originalImage ?? displayedImage }
                                if isShowingMaskOverlay, let overlay = maskOverlayImage { return overlay }
                                return displayedImage
                            }()

                            Image(nsImage: shown)
                                .resizable()
                                .scaledToFit()
                                .overlay {
                                    if activeCanvasTool == .mask, let maskVal = activeCustomMask {
                                        CustomMaskOverlayView(
                                            region: Binding(
                                                get: { activeCustomMask ?? maskVal },
                                                set: { activeCustomMask = $0 }
                                            ),
                                            imageAspect: activeImageAspect,
                                            isInteractive: true
                                        )
                                    } else if activeCanvasTool == .depth, hasDepthMap {
                                        GeometryReader { imgGeo in
                                            Color.clear
                                                .contentShape(Rectangle())
                                                .gesture(
                                                    DragGesture(minimumDistance: 0)
                                                        .onEnded { value in
                                                            let w = max(1, imgGeo.size.width)
                                                            let h = max(1, imgGeo.size.height)
                                                            let pt = NormalizedPoint(
                                                                x: Double(value.location.x / w),
                                                                y: Double(value.location.y / h)
                                                            ).clamped()
                                                            onSampleDepthPoint(pt)
                                                        }
                                                )
                                        }
                                    } else if activeCanvasTool == .none,
                                              !isShowingMaskOverlay,
                                              let maskVal = activeCustomMask,
                                              maskVal.isValid {
                                        CustomMaskOverlayView(
                                            region: .constant(maskVal),
                                            imageAspect: activeImageAspect,
                                            isInteractive: false
                                        )
                                        .allowsHitTesting(false)
                                    }
                                }
                                .overlay(Rectangle().stroke(PromptRoomTheme.warmPaper.opacity(0.09), lineWidth: 1))
                                .shadow(color: .black.opacity(0.50), radius: 22, y: 8)
                        }
                    }
                    .scaleEffect(isToolOverlayActive ? 1.0 : zoomScale)
                    .offset(isToolOverlayActive ? .zero : panOffset)
                    .frame(width: geo.size.width, height: geo.size.height)
                    .contentShape(Rectangle())
                    .gesture(
                        MagnifyGesture()
                            .onChanged { value in
                                guard !isToolOverlayActive else { return }
                                let next = max(0.5, min(5.0, pinchStartZoom * value.magnification))
                                zoomScale = next
                                if next <= 1.01 { panOffset = .zero }
                            }
                            .onEnded { _ in
                                guard !isToolOverlayActive else { return }
                                pinchStartZoom = zoomScale
                            }
                    )
                    .simultaneousGesture(
                        DragGesture()
                            .onChanged { value in
                                guard !isToolOverlayActive && zoomScale > 1.01 && !isSplitComparing else { return }
                                panOffset = CGSize(
                                    width: dragStartOffset.width + value.translation.width,
                                    height: dragStartOffset.height + value.translation.height
                                )
                            }
                            .onEnded { _ in
                                guard !isToolOverlayActive else { return }
                                dragStartOffset = panOffset
                            }
                    )
                    .onTapGesture(count: 2) {
                        guard !isToolOverlayActive else { return }
                        withAnimation(.easeInOut(duration: 0.18)) {
                            if zoomScale > 1.05 {
                                onZoomFit()
                                pinchStartZoom = 1.0
                                dragStartOffset = .zero
                            } else {
                                zoomScale = 2.0
                                pinchStartZoom = 2.0
                            }
                        }
                    }
                }
                .clipped()
                .padding(.horizontal, 24)
                .padding(.top, 20)
                .padding(.bottom, activeCanvasTool == .mask ? 104 : 68)

                // Floating Bottom Bar: Zoom HUD (Bottom-Left) + Tool Bar or Compare/Crop/Select Pill (Bottom-Center)
                VStack(spacing: 8) {
                    Spacer()

                    // Cancelable Processing HUD (sits cleanly above compare pill)
                    if isProcessing {
                        HStack(spacing: 10) {
                            ProgressView()
                                .controlSize(.small)
                                .tint(PromptRoomTheme.cobalt)
                            Text(processingStatusText)
                                .font(.callout.weight(.medium))
                                .foregroundStyle(PromptRoomTheme.textPrimary)
                                .lineLimit(1)
                            Rectangle()
                                .fill(PromptRoomTheme.hairline)
                                .frame(width: 1, height: 14)
                            Button("Cancel", action: onCancelProcessing)
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 9)
                        .background(PromptRoomTheme.cardBg.opacity(0.96), in: Capsule())
                        .overlay(Capsule().stroke(PromptRoomTheme.strongBorder, lineWidth: 1))
                        .shadow(color: .black.opacity(0.42), radius: 16, y: 4)
                    }

                    if activeCanvasTool == .crop {
                        cropControlBar
                            .padding(.horizontal, 20)
                            .padding(.bottom, 16)
                    } else if activeCanvasTool == .mask {
                        customMaskControlBar
                            .padding(.horizontal, 20)
                            .padding(.bottom, 14)
                    } else if activeCanvasTool == .depth {
                        depthControlBar
                            .padding(.horizontal, 20)
                            .padding(.bottom, 14)
                    } else if activeCanvasTool == .objects {
                        objectsControlBar
                            .padding(.horizontal, 20)
                            .padding(.bottom, 14)
                    } else {
                        ZStack {
                            // Bottom-Left Zoom HUD
                            HStack {
                                HStack(spacing: 4) {
                                    Button(action: onZoomOut) {
                                        Image(systemName: "minus")
                                            .font(.system(size: 10, weight: .semibold))
                                            .foregroundStyle(PromptRoomTheme.textSecondary)
                                            .frame(width: 22, height: 22)
                                    }
                                    .buttonStyle(.plain)

                                    Button(action: onZoomFit) {
                                        Text("\(Int((zoomScale * 100).rounded()))%")
                                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                                            .foregroundStyle(PromptRoomTheme.textPrimary)
                                            .frame(minWidth: 40)
                                    }
                                    .buttonStyle(.plain)
                                    .help("Reset zoom to Fit (⌘0)")

                                    Button(action: onZoomIn) {
                                        Image(systemName: "plus")
                                            .font(.system(size: 10, weight: .semibold))
                                            .foregroundStyle(PromptRoomTheme.textSecondary)
                                            .frame(width: 22, height: 22)
                                    }
                                    .buttonStyle(.plain)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(PromptRoomTheme.cardBg.opacity(0.92), in: Capsule())
                                .overlay(Capsule().stroke(PromptRoomTheme.hairline, lineWidth: 1))
                                .shadow(color: .black.opacity(0.32), radius: 10, y: 3)

                                Spacer()
                            }

                            // Bottom-Center Compare & Crop Pill (Layer/Mask selection lives in Left Scene Layers Rail)
                            HStack(spacing: 2) {
                                canvasModeButton(
                                    title: "Original",
                                    isActive: isComparingOriginal,
                                    activeColor: PromptRoomTheme.cobalt,
                                    isDisabled: !hasEdits,
                                    action: onToggleOriginal
                                )
                                .help("Toggle original photograph (⌘\\)")

                                pillDivider

                                canvasModeButton(
                                    title: "Split",
                                    isActive: isSplitComparing,
                                    activeColor: PromptRoomTheme.cobalt,
                                    isDisabled: !hasEdits,
                                    action: onToggleSplit
                                )
                                .help("Interactive Before / After split curtain (⇧⌘\\)")

                                pillDivider

                                canvasIconModeButton(
                                    title: "Crop",
                                    systemImage: "crop",
                                    isActive: hasAppliedCrop,
                                    activeColor: PromptRoomTheme.cobalt,
                                    isDisabled: isProcessing,
                                    action: onBeginCrop
                                )
                                .help("Non-destructively crop image with aspect presets (⇧⌘R)")
                            }
                            .padding(.horizontal, 5)
                            .padding(.vertical, 4)
                            .background(PromptRoomTheme.cardBg.opacity(0.94), in: Capsule())
                            .overlay(Capsule().stroke(PromptRoomTheme.strongBorder, lineWidth: 1))
                            .shadow(color: .black.opacity(0.38), radius: 14, y: 4)
                        }
                        .padding(.horizontal, 20)
                        .padding(.bottom, 16)
                    }
                }
            } else {
                VStack(spacing: 14) {
                    ContentUnavailableView(
                        "Drop a Photo, Open a File, or AI Generate",
                        systemImage: "photo.badge.plus",
                        description: Text("Select any JPEG, PNG, HEIC, or TIFF from Finder/Photos, or generate a fresh base photo with Gemini.")
                    )
                    Button(action: onOpenGenerateImage) {
                        Label("AI Generate Image…", systemImage: "wand.and.stars")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(PromptRoomTheme.violet)
                }
            }
        }
        .overlay {
            if isDropTargeted {
                Rectangle()
                    .strokeBorder(PromptRoomTheme.cobalt, style: StrokeStyle(lineWidth: 2.5, dash: [8]))
                    .padding(10)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $isDropTargeted) { providers in
            guard let first = providers.first else { return false }
            _ = first.loadObject(ofClass: URL.self) { url, _ in
                if let url {
                    Task { @MainActor in
                        onDropURL(url)
                    }
                }
            }
            return true
        }
    }

    private var pillDivider: some View {
        Rectangle()
            .fill(PromptRoomTheme.hairline)
            .frame(width: 1, height: 14)
    }

    private var cropControlBar: some View {
        HStack(spacing: 6) {
            HStack(spacing: 2) {
                ForEach(CropAspectPreset.allCases) { preset in
                    let isSelected = (preset == selectedCropAspect)
                    Button {
                        onSelectCropAspect(preset)
                    } label: {
                        Text(preset.rawValue)
                            .font(.system(size: 10.5, weight: isSelected ? .semibold : .medium, design: preset == .free || preset == .original ? .default : .monospaced))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(
                                isSelected ? PromptRoomTheme.cobalt.opacity(0.24) : Color.clear,
                                in: Capsule()
                            )
                            .foregroundStyle(isSelected ? PromptRoomTheme.cobalt : PromptRoomTheme.textSecondary)
                    }
                    .buttonStyle(.plain)
                }
            }

            pillDivider

            Button("Reset", action: onResetDraftCrop)
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(PromptRoomTheme.textSecondary)
                .padding(.horizontal, 6)

            Button("Cancel", action: onCancelCrop)
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(PromptRoomTheme.textPrimary.opacity(0.86))
                .padding(.horizontal, 8)
                .padding(.vertical, 5)
                .background(PromptRoomTheme.controlBg, in: Capsule())

            Button(action: onApplyCrop) {
                Text("Apply Crop")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 5)
                    .background(PromptRoomTheme.cobalt, in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(PromptRoomTheme.cardBg.opacity(0.96), in: Capsule())
        .overlay(Capsule().stroke(PromptRoomTheme.strongBorder, lineWidth: 1))
        .shadow(color: .black.opacity(0.42), radius: 16, y: 4)
    }

    private var customMaskControlBar: some View {
        let currentRegion = activeCustomMask
        let isInverted = currentRegion?.isInverted ?? false
        let featherVal = currentRegion?.feather ?? 0.18

        return VStack(spacing: 6) {
            HStack(spacing: 5) {
                HStack(spacing: 2) {
                    ForEach(CustomMaskShape.allCases) { shape in
                        let isSelected = (shape == selectedMaskShape)
                        Button {
                            onSelectMaskShape(shape)
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: shape.systemImage)
                                    .font(.system(size: 10, weight: .semibold))
                                Text(shape == .rectangle ? "Rect" : shape.displayName)
                                    .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(
                                isSelected ? PromptRoomTheme.cobalt.opacity(0.24) : Color.clear,
                                in: Capsule()
                            )
                            .foregroundStyle(isSelected ? PromptRoomTheme.cobalt : PromptRoomTheme.textSecondary)
                        }
                        .buttonStyle(.plain)
                    }
                }

                pillDivider

                Button {
                    if var r = activeCustomMask {
                        r.isInverted.toggle()
                        activeCustomMask = r
                    }
                } label: {
                    HStack(spacing: 3.5) {
                        Image(systemName: "rectangle.lefthalf.inset.filled.arrow.left")
                            .font(.system(size: 10, weight: .semibold))
                        Text("Invert")
                            .font(.system(size: 11, weight: isInverted ? .semibold : .medium))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(isInverted ? PromptRoomTheme.vermilion.opacity(0.22) : Color.clear, in: Capsule())
                    .foregroundStyle(isInverted ? PromptRoomTheme.vermilion : PromptRoomTheme.textSecondary)
                }
                .buttonStyle(.plain)
                .help("Invert selection to act outside the drawn shape")

                if selectedMaskShape == .lasso && !(currentRegion?.lassoPoints.isEmpty ?? true) {
                    Button("Redraw", action: onResetLasso)
                        .buttonStyle(.plain)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(PromptRoomTheme.textSecondary)
                        .padding(.horizontal, 6)
                }

                Button("Clear", action: onClearCustomMask)
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(PromptRoomTheme.textSecondary)
                    .padding(.horizontal, 6)

                Button(action: onFinishMaskTool) {
                    Text("Done")
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(PromptRoomTheme.cobalt, in: Capsule())
                }
                .buttonStyle(.plain)
            }

            HStack(spacing: 10) {
                Text("FEATHER")
                    .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(PromptRoomTheme.textTertiary)

                Slider(
                    value: Binding(
                        get: { featherVal },
                        set: { newVal in
                            if var r = activeCustomMask {
                                r.feather = newVal
                                activeCustomMask = r
                            }
                        }
                    ),
                    in: 0.0...1.0
                )
                .tint(PromptRoomTheme.cobalt)
                .controlSize(.mini)
                .frame(width: 140)

                Text("\(Int((featherVal * 100).rounded()))%")
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(PromptRoomTheme.textPrimary)
                    .frame(width: 34, alignment: .trailing)

                pillDivider

                Text(selectedMaskShape == .lasso && !(currentRegion?.isValid ?? false)
                     ? "Drag on photo to trace lasso"
                     : "Local filters, Gemini AI & CIFilters scope to this mask")
                    .font(.system(size: 10.5))
                    .foregroundStyle(PromptRoomTheme.textSecondary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(PromptRoomTheme.cardBg.opacity(0.96), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(PromptRoomTheme.strongBorder, lineWidth: 1))
        .shadow(color: .black.opacity(0.42), radius: 16, y: 4)
    }

    private var depthControlBar: some View {
        let currentDepth = activeDepthMask ?? .near
        let matchedPreset = currentDepth.matchedPreset

        return VStack(spacing: 7) {
            if !hasDepthMap {
                HStack(spacing: 8) {
                    Image(systemName: "square.3.layers.3d")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(PromptRoomTheme.violet)

                    VStack(alignment: .leading, spacing: 1) {
                        Text("Nano Banana 3 · 3D Depth Layers")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(PromptRoomTheme.textPrimary)
                        Text("Fetch a depth map once, then stylize Near / Mid / Far layers at 60fps on Metal.")
                            .font(.system(size: 10))
                            .foregroundStyle(PromptRoomTheme.textSecondary)
                    }

                    Spacer(minLength: 8)

                    Button(action: onFetchNB3Depth) {
                        HStack(spacing: 5) {
                            if isFetchingDepthMap {
                                ProgressView()
                                    .controlSize(.mini)
                                    .scaleEffect(0.75)
                            } else {
                                Image(systemName: "sparkles")
                                    .font(.system(size: 10.5, weight: .semibold))
                            }
                            Text(isFetchingDepthMap ? "Fetching NB3 Depth…" : "Fetch NB3 Depth Map")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(PromptRoomTheme.violet, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(isFetchingDepthMap)

                    Button("Close", action: onFinishDepthTool)
                        .buttonStyle(.plain)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(PromptRoomTheme.textSecondary)
                        .padding(.horizontal, 6)
                }
            } else {
                HStack(spacing: 5) {
                    HStack(spacing: 4) {
                        Image(systemName: "square.3.layers.3d")
                            .font(.system(size: 10, weight: .semibold))
                        Text(matchedPreset == .custom ? "Custom Depth" : "\(matchedPreset.displayName) Plane")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(PromptRoomTheme.violet.opacity(0.18), in: Capsule())
                    .foregroundStyle(PromptRoomTheme.violet)

                    pillDivider

                    Button(action: onToggleDepthHeatmap) {
                        HStack(spacing: 4) {
                            Image(systemName: "map.fill")
                                .font(.system(size: 10, weight: .semibold))
                            Text("Depth Map")
                                .font(.system(size: 11, weight: isShowingDepthHeatmap ? .semibold : .medium))
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(isShowingDepthHeatmap ? PromptRoomTheme.sparkleGold.opacity(0.22) : Color.clear, in: Capsule())
                        .foregroundStyle(isShowingDepthHeatmap ? PromptRoomTheme.sparkleGold : PromptRoomTheme.textSecondary)
                    }
                    .buttonStyle(.plain)
                    .help("Toggle cinema depth heatmap preview (gold = near, indigo = far)")

                    Button(action: onFlipDepthPolarity) {
                        HStack(spacing: 3) {
                            Image(systemName: "arrow.left.arrow.right")
                                .font(.system(size: 9.5, weight: .semibold))
                            Text("Flip Z")
                                .font(.system(size: 11, weight: .medium))
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 5)
                        .background(Color.clear, in: Capsule())
                        .foregroundStyle(PromptRoomTheme.textSecondary)
                    }
                    .buttonStyle(.plain)
                    .help("Swap Near and Far if depth map polarity is inverted")

                    Button {
                        var next = currentDepth
                        next.isInverted.toggle()
                        activeDepthMask = next
                    } label: {
                        Text("Invert")
                            .font(.system(size: 11, weight: currentDepth.isInverted ? .semibold : .medium))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(currentDepth.isInverted ? PromptRoomTheme.vermilion.opacity(0.22) : Color.clear, in: Capsule())
                            .foregroundStyle(currentDepth.isInverted ? PromptRoomTheme.vermilion : PromptRoomTheme.textSecondary)
                    }
                    .buttonStyle(.plain)

                    pillDivider

                    Button(action: onApplyThreeLayerDepthGrade) {
                        HStack(spacing: 4) {
                            Image(systemName: "wand.and.rays")
                                .font(.system(size: 10, weight: .semibold))
                            Text("3D Depth Grade")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(PromptRoomTheme.emerald.opacity(0.20), in: Capsule())
                        .foregroundStyle(PromptRoomTheme.emerald)
                    }
                    .buttonStyle(.plain)
                    .help("Apply a 3-layer local Metal showcase across Near, Mid, and Far depth planes")

                    Button("Clear", action: onClearDepthMask)
                        .buttonStyle(.plain)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(PromptRoomTheme.textSecondary)
                        .padding(.horizontal, 5)

                    Button(action: onFinishDepthTool) {
                        Text("Done")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 5)
                            .background(PromptRoomTheme.violet, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }

                HStack(spacing: 8) {
                    Text("NEAR")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundStyle(PromptRoomTheme.textTertiary)
                    Slider(
                        value: Binding(
                            get: { currentDepth.minDepth },
                            set: { lo in
                                var next = currentDepth
                                next.minDepth = min(lo, max(0.0, currentDepth.maxDepth - 0.04))
                                activeDepthMask = next
                            }
                        ),
                        in: 0.0...0.95
                    )
                    .tint(PromptRoomTheme.violet)
                    .controlSize(.mini)
                    .frame(width: 90)

                    Text("FAR")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundStyle(PromptRoomTheme.textTertiary)
                    Slider(
                        value: Binding(
                            get: { currentDepth.maxDepth },
                            set: { hi in
                                var next = currentDepth
                                next.maxDepth = max(hi, min(1.0, currentDepth.minDepth + 0.04))
                                activeDepthMask = next
                            }
                        ),
                        in: 0.05...1.0
                    )
                    .tint(PromptRoomTheme.violet)
                    .controlSize(.mini)
                    .frame(width: 90)

                    Text("FEATHER")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundStyle(PromptRoomTheme.textTertiary)
                    Slider(
                        value: Binding(
                            get: { currentDepth.feather },
                            set: { f in
                                var next = currentDepth
                                next.feather = f
                                activeDepthMask = next
                            }
                        ),
                        in: 0.01...0.35
                    )
                    .tint(PromptRoomTheme.cobalt)
                    .controlSize(.mini)
                    .frame(width: 72)

                    Text("\(Int((currentDepth.minDepth * 100).rounded()))–\(Int((currentDepth.maxDepth * 100).rounded()))%")
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(PromptRoomTheme.textPrimary)
                        .frame(width: 50, alignment: .trailing)

                    pillDivider

                    Text(lastSampledDepth != nil
                         ? "Locked z=\(Int(((lastSampledDepth ?? 0) * 100).rounded()))% · click photo to re-pick"
                         : "Click photo to pick depth plane")
                        .font(.system(size: 10))
                        .foregroundStyle(PromptRoomTheme.textSecondary)
                        .lineLimit(1)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(PromptRoomTheme.cardBg.opacity(0.96), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(PromptRoomTheme.violet.opacity(0.40), lineWidth: 1))
        .shadow(color: .black.opacity(0.42), radius: 16, y: 4)
    }

    private var objectsControlBar: some View {
        let currentObj = activeObjectMask
        let isInverted = currentObj?.isInverted ?? false
        let featherVal = currentObj?.feather ?? 0.08

        return VStack(spacing: 7) {
            if detectedObjectLayers.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "viewfinder")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(PromptRoomTheme.emerald)

                    VStack(alignment: .leading, spacing: 1) {
                        Text("Nano Banana 3 · Object Layers")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(PromptRoomTheme.textPrimary)
                        Text("Auto-detect objects in 1 call, then style each layer locally on Metal.")
                            .font(.system(size: 10))
                            .foregroundStyle(PromptRoomTheme.textSecondary)
                    }

                    Spacer(minLength: 6)

                    Button(action: onDetectNB3Objects) {
                        HStack(spacing: 5) {
                            if isDetectingObjects {
                                ProgressView()
                                    .controlSize(.mini)
                                    .scaleEffect(0.75)
                            } else {
                                Image(systemName: "sparkles")
                                    .font(.system(size: 10.5, weight: .semibold))
                            }
                            Text(isDetectingObjects ? "Detecting Objects…" : "Detect Objects (NB3)")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(PromptRoomTheme.emerald, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(isDetectingObjects)

                    Button("Close", action: onFinishObjectsTool)
                        .buttonStyle(.plain)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(PromptRoomTheme.textSecondary)
                        .padding(.horizontal, 5)
                }
            } else {
                HStack(spacing: 6) {
                    if let currentObj {
                        let matchedLayer = detectedObjectLayers.first(where: { $0.id == currentObj.objectID })
                        HStack(spacing: 5) {
                            Circle()
                                .fill(PromptRoomTheme.color(fromHex: matchedLayer?.hexColor ?? "#34D399"))
                                .frame(width: 7, height: 7)
                            Text(currentObj.label)
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(PromptRoomTheme.textPrimary)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(PromptRoomTheme.emerald.opacity(0.18), in: Capsule())
                        .overlay(Capsule().stroke(PromptRoomTheme.emerald.opacity(0.55), lineWidth: 1))
                    } else {
                        Text("Pick a layer in Scene Layers")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(PromptRoomTheme.textSecondary)
                            .padding(.horizontal, 6)
                    }

                    pillDivider

                    Button {
                        if var om = activeObjectMask {
                            om.isInverted.toggle()
                            activeObjectMask = om
                        }
                    } label: {
                        Text("Invert")
                            .font(.system(size: 11, weight: isInverted ? .semibold : .medium))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(isInverted ? PromptRoomTheme.vermilion.opacity(0.22) : Color.clear, in: Capsule())
                            .foregroundStyle(isInverted ? PromptRoomTheme.vermilion : PromptRoomTheme.textSecondary)
                    }
                    .buttonStyle(.plain)
                    .disabled(activeObjectMask == nil)

                    Button("Clear", action: onClearObjectMask)
                        .buttonStyle(.plain)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(PromptRoomTheme.textSecondary)
                        .padding(.horizontal, 4)

                    Button(action: onFinishObjectsTool) {
                        Text("Done")
                            .font(.system(size: 11.5, weight: .semibold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 5)
                            .background(PromptRoomTheme.emerald, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }

                HStack(spacing: 8) {
                    Text("FEATHER")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundStyle(PromptRoomTheme.textTertiary)
                    Slider(
                        value: Binding(
                            get: { featherVal },
                            set: { f in
                                if var om = activeObjectMask {
                                    om.feather = f
                                    activeObjectMask = om
                                }
                            }
                        ),
                        in: 0.0...0.6
                    )
                    .tint(PromptRoomTheme.emerald)
                    .controlSize(.mini)
                    .frame(width: 90)
                    .disabled(activeObjectMask == nil)

                    Text("\(Int((featherVal * 100).rounded()))%")
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(PromptRoomTheme.textPrimary)
                        .frame(width: 30, alignment: .trailing)

                    pillDivider

                    Text("Select a layer in Scene Layers, then adjust feather or invert here")
                        .font(.system(size: 10))
                        .foregroundStyle(PromptRoomTheme.textSecondary)
                        .lineLimit(1)

                    pillDivider

                    Button(action: onDetectNB3Objects) {
                        HStack(spacing: 4) {
                            if isDetectingObjects {
                                ProgressView()
                                    .controlSize(.mini)
                                    .scaleEffect(0.7)
                            }
                            Text(isDetectingObjects ? "Detecting…" : "Re-detect")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(PromptRoomTheme.textSecondary)
                        }
                    }
                    .buttonStyle(.plain)
                    .disabled(isDetectingObjects)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(PromptRoomTheme.cardBg.opacity(0.96), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(PromptRoomTheme.emerald.opacity(0.42), lineWidth: 1))
        .shadow(color: .black.opacity(0.42), radius: 16, y: 4)
    }

    private func canvasModeButton(
        title: String,
        isActive: Bool,
        activeColor: Color,
        isDisabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11.5, weight: isActive ? .semibold : .medium))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    isActive ? activeColor.opacity(0.24) : Color.clear,
                    in: Capsule()
                )
                .foregroundStyle(
                    isActive
                        ? activeColor
                        : (isDisabled ? PromptRoomTheme.textTertiary : PromptRoomTheme.textPrimary.opacity(0.88))
                )
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
    }

    private func canvasIconModeButton(
        title: String,
        systemImage: String,
        isActive: Bool,
        activeColor: Color,
        isDisabled: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: systemImage)
                    .font(.system(size: 10, weight: .semibold))
                Text(title)
                    .font(.system(size: 11.5, weight: isActive ? .semibold : .medium))
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                isActive ? activeColor.opacity(0.24) : Color.clear,
                in: Capsule()
            )
            .foregroundStyle(
                isActive
                    ? activeColor
                    : (isDisabled ? PromptRoomTheme.textTertiary : PromptRoomTheme.textPrimary.opacity(0.88))
            )
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
    }
}
