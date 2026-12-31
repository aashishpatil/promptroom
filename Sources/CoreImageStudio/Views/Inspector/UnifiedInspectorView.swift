import SwiftUI
import PromptRoomCore

// MARK: - Right Inspector (Edit Pipeline & Streamlined Prompt Composer ONLY)

struct UnifiedInspectorView: View {
    @Bindable var viewModel: StudioViewModel
    let onOpenSaveLook: (UUID?) -> Void
    let onOpenGeminiSettings: () -> Void
    @State private var isShowingManualFilterPicker: Bool = false

    var body: some View {
        VStack(spacing: 0) {
            // Streamlined Edit Pipeline Header (telemetry moved to top-right Session HUD!)
            InspectorHeaderView(
                activeFilterCount: viewModel.activeFilterStack.filter(\.isEnabled).count,
                totalFilterCount: viewModel.activeFilterStack.count,
                activeGenerativeCount: viewModel.promptTurns.filter { $0.generativeEdit?.isEnabled == true }.count,
                turnCount: viewModel.promptTurns.count,
                hasAppliedCrop: viewModel.hasAppliedCrop,
                hasEnabledEdits: viewModel.hasEnabledEdits,
                isProcessing: viewModel.isProcessing,
                onSaveLook: { onOpenSaveLook(nil) },
                onClearAll: { viewModel.resetToOriginal() }
            )

            Rectangle()
                .fill(PromptRoomTheme.hairline)
                .frame(height: 1)

            // Scrollable Edit Pipeline Timeline (100% dedicated to pipeline nodes + non-blocking setup card!)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 11) {
                        if let error = viewModel.errorMessage {
                            StatusBanner(
                                message: error,
                                isError: true,
                                onCopyBugReport: { viewModel.copyBugReport() },
                                onOpenGeminiSettings: error.localizedCaseInsensitiveContains("Gemini API key") ? onOpenGeminiSettings : nil,
                                onDismiss: { viewModel.errorMessage = nil }
                            )
                        }

                        if let success = viewModel.successMessage {
                            StatusBanner(
                                message: success,
                                isError: false,
                                onDismiss: { viewModel.successMessage = nil }
                            )
                        }

                        // Non-blocking Gemma 4 Onboarding & Download Progress Card + Instant Tinkering Playground
                        if !viewModel.modelState.isReady {
                            ModelOnboardingCard(
                                state: viewModel.modelState,
                                hasGeminiKey: viewModel.hasGeminiAPIKey,
                                isShowingMaskOverlay: viewModel.isShowingMaskOverlay,
                                onCancelDownload: { viewModel.cancelModelDownload() },
                                onResumeDownload: { viewModel.resumeModelDownload() },
                                onRetryDownload: { viewModel.retryModelLoad() },
                                onTrySubjectMask: { viewModel.toggleMaskOverlay(target: "subject") },
                                onOpenManualFilter: { isShowingManualFilterPicker = true },
                                onUseGeminiOrKey: {
                                    if viewModel.hasGeminiAPIKey {
                                        viewModel.routingMode = .aiEdit
                                        viewModel.requestFocusPrompt()
                                    } else {
                                        onOpenGeminiSettings()
                                    }
                                }
                            )
                        }

                        if viewModel.promptTurns.isEmpty {
                            if viewModel.modelState.isReady {
                                EmptyFilterChainCard(
                                    onFillPrompt: { draft in
                                        viewModel.populatePromptDraft(draft)
                                    },
                                    onOpenLayers: {
                                        withAnimation(.easeInOut(duration: 0.18)) {
                                            viewModel.isShowingLayersDrawer = true
                                        }
                                    },
                                    onOpenManualFilter: {
                                        isShowingManualFilterPicker = true
                                    }
                                )
                            }
                        } else {
                            VStack(alignment: .leading, spacing: 11) {
                                ForEach(viewModel.promptTurns) { turn in
                                    PromptTurnCard(
                                        turn: turn,
                                        isProcessing: viewModel.isProcessing,
                                        activeOverlayMaskTarget: viewModel.isShowingMaskOverlay ? viewModel.selectedMaskOverlayTarget : nil,
                                        inspectedCustomMask: viewModel.isShowingMaskOverlay ? viewModel.inspectedCustomMask : nil,
                                        inspectedDepthMask: viewModel.isShowingMaskOverlay ? viewModel.inspectedDepthMask : nil,
                                        inspectedObjectMask: viewModel.isShowingMaskOverlay ? viewModel.inspectedObjectMask : nil,
                                        onToggleTurn: { viewModel.togglePromptTurn(id: $0) },
                                        onToggleGenerative: { viewModel.toggleGenerativeEdit(turnId: $0) },
                                        onToggleGenerativeMaskBlend: { viewModel.toggleGenerativeMaskEnforcement(turnId: $0) },
                                        onInvertGenerativeMask: { viewModel.toggleGenerativeMaskInvert(turnId: $0) },
                                        onUpdateGenerativeMaskFeather: { turnId, feather in
                                            viewModel.updateGenerativeMaskFeather(turnId: turnId, feather: feather)
                                        },
                                        onToggleStep: { viewModel.toggleFilterStep(id: $0) },
                                        onInvertStepMask: { viewModel.toggleStepMaskInvert(stepId: $0) },
                                        onInspectMaskTarget: { target in
                                            viewModel.toggleMaskOverlay(target: target)
                                        },
                                        onInspectCustomMask: { region in
                                            viewModel.toggleCustomMaskOverlay(region)
                                        },
                                        onInspectDepthMask: { depthMask in
                                            viewModel.toggleDepthMaskOverlay(depthMask)
                                        },
                                        onInspectObjectMask: { objMask in
                                            viewModel.toggleObjectMaskOverlay(objMask)
                                        },
                                        onUpdateStepDepthMask: { stepId, newMask in
                                            viewModel.updateStepDepthMask(stepId: stepId, newMask: newMask)
                                        },
                                        onDeleteTurn: { viewModel.deletePromptTurn(id: $0) },
                                        onEditPrompt: { viewModel.loadTurnPromptIntoComposer(turnId: $0) },
                                        onSaveTurnLook: { onOpenSaveLook($0) },
                                        onRetryWithAI: { viewModel.retryTurnWithAIEdit(turnId: $0) },
                                        onCopyJSON: { viewModel.copyRecipeJSON(forTurnId: $0) },
                                        onCopySwift: { viewModel.copySwiftCode(forTurnId: $0) },
                                        onCopyBugReport: { viewModel.copyBugReport(forTurnId: $0) },
                                        onUpdateParameter: { stepId, key, val in
                                            viewModel.updateParameter(stepId: stepId, parameterKey: key, newValue: val)
                                        },
                                        onResetParameter: { stepId, fn, key in
                                            viewModel.resetParameterToDefault(stepId: stepId, filterName: fn, parameterKey: key)
                                        },
                                        onBeginInteractiveEdit: { viewModel.beginInteractiveEdit() },
                                        onEndInteractiveEdit: { viewModel.endInteractiveEdit() }
                                    )
                                }
                            }
                        }

                        Color.clear
                            .frame(height: 1)
                            .id("bottomTurn")
                    }
                    .padding(14)
                }
                .frame(maxHeight: .infinity)
                .onChange(of: viewModel.promptTurns.count) { _, _ in
                    withAnimation {
                        proxy.scrollTo("bottomTurn", anchor: .bottom)
                    }
                }
            }

            Rectangle()
                .fill(PromptRoomTheme.hairline)
                .frame(height: 1)

            // Streamlined Prompt Composer (Zero Presets clutter, Zero fake regex predictor, Honest Local AI Guard)
            PromptInputSection(
                promptText: $viewModel.promptText,
                useVision: $viewModel.useVisionForPrompt,
                routingMode: $viewModel.routingMode,
                modelState: viewModel.modelState,
                focusRequestID: viewModel.focusPromptRequestID,
                pendingCloudEdit: viewModel.pendingCloudEdit,
                activeCustomMask: viewModel.activeCustomMask,
                activeDepthMask: viewModel.hasDepthMap ? viewModel.activeDepthMask : nil,
                activeObjectMask: viewModel.activeObjectMask,
                activeScopeTarget: viewModel.activeScopeTarget,
                hasGeminiKey: viewModel.hasGeminiAPIKey,
                isProcessing: viewModel.isProcessing,
                onSubmit: { viewModel.submitCurrentPrompt() },
                onApproveCloudEdit: { viewModel.approvePendingCloudEdit() },
                onFallbackCloudToFilters: { viewModel.fallbackPendingCloudEditToFilters() },
                onCancelCloudEdit: { viewModel.cancelPendingCloudEdit() },
                onEditCustomMask: { viewModel.beginMaskTool() },
                onClearCustomMask: { viewModel.clearCustomMask() },
                onEditDepthMask: { viewModel.beginDepthTool() },
                onClearDepthMask: { viewModel.clearActiveDepthMask() },
                onEditObjectMask: { viewModel.beginObjectsTool() },
                onClearObjectMask: { viewModel.clearActiveObjectMask() },
                onClearScopeTarget: { viewModel.clearFoundationScope() },
                onToggleInvertActiveMask: { viewModel.toggleActiveMaskInvert() },
                onOpenManualFilterPicker: { isShowingManualFilterPicker = true },
                onOpenGeminiSettings: onOpenGeminiSettings
            )
            .padding(12)
            .background(PromptRoomTheme.railBg)
        }
        .background(PromptRoomTheme.railBg)
        .sheet(isPresented: $isShowingManualFilterPicker) {
            ManualFilterPickerSheet(
                customMaskLabel: (viewModel.activeCustomMask?.isValid == true) ? viewModel.activeCustomMask?.shape.displayName : nil,
                hasDepthMap: viewModel.hasDepthMap,
                activeDepthLabel: (viewModel.hasDepthMap && viewModel.activeDepthMask?.isValid == true) ? viewModel.activeDepthMask?.shortPresetLabel : nil,
                detectedObjects: viewModel.allObjectLayers,
                initialTarget: {
                    if viewModel.activeCustomMask?.isValid == true { return "region" }
                    if let om = viewModel.activeObjectMask, om.isValid { return om.objectID }
                    if viewModel.hasDepthMap, viewModel.activeDepthMask?.isValid == true { return "depth:range" }
                    if let scope = viewModel.activeScopeTarget { return scope }
                    return "full"
                }(),
                initialInverted: viewModel.isActiveScopeInverted
            ) { item, target in
                viewModel.addManualFilter(item, target: target)
            }
        }
    }
}

