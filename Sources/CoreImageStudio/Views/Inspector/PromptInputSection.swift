import SwiftUI
import PromptRoomCore

// MARK: - Streamlined Prompt Composer (Single Clean Footer Row, Zero Presets Bloat, Zero Fake Route Predictor)

struct PromptInputSection: View {
    @Binding var promptText: String
    @Binding var useVision: Bool
    @Binding var routingMode: EditRoutingMode
    let modelState: ModelLoadState
    let focusRequestID: Int
    let pendingCloudEdit: PendingCloudEdit?
    let activeCustomMask: CustomMaskRegion?
    let activeDepthMask: DepthRangeMask?
    let activeObjectMask: ObjectLayerMask?
    let activeScopeTarget: String?
    let hasGeminiKey: Bool
    let isProcessing: Bool
    let onSubmit: () -> Void
    let onApproveCloudEdit: () -> Void
    let onFallbackCloudToFilters: () -> Void
    let onCancelCloudEdit: () -> Void
    let onEditCustomMask: () -> Void
    let onClearCustomMask: () -> Void
    let onEditDepthMask: () -> Void
    let onClearDepthMask: () -> Void
    let onEditObjectMask: () -> Void
    let onClearObjectMask: () -> Void
    let onClearScopeTarget: () -> Void
    let onToggleInvertActiveMask: () -> Void
    let onOpenManualFilterPicker: () -> Void
    let onOpenGeminiSettings: () -> Void

    @State private var textFieldResetID: Int = 0
    @FocusState private var isPromptFocused: Bool

    private var isBlockedByLocalSetup: Bool {
        !modelState.isReady && routingMode != .aiEdit
    }

    private var canSubmit: Bool {
        !promptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isProcessing && !isBlockedByLocalSetup
    }

    private func submitPrompt() {
        guard canSubmit else { return }
        onSubmit()
        isPromptFocused = false
        promptText = ""
        textFieldResetID &+= 1
        DispatchQueue.main.async {
            promptText = ""
        }
    }

    private var composerAccent: Color {
        if routingMode == .aiEdit { return PromptRoomTheme.violet }
        if useVision { return PromptRoomTheme.sparkleGold }
        return PromptRoomTheme.cobalt
    }

    private var composerPlaceholder: String {
        if isBlockedByLocalSetup {
            switch modelState {
            case .downloading(let p):
                return "Gemma 4 downloading (\(p.percentInt)%) — switch route to Gemini or use CIFilter…"
            case .loading:
                return "Loading Gemma 4 on Metal — switch route to Gemini or use CIFilter…"
            case .paused:
                return "Local AI paused — resume download above, or switch route to Gemini…"
            case .failed:
                return "Local AI offline — retry above, or switch route to Gemini…"
            case .idle, .ready:
                break
            }
        }
        switch routingMode {
        case .aiEdit:
            if let cm = activeCustomMask, cm.isValid {
                return "Describe a Gemini AI edit inside this \(cm.badgeLabel.lowercased()) mask (⌘K)…"
            }
            return "Describe a Gemini AI edit (⌘K)…"
        case .filtersOnly:
            if let cm = activeCustomMask, cm.isValid {
                return "Describe an edit for this \(cm.badgeLabel.lowercased()) mask (⌘K)…"
            }
            if let om = activeObjectMask, om.isValid {
                return "Describe a local filter edit for \(om.displayLabel) (⌘K)…"
            }
            if let dm = activeDepthMask, dm.isValid {
                return "Describe a local filter edit for \(dm.shortPresetLabel.lowercased()) (⌘K)…"
            }
            if let scope = activeScopeTarget {
                return "Describe a local filter edit for \(PromptRoomTheme.maskDisplayLabel(for: scope).lowercased()) (⌘K)…"
            }
            return "Describe a local Metal filter edit (⌘K)…"
        case .auto:
            if let cm = activeCustomMask, cm.isValid {
                return "Describe a local or AI edit for this \(cm.badgeLabel.lowercased()) mask (⌘K)…"
            }
            if let om = activeObjectMask, om.isValid {
                return "Describe a local filter edit for \(om.displayLabel) (⌘K)…"
            }
            if let dm = activeDepthMask, dm.isValid {
                return "Describe a local edit for \(dm.shortPresetLabel.lowercased()) (⌘K)…"
            }
            if let scope = activeScopeTarget {
                return "Describe an edit for \(PromptRoomTheme.maskDisplayLabel(for: scope).lowercased()) (⌘K)…"
            }
            return useVision
                ? "Describe an edit with Vision inspection (⌘K)…"
                : "Describe an edit (⌘K)…"
        }
    }

