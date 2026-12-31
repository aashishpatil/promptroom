import SwiftUI
import PromptRoomCore

// MARK: - Collapsible Left Drawer (Scene Layers: Foundation, NB3 Depth, NB3 Objects, Manual Region + My Looks)

struct SceneLayersDrawerView: View {
    let activeScopeTarget: String?
    let activeCustomMask: CustomMaskRegion?
    let hasDepthMap: Bool
    let isFetchingDepthMap: Bool
    let activeDepthMask: DepthRangeMask?
    let isShowingDepthHeatmap: Bool
    let detectedObjectLayers: [DetectedObjectLayer]
    let customObjectLayers: [DetectedObjectLayer]
    let isDetectingObjects: Bool
    let isIsolatingCustomObject: Bool
    @Binding var customObjectQueryText: String
    let activeObjectMask: ObjectLayerMask?
    let isActiveScopeInverted: Bool
    let isShowingMaskOverlay: Bool
    let isLoadingMaskOverlay: Bool
    let savedLooks: [SavedLookRecipe]
    let selectedImageName: String
    let isProcessing: Bool

    let onSelectFullImage: () -> Void
    let onSelectFoundationScope: (String) -> Void
    let onToggleMaskOverlay: () -> Void
    let onToggleInvertActiveMask: () -> Void
    let onFetchNB3SceneLayers: () -> Void
    let onFetchNB3Depth: () -> Void
    let onSelectDepthPreset: (DepthLayerPreset) -> Void
    let onOpenDepthTool: () -> Void
    let onToggleDepthHeatmap: () -> Void
    let onDetectNB3Objects: () -> Void
    let onIsolateCustomObject: (String) -> Void
    let onRemoveCustomObject: (DetectedObjectLayer) -> Void
    let onSelectDetectedObject: (DetectedObjectLayer) -> Void
    let onOpenObjectsTool: () -> Void
    let onBeginDrawMask: () -> Void
    let onClearCustomMask: () -> Void
    let onApplySavedLook: (SavedLookRecipe) -> Void
    let onDeleteSavedLook: (UUID) -> Void
    let onRenameSavedLook: (UUID, String) -> Void
    let onExportSavedLook: (SavedLookRecipe) -> Void
    let onImportSavedLook: () -> Void
    let onPasteJSON: () -> Void
    let onSelectSample: (BundledSamplePhoto) -> Void
    let onClose: () -> Void

    @State private var selectedTab: LeftDrawerTab = .layers
    @State private var renamingLook: SavedLookRecipe?
    @State private var renameDraft: String = ""

    private var isFullImageActive: Bool {
        activeScopeTarget == nil
            && activeCustomMask?.isValid != true
            && activeDepthMask?.isValid != true
            && activeObjectMask?.isValid != true
    }

    private static let foundationScopes: [(id: String, label: String, icon: String)] = [
        ("subject",    "Subject",    "person.crop.rectangle"),
        ("background", "Background", "photo.artframe"),
        ("face",       "Face",       "face.smiling"),
        ("top",        "Sky / Top",  "sun.horizon"),
        ("highlights", "Highlights", "sun.max"),
        ("shadows",    "Shadows",    "moon.stars")
    ]