// MARK: - Clean Edit Pipeline Header

struct InspectorHeaderView: View {
    let activeFilterCount: Int
    let totalFilterCount: Int
    let activeGenerativeCount: Int
    let turnCount: Int
    let hasAppliedCrop: Bool
    let hasEnabledEdits: Bool
    let isProcessing: Bool
    let onSaveLook: () -> Void
    let onClearAll: () -> Void

    private var subtitleText: String {
        let totalOps = totalFilterCount + activeGenerativeCount
        let activeOps = activeFilterCount + activeGenerativeCount
        let cropTag = hasAppliedCrop ? " · Cropped" : ""
        if turnCount == 0 {
            return "Ready · 0 ops active\(cropTag)"
        }
        return "\(activeOps)/\(totalOps) \(totalOps == 1 ? "op" : "ops") active\(cropTag)"
    }

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Edit Pipeline")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(PromptRoomTheme.textPrimary)
                Text(subtitleText)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(PromptRoomTheme.textSecondary)
            }

            Spacer()

            if activeFilterCount + activeGenerativeCount > 0 {
                Button(action: onSaveLook) {
                    Label("Save Look", systemImage: "bookmark")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(isProcessing)
                .help("Save active edit pipeline to My Looks")
            }

            if turnCount > 0 || hasAppliedCrop {
                Button("Reset", action: onClearAll)
                    .font(.system(size: 11.5, weight: .medium))
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(isProcessing)
                    .help("Clear all edits and crop and revert to original (Undoable with ⌘Z)")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }
}