    private var routeMenuLabel: String {
        switch routingMode {
        case .auto: return "Auto"
        case .filtersOnly: return "Local"
        case .aiEdit: return "Gemini"
        }
    }

    private var routeMenuIcon: String {
        switch routingMode {
        case .auto: return "arrow.triangle.branch"
        case .filtersOnly: return "cpu"
        case .aiEdit: return "wand.and.stars"
        }
    }

    private var routeMenuTint: Color {
        switch routingMode {
        case .auto: return PromptRoomTheme.textPrimary
        case .filtersOnly: return PromptRoomTheme.emerald
        case .aiEdit: return PromptRoomTheme.violet
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Cloud Confirmation Banner (when Auto routes to Gemini and confirm-before-cloud is ON)
            if let pending = pendingCloudEdit {
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 6) {
                        Image(systemName: "wand.and.stars")
                            .font(.caption)
                            .foregroundStyle(PromptRoomTheme.violet)
                        Text(pending.isHybrid ? "Route to Gemini AI + \(pending.followUpFilterSteps.count) Local Filter(s)" : "Route to Gemini Nano Banana AI")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(PromptRoomTheme.violet)
                        if let cm = pending.customMask, cm.isValid {
                            Text("MASK: \(cm.badgeLabel)")
                                .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(PromptRoomTheme.violet.opacity(0.22), in: RoundedRectangle(cornerRadius: 4))
                                .foregroundStyle(PromptRoomTheme.violet)
                        }
                        Spacer()
                    }
                    Text(pending.generativePrompt)
                        .font(.caption2)
                        .foregroundStyle(PromptRoomTheme.textSecondary)
                        .lineLimit(2)

                    HStack(spacing: 6) {
                        Button("Send to Gemini", action: onApproveCloudEdit)
                            .buttonStyle(.borderedProminent)
                            .tint(PromptRoomTheme.violet)
                            .controlSize(.small)

                        Button("Local Only", action: onFallbackCloudToFilters)
                            .buttonStyle(.bordered)
                            .controlSize(.small)

                        Button("Cancel", action: onCancelCloudEdit)
                            .buttonStyle(.plain)
                            .font(.caption)
                            .foregroundStyle(PromptRoomTheme.textSecondary)

                        Spacer()
                    }
                }
                .padding(10)
                .background(PromptRoomTheme.violet.opacity(0.11), in: RoundedRectangle(cornerRadius: 10))
                .overlay(
                    RoundedRectangle(cornerRadius: 10)
                        .stroke(PromptRoomTheme.violet.opacity(0.36), lineWidth: 1)
                )
            }