    var body: some View {
        VStack(spacing: 0) {
            // Drawer Header
            HStack(spacing: 6) {
                Text(selectedTab == .layers ? "Scene Layers" : "My Looks")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(PromptRoomTheme.textPrimary)
                Spacer()
                if selectedTab == .layers && !isFullImageActive {
                    Button(action: onToggleInvertActiveMask) {
                        HStack(spacing: 3) {
                            Image(systemName: "rectangle.lefthalf.inset.filled.arrow.left")
                                .font(.system(size: 9, weight: .semibold))
                            Text("Invert")
                                .font(.system(size: 9.5, weight: .semibold))
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(
                            isActiveScopeInverted ? PromptRoomTheme.vermilion.opacity(0.20) : PromptRoomTheme.controlBg,
                            in: Capsule()
                        )
                        .overlay(
                            Capsule().stroke(
                                isActiveScopeInverted ? PromptRoomTheme.vermilion.opacity(0.50) : PromptRoomTheme.hairline,
                                lineWidth: 1
                            )
                        )
                        .foregroundStyle(isActiveScopeInverted ? PromptRoomTheme.vermilion : PromptRoomTheme.textSecondary)
                    }
                    .buttonStyle(.plain)
                    .help(isActiveScopeInverted ? "Acting outside mask — click to switch back inside" : "Invert mask to edit everything outside this layer")
                }
                if selectedTab == .layers && (!isFullImageActive || isShowingMaskOverlay) {
                    Button(action: onToggleMaskOverlay) {
                        HStack(spacing: 4) {
                            if isLoadingMaskOverlay {
                                ProgressView()
                                    .controlSize(.mini)
                                    .scaleEffect(0.65)
                            } else {
                                Image(systemName: isShowingMaskOverlay ? "eye.fill" : "eye.slash")
                                    .font(.system(size: 9.5, weight: .semibold))
                            }
                            Text("Overlay")
                                .font(.system(size: 9.5, weight: .semibold))
                        }
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(
                            isShowingMaskOverlay ? PromptRoomTheme.vermilion.opacity(0.18) : PromptRoomTheme.controlBg,
                            in: Capsule()
                        )
                        .overlay(
                            Capsule().stroke(
                                isShowingMaskOverlay ? PromptRoomTheme.vermilion.opacity(0.45) : PromptRoomTheme.hairline,
                                lineWidth: 1
                            )
                        )
                        .foregroundStyle(isShowingMaskOverlay ? PromptRoomTheme.vermilion : PromptRoomTheme.textSecondary)
                    }
                    .buttonStyle(.plain)
                    .help(isShowingMaskOverlay ? "Hide mask overlay (⇧⌘M)" : "Show mask overlay (⇧⌘M)")
                }
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(PromptRoomTheme.textSecondary)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Hide Scene Layers Drawer (⇧⌘P)")
            }
            .padding(.horizontal, 12)
            .padding(.top, 12)
            .padding(.bottom, 10)

            // Segmented Tabs (Scene Layers | My Looks)
            HStack(spacing: 3) {
                ForEach(LeftDrawerTab.allCases) { tab in
                    let isSelected = (tab == selectedTab)
                    let label = (tab == .saved && !savedLooks.isEmpty)
                        ? "My Looks (\(savedLooks.count))"
                        : tab.rawValue
                    Button {
                        selectedTab = tab
                    } label: {
                        Text(label)
                            .font(.system(size: 10.5, weight: isSelected ? .semibold : .medium))
                            .lineLimit(1)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 5)
                            .background(
                                isSelected ? PromptRoomTheme.controlBg : Color.clear,
                                in: RoundedRectangle(cornerRadius: 6, style: .continuous)
                            )
                            .foregroundStyle(isSelected ? PromptRoomTheme.textPrimary : PromptRoomTheme.textSecondary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(3)
            .background(PromptRoomTheme.cardInnerBg, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(PromptRoomTheme.hairline, lineWidth: 1))
            .padding(.horizontal, 12)
            .padding(.bottom, 10)

            Rectangle()
                .fill(PromptRoomTheme.hairline)
                .frame(height: 1)

            // Main Scroll Body
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if selectedTab == .saved {
                        savedLooksContent
                    } else {
                        sceneLayersContent
                    }
                }
                .padding(12)
            }
            .frame(maxHeight: .infinity)

            Rectangle()
                .fill(PromptRoomTheme.hairline)
                .frame(height: 1)

            // Compact Bottom Sample Photos Switcher
            VStack(alignment: .leading, spacing: 6) {
                Text("SAMPLES")
                    .font(.system(size: 9, weight: .bold, design: .rounded))
                    .foregroundStyle(PromptRoomTheme.textTertiary)

                LazyVGrid(columns: [GridItem(.flexible(), spacing: 5), GridItem(.flexible(), spacing: 5)], spacing: 5) {
                    ForEach(BundledSamplePhoto.allCases) { sample in
                        let isActive = (selectedImageName == sample.displayName)
                        Button {
                            onSelectSample(sample)
                        } label: {
                            Text(sample.displayName)
                                .font(.system(size: 10, weight: isActive ? .semibold : .medium))
                                .foregroundStyle(isActive ? PromptRoomTheme.cobalt : PromptRoomTheme.textSecondary)
                                .lineLimit(1)
                                .frame(maxWidth: .infinity)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 5)
                                .background(
                                    isActive ? PromptRoomTheme.cobalt.opacity(0.14) : PromptRoomTheme.cardInnerBg,
                                    in: RoundedRectangle(cornerRadius: 6)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6)
                                        .stroke(isActive ? PromptRoomTheme.cobalt.opacity(0.45) : PromptRoomTheme.hairline, lineWidth: 1)
                                )
                        }
                        .buttonStyle(.plain)
                        .disabled(isProcessing)
                        .help(sample.subtitle)
                    }
                }
            }
            .padding(10)
            .background(PromptRoomTheme.railBg)
        }
        .background(PromptRoomTheme.railBg)
        .alert("Rename Saved Look", isPresented: Binding(
            get: { renamingLook != nil },
            set: { if !$0 { renamingLook = nil } }
        )) {
            TextField("Look Name", text: $renameDraft)
            Button("Save") {
                if let target = renamingLook {
                    onRenameSavedLook(target.id, renameDraft)
                }
                renamingLook = nil
            }
            Button("Cancel", role: .cancel) {
                renamingLook = nil
            }
        }
    }