// MARK: - Non-Blocking First-Run Gemma 4 Setup Card & Instant Tinkering Playground

struct ModelOnboardingCard: View {
    let state: ModelLoadState
    let hasGeminiKey: Bool
    let isShowingMaskOverlay: Bool
    let onCancelDownload: () -> Void
    let onResumeDownload: () -> Void
    let onRetryDownload: () -> Void
    let onTrySubjectMask: () -> Void
    let onOpenManualFilter: () -> Void
    let onUseGeminiOrKey: () -> Void

    private var activeStep: Int {
        switch state {
        case .idle, .paused, .downloading: return 1
        case .loading(_, let step): return step
        case .ready: return 4
        case .failed: return 1
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            // Top Title + Action
            HStack(alignment: .top, spacing: 8) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7)
                        .fill(headerTint.opacity(0.16))
                        .frame(width: 28, height: 28)
                    Image(systemName: headerIcon)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(headerTint)
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(headerTitle)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(PromptRoomTheme.textPrimary)
                    Text(headerSubtitle)
                        .font(.system(size: 10.5))
                        .foregroundStyle(PromptRoomTheme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 4)

                actionButton
            }

            // 3-Step Pipeline Indicator (1. Download -> 2. Load Metal -> 3. Inject v10 LoRA)
            HStack(spacing: 6) {
                stepPill(index: 1, title: "Download")
                stepPill(index: 2, title: "Metal")
                stepPill(index: 3, title: "v10 LoRA")
            }