            // Streamlined Dark Studio Composer Box
            VStack(spacing: 0) {
                if let cm = activeCustomMask, cm.isValid {
                    let scopeTint: Color = cm.isInverted
                        ? PromptRoomTheme.vermilion
                        : (routingMode == .aiEdit ? PromptRoomTheme.violet : PromptRoomTheme.cobalt)
                    HStack(spacing: 6) {
                        Image(systemName: cm.shape.systemImage)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(scopeTint)
                        Text(routingMode == .aiEdit
                             ? "AI Inpaint: \(cm.badgeLabel.capitalized) Mask"
                             : "Scoped to \(cm.badgeLabel.capitalized) Mask")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(PromptRoomTheme.textPrimary)
                        Text("· Feather \(Int((cm.feather * 100).rounded()))%")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(PromptRoomTheme.textSecondary)
                        Spacer()
                        scopeInvertPill(isInverted: cm.isInverted)
                        Button("Edit", action: onEditCustomMask)
                            .buttonStyle(.plain)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(scopeTint)
                        Button(action: onClearCustomMask) {
                            Image(systemName: "xmark")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(PromptRoomTheme.textSecondary)
                                .padding(3)
                        }
                        .buttonStyle(.plain)
                        .help("Clear drawn mask region")
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(scopeTint.opacity(0.12))

                    Rectangle()
                        .fill(PromptRoomTheme.hairline)
                        .frame(height: 1)
                } else if let om = activeObjectMask, om.isValid {
                    let objTint: Color = om.isInverted ? PromptRoomTheme.vermilion : PromptRoomTheme.emerald
                    HStack(spacing: 6) {
                        Circle()
                            .fill(PromptRoomTheme.color(fromHex: om.hexColor))
                            .frame(width: 8, height: 8)
                        Text("Scoped to Object: \(om.displayLabel)")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(PromptRoomTheme.textPrimary)
                        Spacer()
                        scopeInvertPill(isInverted: om.isInverted)
                        Button("Switch", action: onEditObjectMask)
                            .buttonStyle(.plain)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(objTint)
                        Button(action: onClearObjectMask) {
                            Image(systemName: "xmark")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(PromptRoomTheme.textSecondary)
                                .padding(3)
                        }
                        .buttonStyle(.plain)
                        .help("Clear active object mask")
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(objTint.opacity(0.12))

                    Rectangle()
                        .fill(PromptRoomTheme.hairline)
                        .frame(height: 1)
                } else if let dm = activeDepthMask, dm.isValid {
                    let depthTint: Color = dm.isInverted ? PromptRoomTheme.vermilion : PromptRoomTheme.violet
                    HStack(spacing: 6) {
                        Image(systemName: "square.3.layers.3d")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(depthTint)
                        Text("Scoped to \(dm.shortPresetLabel)")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(PromptRoomTheme.textPrimary)
                        Text("· \(Int((dm.minDepth * 100).rounded()))–\(Int((dm.maxDepth * 100).rounded()))%")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(PromptRoomTheme.textSecondary)
                        Spacer()
                        scopeInvertPill(isInverted: dm.isInverted)
                        Button("Adjust", action: onEditDepthMask)
                            .buttonStyle(.plain)
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(depthTint)
                        Button(action: onClearDepthMask) {
                            Image(systemName: "xmark")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(PromptRoomTheme.textSecondary)
                                .padding(3)
                        }
                        .buttonStyle(.plain)
                        .help("Clear active depth band")
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(depthTint.opacity(0.12))

                    Rectangle()
                        .fill(PromptRoomTheme.hairline)
                        .frame(height: 1)
                } else if let scope = activeScopeTarget {
                    let isInvertedScope = scope.hasPrefix("!")
                    let scopeTint: Color = isInvertedScope ? PromptRoomTheme.vermilion : PromptRoomTheme.cobalt
                    HStack(spacing: 6) {
                        Image(systemName: "square.stack.3d.up")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(scopeTint)
                        Text("Scoped to \(PromptRoomTheme.maskDisplayLabel(for: scope).capitalized) Layer")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(PromptRoomTheme.textPrimary)
                        Spacer()
                        scopeInvertPill(isInverted: isInvertedScope)
                        Button(action: onClearScopeTarget) {
                            Image(systemName: "xmark")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(PromptRoomTheme.textSecondary)
                                .padding(3)
                        }
                        .buttonStyle(.plain)
                        .help("Return to Full Image scope")
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(scopeTint.opacity(0.12))

                    Rectangle()
                        .fill(PromptRoomTheme.hairline)
                        .frame(height: 1)
                }

                TextField(
                    composerPlaceholder,
                    text: $promptText,
                    axis: .vertical
                )
                .id(textFieldResetID)
                .font(.system(size: 13))
                .foregroundStyle(PromptRoomTheme.textPrimary)
                .lineLimit(2...5)
                .textFieldStyle(.plain)
                .focused($isPromptFocused)
                .disabled(isProcessing)
                .onSubmit {
                    submitPrompt()
                }
                .padding(.horizontal, 12)
                .padding(.top, 11)
                .padding(.bottom, 10)

                Rectangle()
                    .fill(PromptRoomTheme.hairline)
                    .frame(height: 1)

                // Single Clean Composer Footer Row
                HStack(spacing: 6) {
                    // Route Mode Dropdown (Auto | Local Only | Gemini AI)
                    Menu {
                        Button {
                            routingMode = .auto
                        } label: {
                            Label("Auto — Local Metal + Gemini AI", systemImage: routingMode == .auto ? "checkmark" : "arrow.triangle.branch")
                        }
                        Button {
                            routingMode = .filtersOnly
                        } label: {
                            Label("Local Only — Gemma 4 Metal", systemImage: routingMode == .filtersOnly ? "checkmark" : "cpu")
                        }
                        Button {
                            routingMode = .aiEdit
                        } label: {
                            Label("Gemini AI — Generative Edit", systemImage: routingMode == .aiEdit ? "checkmark" : "wand.and.stars")
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: routeMenuIcon)
                                .font(.system(size: 10, weight: .semibold))
                            Text(routeMenuLabel)
                                .font(.system(size: 11, weight: .semibold))
                            Image(systemName: "chevron.down")
                                .font(.system(size: 8.5, weight: .bold))
                                .foregroundStyle(PromptRoomTheme.textTertiary)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(PromptRoomTheme.controlBg, in: RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(PromptRoomTheme.hairline, lineWidth: 1))
                        .foregroundStyle(routeMenuTint)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .disabled(isProcessing)
                    .help(routingMode.helpText)

                    // Vision Toggle Pill (sparkle.magnifyingglass + "Vision")
                    Button {
                        useVision.toggle()
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "sparkle.magnifyingglass")
                                .font(.system(size: 10.5, weight: .semibold))
                            Text("Vision")
                                .font(.system(size: 11, weight: useVision ? .semibold : .medium))
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(
                            useVision ? PromptRoomTheme.sparkleGold.opacity(0.16) : PromptRoomTheme.controlBg,
                            in: RoundedRectangle(cornerRadius: 6)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(useVision ? PromptRoomTheme.sparkleGold.opacity(0.55) : PromptRoomTheme.hairline, lineWidth: 1)
                        )
                        .foregroundStyle(useVision ? PromptRoomTheme.sparkleGold : PromptRoomTheme.textSecondary)
                    }
                    .buttonStyle(.plain)
                    .disabled(isProcessing || routingMode == .aiEdit)
                    .help(useVision
                        ? "Vision is ON — Gemma 4 inspects photo pixels before planning (click to turn off)"
                        : "Vision is OFF — click to let Gemma 4 inspect photo pixels before planning (subject/face masks still work when off)")

                    // Manual CIFilter Catalog Trigger
                    Button(action: onOpenManualFilterPicker) {
                        HStack(spacing: 3.5) {
                            Image(systemName: "plus.circle")
                                .font(.system(size: 10, weight: .semibold))
                            Text("CIFilter")
                                .font(.system(size: 11, weight: .medium))
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 5)
                        .background(PromptRoomTheme.controlBg, in: RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(PromptRoomTheme.hairline, lineWidth: 1))
                        .foregroundStyle(PromptRoomTheme.textSecondary)
                    }
                    .buttonStyle(.plain)
                    .disabled(isProcessing)
                    .help("Manually pick and add any Core Image or Metal Pro filter")

                    if routingMode == .aiEdit && !hasGeminiKey {
                        Button(action: onOpenGeminiSettings) {
                            Text("Key…")
                                .font(.system(size: 10.5, weight: .semibold))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 5)
                                .background(PromptRoomTheme.sparkleGold.opacity(0.18), in: RoundedRectangle(cornerRadius: 6))
                                .foregroundStyle(PromptRoomTheme.sparkleGold)
                        }
                        .buttonStyle(.plain)
                    }

                    Spacer(minLength: 4)

                    // High-Contrast Icon-Cobalt Apply CTA
                    Button(action: submitPrompt) {
                        HStack(spacing: 4) {
                            if isProcessing {
                                ProgressView()
                                    .controlSize(.mini)
                                    .tint(.white)
                            } else {
                                Text(routingMode == .aiEdit ? "Edit" : "Apply")
                                    .font(.system(size: 12, weight: .semibold))
                                Image(systemName: "return")
                                    .font(.system(size: 10, weight: .bold))
                            }
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(
                            canSubmit ? composerAccent : PromptRoomTheme.controlBg,
                            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                        )
                        .foregroundStyle(canSubmit ? Color.white : PromptRoomTheme.textTertiary)
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSubmit)
                    .help("Apply prompt (Return · ⌥Return for newline)")
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 8)
                .background(PromptRoomTheme.cardInnerBg)
            }
            .background(PromptRoomTheme.cardBg)
            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .stroke(
                        isPromptFocused ? composerAccent.opacity(0.85) : PromptRoomTheme.strongBorder,
                        lineWidth: isPromptFocused ? 1.5 : 1
                    )
            )
        }
        .onChange(of: focusRequestID) { _, _ in
            isPromptFocused = true
        }
    }

    private func scopeInvertPill(isInverted: Bool) -> some View {
        Button(action: onToggleInvertActiveMask) {
            HStack(spacing: 3) {
                Image(systemName: "rectangle.lefthalf.inset.filled.arrow.left")
                    .font(.system(size: 9, weight: .semibold))
                Text(isInverted ? "Outside" : "Invert")
                    .font(.system(size: 9.5, weight: .semibold))
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 2.5)
            .background(
                isInverted ? PromptRoomTheme.vermilion.opacity(0.22) : PromptRoomTheme.controlBg,
                in: Capsule()
            )
            .overlay(
                Capsule().stroke(
                    isInverted ? PromptRoomTheme.vermilion.opacity(0.55) : PromptRoomTheme.hairline,
                    lineWidth: 1
                )
            )
            .foregroundStyle(isInverted ? PromptRoomTheme.vermilion : PromptRoomTheme.textSecondary)
        }
        .buttonStyle(.plain)
        .help(isInverted
            ? "Editing everything outside this mask — click to switch back inside"
            : "Invert mask to edit everything outside this selection")
    }
}