    @ViewBuilder
    private var sceneLayersContent: some View {
        // 1. Foundation Local Masks (Apple Vision + Pure GPU)
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("FOUNDATION SCOPES")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundStyle(PromptRoomTheme.textTertiary)
                Spacer()
                Text("LOCAL")
                    .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(PromptRoomTheme.emerald.opacity(0.85))
            }

            // Full Image Row
            Button(action: onSelectFullImage) {
                HStack(spacing: 7) {
                    Image(systemName: "photo")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(isFullImageActive ? PromptRoomTheme.cobalt : PromptRoomTheme.textSecondary)
                    Text("Full Image")
                        .font(.system(size: 11, weight: isFullImageActive ? .semibold : .medium))
                        .foregroundStyle(isFullImageActive ? PromptRoomTheme.textPrimary : PromptRoomTheme.textSecondary)
                    Spacer()
                    if isFullImageActive {
                        Circle()
                            .fill(PromptRoomTheme.cobalt)
                            .frame(width: 6, height: 6)
                    }
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(
                    isFullImageActive ? PromptRoomTheme.cobalt.opacity(0.14) : PromptRoomTheme.cardBg,
                    in: RoundedRectangle(cornerRadius: 7)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7)
                        .stroke(isFullImageActive ? PromptRoomTheme.cobalt.opacity(0.5) : PromptRoomTheme.hairline, lineWidth: 1)
                )
            }
            .buttonStyle(.plain)