            // Live Progress Telemetry Bar (bytes / speed / ETA)
            switch state {
            case .downloading(let progress):
                VStack(alignment: .leading, spacing: 5) {
                    ProgressView(value: progress.fraction)
                        .progressViewStyle(.linear)
                        .tint(PromptRoomTheme.cobalt)

                    HStack(spacing: 6) {
                        Text("\(progress.percentInt)%")
                            .font(.system(size: 10.5, weight: .bold, design: .monospaced))
                            .foregroundStyle(PromptRoomTheme.cobalt)
                        Text("·")
                            .foregroundStyle(PromptRoomTheme.textTertiary)
                        Text(progress.formattedBytes)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(PromptRoomTheme.textSecondary)
                        Spacer()
                        if let speedETA = progress.formattedSpeedAndETA {
                            Text(speedETA)
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(PromptRoomTheme.textSecondary)
                        }
                    }
                }
                .padding(9)
                .background(PromptRoomTheme.cardInnerBg, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(PromptRoomTheme.hairline, lineWidth: 1))

            case .loading(let message, _):
                HStack(spacing: 7) {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(PromptRoomTheme.cobalt)
                    Text(message)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(PromptRoomTheme.textSecondary)
                    Spacer()
                }
                .padding(9)
                .background(PromptRoomTheme.cardInnerBg, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(PromptRoomTheme.hairline, lineWidth: 1))

            case .paused(let reason, let isLowDisk, _):
                HStack(alignment: .top, spacing: 7) {
                    Image(systemName: isLowDisk ? "externaldrive.badge.exclamationmark" : "pause.circle.fill")
                        .font(.system(size: 11.5))
                        .foregroundStyle(isLowDisk ? PromptRoomTheme.vermilion : PromptRoomTheme.textSecondary)
                        .padding(.top, 1)
                    Text(reason)
                        .font(.system(size: 10.5))
                        .foregroundStyle(isLowDisk ? PromptRoomTheme.vermilion : PromptRoomTheme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    (isLowDisk ? PromptRoomTheme.vermilion.opacity(0.10) : PromptRoomTheme.cardInnerBg),
                    in: RoundedRectangle(cornerRadius: 8)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(isLowDisk ? PromptRoomTheme.vermilion.opacity(0.35) : PromptRoomTheme.hairline, lineWidth: 1)
                )

            case .failed(let reason):
                HStack(alignment: .top, spacing: 7) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11.5))
                        .foregroundStyle(PromptRoomTheme.vermilion)
                        .padding(.top, 1)
                    Text(reason)
                        .font(.system(size: 10.5))
                        .foregroundStyle(PromptRoomTheme.vermilion)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(PromptRoomTheme.vermilion.opacity(0.10), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(PromptRoomTheme.vermilion.opacity(0.35), lineWidth: 1))

            case .idle, .ready:
                EmptyView()
            }

            Rectangle()
                .fill(PromptRoomTheme.hairline)
                .frame(height: 1)

            // Instant Tinkering Playground (Zero Dead Time while Gemma downloads!)
            VStack(alignment: .leading, spacing: 7) {
                Text("TRY RIGHT NOW WHILE SETTING UP")
                    .font(.system(size: 9, weight: .bold, design: .monospaced))
                    .foregroundStyle(PromptRoomTheme.textTertiary)

                HStack(spacing: 6) {
                    playgroundButton(
                        title: isShowingMaskOverlay ? "Hide Mask" : "Subject Mask",
                        icon: "person.crop.rectangle",
                        tint: PromptRoomTheme.vermilion,
                        isHighlighted: isShowingMaskOverlay,
                        action: onTrySubjectMask
                    )
                    .help("Inspect Apple Vision segmentation live on the canvas right now")

                    playgroundButton(
                        title: "Add CIFilter",
                        icon: "slider.horizontal.3",
                        tint: PromptRoomTheme.cobalt,
                        isHighlighted: false,
                        action: onOpenManualFilter
                    )
                    .help("Apply any Core Image or Metal Pro filter with live GPU sliders right now")

                    playgroundButton(
                        title: hasGeminiKey ? "Gemini AI" : "Gemini Key",
                        icon: hasGeminiKey ? "wand.and.stars" : "key.fill",
                        tint: hasGeminiKey ? PromptRoomTheme.violet : PromptRoomTheme.sparkleGold,
                        isHighlighted: false,
                        action: onUseGeminiOrKey
                    )
                    .help(hasGeminiKey
                        ? "Switch composer to Gemini AI immediately"
                        : "Add a Google AI Studio Gemini API key to start generating or editing right away")
                }
            }
        }
        .padding(12)
        .background(PromptRoomTheme.cardBg, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .stroke(PromptRoomTheme.strongBorder, lineWidth: 1)
        )
    }

    private var headerIcon: String {
        switch state {
        case .downloading: return "arrow.down.circle.fill"
        case .loading: return "cpu"
        case .paused(_, let isLowDisk, _): return isLowDisk ? "externaldrive.badge.exclamationmark" : "pause.circle"
        case .failed: return "exclamationmark.triangle.fill"
        case .idle, .ready: return "sparkles"
        }
    }

    private var headerTint: Color {
        switch state {
        case .downloading: return PromptRoomTheme.cobalt
        case .loading: return PromptRoomTheme.sparkleGold
        case .paused(_, let isLowDisk, _): return isLowDisk ? PromptRoomTheme.vermilion : PromptRoomTheme.textSecondary
        case .failed: return PromptRoomTheme.vermilion
        case .idle, .ready: return PromptRoomTheme.emerald
        }
    }

    private var headerTitle: String {
        switch state {
        case .downloading: return "Downloading Local AI (Gemma 4 E4B)"
        case .loading: return "Warming Up Gemma 4 on Metal"
        case .paused(_, let isLowDisk, _): return isLowDisk ? "Not Enough Free Disk Space" : "Local AI Download Paused"
        case .failed: return "Local AI Setup Failed"
        case .idle: return "Preparing Local AI Engine…"
        case .ready: return "Local AI Ready"
        }
    }

    private var headerSubtitle: String {
        switch state {
        case .downloading:
            return "One-time ~5.1 GB download · runs privately on Apple Silicon."
        case .loading:
            return "Weights cached locally — loading into unified GPU memory."
        case .paused(_, let isLowDisk, _):
            return isLowDisk
                ? "Free up space to download Gemma 4, or edit using CIFilters & Gemini."
                : "Completed files stay cached so resuming picks up where it left off."
        case .failed:
            return "Check your connection and retry, or keep editing with CIFilters & Gemini."
        case .idle, .ready:
            return "Checking local Metal model cache…"
        }
    }

    @ViewBuilder
    private var actionButton: some View {
        switch state {
        case .downloading:
            Button("Skip", action: onCancelDownload)
                .buttonStyle(.bordered)
                .controlSize(.small)
                .help("Cancel download for now (you can resume anytime)")
        case .paused(_, let isLowDisk, _):
            Button(isLowDisk ? "Check Again" : "Resume", action: onResumeDownload)
                .buttonStyle(.borderedProminent)
                .tint(PromptRoomTheme.cobalt)
                .controlSize(.small)
        case .failed:
            Button("Retry", action: onRetryDownload)
                .buttonStyle(.borderedProminent)
                .tint(PromptRoomTheme.cobalt)
                .controlSize(.small)
        default:
            EmptyView()
        }
    }

    private func stepPill(index: Int, title: String) -> some View {
        let isDone = activeStep > index
        let isCurrent = activeStep == index && state.isDownloadingOrLoading
        return HStack(spacing: 4) {
            Image(systemName: isDone ? "checkmark.circle.fill" : (isCurrent ? "circle.inset.filled" : "circle"))
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(isDone ? PromptRoomTheme.emerald : (isCurrent ? PromptRoomTheme.cobalt : PromptRoomTheme.textTertiary))
            Text("\(index). \(title)")
                .font(.system(size: 10, weight: isCurrent || isDone ? .semibold : .medium, design: .monospaced))
                .foregroundStyle(isDone ? PromptRoomTheme.emerald : (isCurrent ? PromptRoomTheme.textPrimary : PromptRoomTheme.textTertiary))
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 4)
        .background(
            isCurrent ? PromptRoomTheme.cobalt.opacity(0.14) : PromptRoomTheme.cardInnerBg,
            in: RoundedRectangle(cornerRadius: 6)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6)
                .stroke(isCurrent ? PromptRoomTheme.cobalt.opacity(0.45) : PromptRoomTheme.hairline, lineWidth: 1)
        )
    }

    private func playgroundButton(
        title: String,
        icon: String,
        tint: Color,
        isHighlighted: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(tint)
                Text(title)
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(PromptRoomTheme.textPrimary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 6)
            .padding(.vertical, 6)
            .background(
                isHighlighted ? tint.opacity(0.20) : PromptRoomTheme.cardInnerBg,
                in: RoundedRectangle(cornerRadius: 7)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 7)
                    .stroke(isHighlighted ? tint.opacity(0.55) : PromptRoomTheme.hairline, lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }
}