            // 2-Column Vision + GPU Scope Pills
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 5), GridItem(.flexible(), spacing: 5)], spacing: 5) {
                ForEach(Self.foundationScopes, id: \.id) { scope in
                    let unwrappedActive = activeScopeTarget.map { FilterStep.unwrapInvertedTarget($0) }
                    let isSelected = (unwrappedActive?.baseTarget == scope.id)
                    let isSelectedInverted = isSelected && (unwrappedActive?.isInverted == true)
                    let activeTint = isSelectedInverted ? PromptRoomTheme.vermilion : PromptRoomTheme.cobalt
                    Button {
                        onSelectFoundationScope(scope.id)
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: scope.icon)
                                .font(.system(size: 9.5, weight: .semibold))
                                .foregroundStyle(isSelected ? activeTint : PromptRoomTheme.textTertiary)
                            Text(isSelectedInverted ? "Outside \(scope.label)" : scope.label)
                                .font(.system(size: 10.5, weight: isSelected ? .semibold : .medium))
                                .foregroundStyle(isSelected ? PromptRoomTheme.textPrimary : PromptRoomTheme.textSecondary)
                                .lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 6)
                        .background(
                            isSelected ? activeTint.opacity(0.16) : PromptRoomTheme.cardBg,
                            in: RoundedRectangle(cornerRadius: 7)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 7)
                                .stroke(isSelected ? activeTint.opacity(0.55) : PromptRoomTheme.hairline, lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                    .help("Scope chat & filters to \(scope.label) (click to preview rubylith mask)")
                }
            }
        }

        // 2. Manual Drawn Region Mask (Local)
        VStack(alignment: .leading, spacing: 6) {
            Text("MANUAL REGION")
                .font(.system(size: 9, weight: .bold, design: .monospaced))
                .foregroundStyle(PromptRoomTheme.textTertiary)

            if let cm = activeCustomMask, cm.isValid {
                let regionTint = cm.isInverted ? PromptRoomTheme.vermilion : PromptRoomTheme.cobalt
                HStack(spacing: 6) {
                    Image(systemName: cm.shape.systemImage)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(regionTint)
                    Text(cm.badgeLabel.capitalized)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(PromptRoomTheme.textPrimary)
                    Spacer()
                    Button("Edit", action: onBeginDrawMask)
                        .buttonStyle(.plain)
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(regionTint)
                    Button(action: onClearCustomMask) {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(PromptRoomTheme.textSecondary)
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 7)
                .background(regionTint.opacity(0.14), in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(regionTint.opacity(0.45), lineWidth: 1))
            } else {
                Button(action: onBeginDrawMask) {
                    HStack(spacing: 6) {
                        Image(systemName: "lasso")
                            .font(.system(size: 10.5, weight: .semibold))
                        Text("Draw Shape / Lasso…")
                            .font(.system(size: 11, weight: .medium))
                        Spacer()
                    }
                    .foregroundStyle(PromptRoomTheme.textSecondary)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 7)
                    .background(PromptRoomTheme.cardBg, in: RoundedRectangle(cornerRadius: 7))
                    .overlay(RoundedRectangle(cornerRadius: 7).stroke(PromptRoomTheme.hairline, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .disabled(isProcessing)
            }
        }

        // Visual Separator between Local Foundation Layers and Cloud Nano Banana 3 Layers
        HStack(spacing: 7) {
            Rectangle()
                .fill(PromptRoomTheme.strongBorder)
                .frame(height: 1)
            Text("NANO BANANA 3")
                .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                .foregroundStyle(PromptRoomTheme.violet.opacity(0.9))
                .fixedSize()
            Rectangle()
                .fill(PromptRoomTheme.strongBorder)
                .frame(height: 1)
        }
        .padding(.vertical, 2)

        // Unified 1-Click Parallel Fetch CTA (Depth Map + Auto-Detected Objects)
        if !hasDepthMap || detectedObjectLayers.isEmpty {
            let isFetchingAny = isFetchingDepthMap || isDetectingObjects
            let buttonLabel: String = {
                if isFetchingDepthMap && isDetectingObjects { return "Fetching Objects & Depth…" }
                if isFetchingDepthMap { return "Fetching Depth Map…" }
                if isDetectingObjects { return "Detecting Objects…" }
                if !hasDepthMap && detectedObjectLayers.isEmpty { return "Fetch Objects & Depth Map" }
                if !hasDepthMap { return "Fetch Depth Map" }
                return "Fetch Objects"
            }()

            Button(action: onFetchNB3SceneLayers) {
                HStack(spacing: 6) {
                    if isFetchingAny {
                        ProgressView()
                            .controlSize(.mini)
                            .scaleEffect(0.75)
                    } else {
                        Image(systemName: "sparkles")
                            .font(.system(size: 10.5, weight: .semibold))
                    }
                    Text(buttonLabel)
                        .font(.system(size: 11, weight: .semibold))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 7.5)
                .foregroundStyle(.white)
                .background(PromptRoomTheme.violet, in: RoundedRectangle(cornerRadius: 7))
            }
            .buttonStyle(.plain)
            .disabled(isFetchingAny || isIsolatingCustomObject || isProcessing)
            .help("Fetches both the 3D Depth Map and Auto-Detected Objects in parallel using Nano Banana 3")
        }

        // 3. NB3 3D Depth Layers
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("DEPTH LAYERS")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundStyle(PromptRoomTheme.textTertiary)
                Spacer()
                if hasDepthMap {
                    Button(action: onToggleDepthHeatmap) {
                        Text(isShowingDepthHeatmap ? "Mask" : "Map")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(PromptRoomTheme.sparkleGold)
                    }
                    .buttonStyle(.plain)
                    .help("Toggle cinema depth heatmap")

                    Button(action: onOpenDepthTool) {
                        Text("Sliders")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(PromptRoomTheme.violet)
                    }
                    .buttonStyle(.plain)
                    .help("Open Near / Far / Feather sliders & click-to-pick")

                    Button(action: onFetchNB3Depth) {
                        Text(isFetchingDepthMap ? "…" : "Refetch")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(PromptRoomTheme.textSecondary)
                    }
                    .buttonStyle(.plain)
                    .disabled(isFetchingDepthMap || isProcessing)
                }
            }

            if !hasDepthMap {
                HStack(spacing: 6) {
                    if isFetchingDepthMap {
                        ProgressView()
                            .controlSize(.mini)
                            .scaleEffect(0.65)
                        Text("Fetching depth map…")
                            .font(.system(size: 10.5))
                            .foregroundStyle(PromptRoomTheme.textSecondary)
                    } else {
                        Image(systemName: "square.3.layers.3d")
                            .font(.system(size: 10))
                            .foregroundStyle(PromptRoomTheme.textTertiary)
                        Text("Near / Mid / Far 3D depth planes")
                            .font(.system(size: 10.5))
                            .foregroundStyle(PromptRoomTheme.textTertiary)
                    }
                    Spacer()
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 7)
                .background(PromptRoomTheme.cardBg, in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(PromptRoomTheme.hairline, lineWidth: 1))
            } else {
                VStack(spacing: 4) {
                    ForEach([DepthLayerPreset.near, .mid, .far], id: \.self) { preset in
                        let isSelected = (activeDepthMask?.matchedPreset == preset && activeObjectMask == nil && activeCustomMask == nil)
                        let isSelectedInverted = isSelected && (activeDepthMask?.isInverted == true)
                        let rowTint = isSelectedInverted ? PromptRoomTheme.vermilion : PromptRoomTheme.violet
                        let range = preset.defaultRange
                        Button {
                            onSelectDepthPreset(preset)
                        } label: {
                            HStack(spacing: 7) {
                                Image(systemName: "square.3.layers.3d")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(isSelected ? rowTint : PromptRoomTheme.textTertiary)
                                Text(isSelectedInverted ? "Outside \(preset.displayName)" : "\(preset.displayName) Plane")
                                    .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                                    .foregroundStyle(isSelected ? PromptRoomTheme.textPrimary : PromptRoomTheme.textSecondary)
                                Spacer()
                                Text("\(Int((range.min * 100).rounded()))–\(Int((range.max * 100).rounded()))%")
                                    .font(.system(size: 9.5, design: .monospaced))
                                    .foregroundStyle(PromptRoomTheme.textTertiary)
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 6)
                            .background(
                                isSelected ? rowTint.opacity(0.18) : PromptRoomTheme.cardBg,
                                in: RoundedRectangle(cornerRadius: 7)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: 7)
                                    .stroke(isSelected ? rowTint.opacity(0.55) : PromptRoomTheme.hairline, lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }

        // 4. NB3 Auto-Detected Object Layers
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("AUTO-DETECTED OBJECTS")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundStyle(PromptRoomTheme.textTertiary)
                Spacer()
                if !detectedObjectLayers.isEmpty {
                    Button(action: onOpenObjectsTool) {
                        Text("Feather")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(PromptRoomTheme.emerald)
                    }
                    .buttonStyle(.plain)

                    Button(action: onDetectNB3Objects) {
                        Text(isDetectingObjects ? "…" : "Re-detect")
                            .font(.system(size: 9.5, weight: .medium))
                            .foregroundStyle(PromptRoomTheme.textSecondary)
                    }
                    .buttonStyle(.plain)
                    .disabled(isDetectingObjects || isIsolatingCustomObject || isProcessing)
                }
            }

            if detectedObjectLayers.isEmpty {
                HStack(spacing: 6) {
                    if isDetectingObjects {
                        ProgressView()
                            .controlSize(.mini)
                            .scaleEffect(0.65)
                        Text("Detecting objects…")
                            .font(.system(size: 10.5))
                            .foregroundStyle(PromptRoomTheme.textSecondary)
                    } else {
                        Image(systemName: "viewfinder")
                            .font(.system(size: 10))
                            .foregroundStyle(PromptRoomTheme.textTertiary)
                        Text("Auto-segmented scene objects")
                            .font(.system(size: 10.5))
                            .foregroundStyle(PromptRoomTheme.textTertiary)
                    }
                    Spacer()
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 7)
                .background(PromptRoomTheme.cardBg, in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).stroke(PromptRoomTheme.hairline, lineWidth: 1))
            } else {
                VStack(spacing: 4) {
                    ForEach(detectedObjectLayers) { layer in
                        objectLayerRow(layer, removable: false)
                    }
                }
            }
        }

        // 5. NB3 Custom Found Object Masks (Referring Segmentation)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text("CUSTOM MASKS")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundStyle(PromptRoomTheme.textTertiary)
                Spacer()
                if !customObjectLayers.isEmpty {
                    Button(action: onOpenObjectsTool) {
                        Text("Feather")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(PromptRoomTheme.emerald)
                    }
                    .buttonStyle(.plain)
                }
            }

            customObjectMaskInput

            if !customObjectLayers.isEmpty {
                VStack(spacing: 4) {
                    ForEach(customObjectLayers) { layer in
                        objectLayerRow(layer, removable: true)
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func objectLayerRow(_ layer: DetectedObjectLayer, removable: Bool) -> some View {
        let isSelected = (activeObjectMask?.objectID == layer.id)
        let isSelectedInverted = isSelected && (activeObjectMask?.isInverted == true)
        let rowTint = isSelectedInverted ? PromptRoomTheme.vermilion : PromptRoomTheme.emerald
        HStack(spacing: 4) {
            Button {
                onSelectDetectedObject(layer)
            } label: {
                HStack(spacing: 7) {
                    Circle()
                        .fill(PromptRoomTheme.color(fromHex: layer.hexColor))
                        .frame(width: 7, height: 7)
                    Text(isSelectedInverted ? "Outside \(layer.label)" : layer.label)
                        .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(isSelected ? PromptRoomTheme.textPrimary : PromptRoomTheme.textSecondary)
                        .lineLimit(1)
                    Spacer()
                    Text("\(max(1, Int((layer.coverageFraction * 100).rounded())))%")
                        .font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(PromptRoomTheme.textTertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if removable {
                Button {
                    onRemoveCustomObject(layer)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 8.5, weight: .semibold))
                        .foregroundStyle(PromptRoomTheme.textTertiary)
                        .frame(width: 16, height: 16)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Remove \(layer.label) mask")
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(
            isSelected ? rowTint.opacity(0.18) : PromptRoomTheme.cardBg,
            in: RoundedRectangle(cornerRadius: 7)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7)
                .stroke(isSelected ? rowTint.opacity(0.55) : PromptRoomTheme.hairline, lineWidth: 1)
        )
    }

    private var customObjectMaskInput: some View {
        let trimmedQuery = customObjectQueryText.trimmingCharacters(in: .whitespacesAndNewlines)
        let isBusy = isDetectingObjects || isIsolatingCustomObject || isProcessing

        return HStack(spacing: 5) {
            Image(systemName: "sparkle.magnifyingglass")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(PromptRoomTheme.emerald.opacity(0.85))

            TextField("Find mask (e.g. boats)…", text: $customObjectQueryText)
                .textFieldStyle(.plain)
                .font(.system(size: 10.5))
                .foregroundStyle(PromptRoomTheme.textPrimary)
                .disabled(isBusy)
                .onSubmit {
                    guard !trimmedQuery.isEmpty, !isBusy else { return }
                    onIsolateCustomObject(trimmedQuery)
                }

            Button {
                onIsolateCustomObject(trimmedQuery)
            } label: {
                Group {
                    if isIsolatingCustomObject {
                        ProgressView()
                            .controlSize(.mini)
                            .scaleEffect(0.65)
                            .frame(width: 16, height: 14)
                    } else {
                        Text("Find")
                            .font(.system(size: 10, weight: .semibold))
                    }
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 3.5)
                .foregroundStyle(
                    (!trimmedQuery.isEmpty && !isBusy) ? .white : PromptRoomTheme.textTertiary
                )
                .background(
                    (!trimmedQuery.isEmpty && !isBusy) ? PromptRoomTheme.emerald : PromptRoomTheme.controlBg,
                    in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                )
            }
            .buttonStyle(.plain)
            .disabled(trimmedQuery.isEmpty || isBusy)
            .help("Isolate a custom object mask with Nano Banana 3")
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(PromptRoomTheme.cardBg, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .stroke(PromptRoomTheme.hairline, lineWidth: 1)
        )
    }

    @ViewBuilder
    private var savedLooksContent: some View {
        if savedLooks.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text("No Saved Looks Yet")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(PromptRoomTheme.textPrimary)
                Text("Build your own custom filter pipeline via chat or + Filter, then click \"Save Look\" to reuse it across photos.")
                    .font(.caption2)
                    .foregroundStyle(PromptRoomTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                    Button("Paste JSON", action: onPasteJSON)
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    Button("Import…", action: onImportSavedLook)
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(PromptRoomTheme.cardBg, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(PromptRoomTheme.hairline, lineWidth: 1))
        } else {
            ForEach(savedLooks) { recipe in
                Button {
                    onApplySavedLook(recipe)
                } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 5) {
                            if recipe.includesGenerativeEdit {
                                Image(systemName: "wand.and.stars")
                                    .font(.system(size: 9.5))
                                    .foregroundStyle(PromptRoomTheme.violet)
                            }
                            Text(recipe.name)
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundStyle(PromptRoomTheme.textPrimary)
                                .lineLimit(1)
                            Spacer(minLength: 2)
                        }
                        Text(recipe.summaryText)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(PromptRoomTheme.textSecondary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(PromptRoomTheme.cardBg, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(
                                recipe.includesGenerativeEdit
                                    ? PromptRoomTheme.violet.opacity(0.32)
                                    : PromptRoomTheme.hairline,
                                lineWidth: 1
                            )
                    )
                }
                .buttonStyle(.plain)
                .disabled(isProcessing)
                .opacity(isProcessing ? 0.5 : 1.0)
                .contextMenu {
                    Button("Apply Look") { onApplySavedLook(recipe) }
                    Button("Rename…") {
                        renameDraft = recipe.name
                        renamingLook = recipe
                    }
                    Button("Export JSON…") { onExportSavedLook(recipe) }
                    Divider()
                    Button("Delete", role: .destructive) { onDeleteSavedLook(recipe.id) }
                }
            }

            HStack(spacing: 10) {
                Button("Paste JSON (⇧⌘V)", action: onPasteJSON)
                    .buttonStyle(.plain)
                    .font(.caption2)
                    .foregroundStyle(PromptRoomTheme.textSecondary)
                Spacer()
                Button("Import…", action: onImportSavedLook)
                    .buttonStyle(.plain)
                    .font(.caption2)
                    .foregroundStyle(PromptRoomTheme.textSecondary)
            }
            .padding(.top, 4)
            .padding(.horizontal, 2)
        }
    }
}