// MARK: - Status Banner & Empty State

struct StatusBanner: View {
    let message: String
    let isError: Bool
    var onCopyBugReport: (() -> Void)? = nil
    var onOpenGeminiSettings: (() -> Void)? = nil
    let onDismiss: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .foregroundStyle(isError ? PromptRoomTheme.vermilion : PromptRoomTheme.emerald)
                .font(.caption)

            VStack(alignment: .leading, spacing: 4) {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(PromptRoomTheme.textPrimary)

                if let onOpenGeminiSettings {
                    Button("Configure Gemini API Key…", action: onOpenGeminiSettings)
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                }
            }

            Spacer()

            if let onCopyBugReport {
                Button(action: onCopyBugReport) {
                    Image(systemName: "doc.on.clipboard")
                        .font(.caption)
                        .foregroundStyle(PromptRoomTheme.vermilion)
                }
                .buttonStyle(.plain)
                .help("Copy error diagnostics to clipboard")
            }

            Button(action: onDismiss) {
                Image(systemName: "xmark")
                    .font(.caption2)
                    .foregroundStyle(PromptRoomTheme.textSecondary)
            }
            .buttonStyle(.plain)
        }
        .padding(10)
        .background(
            (isError ? PromptRoomTheme.vermilion : PromptRoomTheme.emerald).opacity(0.12),
            in: RoundedRectangle(cornerRadius: 8)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8)
                .stroke((isError ? PromptRoomTheme.vermilion : PromptRoomTheme.emerald).opacity(0.28), lineWidth: 1)
        )
    }
}

struct EmptyFilterChainCard: View {
    let onFillPrompt: (String) -> Void
    let onOpenLayers: () -> Void
    let onOpenManualFilter: () -> Void

    private static let starterPrompts: [String] = [
        // Native & compound Core Image (CIFilter) chains
        "Lift shadows, boost contrast, and warm up the colors",
        "Darken the sky, boost vibrance, and sharpen details",
        "Blur the background and brighten the subject",
        "Make it dramatic black and white with a dark vignette",
        // Custom Metal Pro & Spatial filters
        "Cut through the haze and deepen blue skies",
        "Fix leaning verticals"
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 8) {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(PromptRoomTheme.cobalt)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Manual GPU Darkroom · Chat-Driven")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(PromptRoomTheme.textPrimary)
                    Text("Core Image & Metal filters + NB3 Depth & Object layers")
                        .font(.caption2)
                        .foregroundStyle(PromptRoomTheme.textSecondary)
                }
            }

            Text("Pick any Scene Layer on the left (Subject, Depth plane, or Detected Object), then describe an adjustment below or add a filter manually. Every step stays non-destructive with live sliders.")
                .font(.caption)
                .foregroundStyle(PromptRoomTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 5) {
                Text("EXAMPLE COMMANDS (CLICK TO FILL CHAT)")
                    .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                    .foregroundStyle(PromptRoomTheme.textTertiary)

                ForEach(Self.starterPrompts, id: \.self) { example in
                    Button {
                        onFillPrompt(example)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "text.bubble")
                                .font(.system(size: 9.5))
                                .foregroundStyle(PromptRoomTheme.cobalt)
                            Text("“\(example)”")
                                .font(.system(size: 11))
                                .foregroundStyle(PromptRoomTheme.textPrimary)
                                .lineLimit(1)
                            Spacer()
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(PromptRoomTheme.cardInnerBg, in: RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(PromptRoomTheme.hairline, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
            }

            HStack(spacing: 8) {
                Button(action: onOpenLayers) {
                    Label("Scene Layers", systemImage: "sidebar.left")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)

                Button(action: onOpenManualFilter) {
                    Label("+ Add Filter", systemImage: "slider.horizontal.3")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(PromptRoomTheme.cardBg, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(PromptRoomTheme.hairline, lineWidth: 1))
    }
}
