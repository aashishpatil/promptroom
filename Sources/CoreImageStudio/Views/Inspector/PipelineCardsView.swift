import SwiftUI
import PromptRoomCore

// MARK: - Prompt-to-Pipeline Node Card (Prompt Provenance + Split Latency + Expandable { } Trace)

struct PromptTurnCard: View {
    let turn: PromptTurn
    let isProcessing: Bool
    let activeOverlayMaskTarget: String?
    let inspectedCustomMask: CustomMaskRegion?
    let inspectedDepthMask: DepthRangeMask?
    let inspectedObjectMask: ObjectLayerMask?
    let onToggleTurn: (UUID) -> Void
    let onToggleGenerative: (UUID) -> Void
    let onToggleGenerativeMaskBlend: (UUID) -> Void
    let onInvertGenerativeMask: (UUID) -> Void
    let onUpdateGenerativeMaskFeather: (UUID, Double) -> Void
    let onToggleStep: (UUID) -> Void
    let onInvertStepMask: (UUID) -> Void
    let onInspectMaskTarget: (String) -> Void
    let onInspectCustomMask: (CustomMaskRegion) -> Void
    let onInspectDepthMask: (DepthRangeMask) -> Void
    let onInspectObjectMask: (ObjectLayerMask) -> Void
    let onUpdateStepDepthMask: (UUID, DepthRangeMask) -> Void
    let onDeleteTurn: (UUID) -> Void
    let onEditPrompt: (UUID) -> Void
    let onSaveTurnLook: (UUID) -> Void
    let onRetryWithAI: (UUID) -> Void
    let onCopyJSON: (UUID) -> Void
    let onCopySwift: (UUID) -> Void
    let onCopyBugReport: (UUID) -> Void
    let onUpdateParameter: (UUID, String, ScalarValue) -> Void
    let onResetParameter: (UUID, String, String) -> Void
    let onBeginInteractiveEdit: () -> Void
    let onEndInteractiveEdit: () -> Void

    @State private var isExpanded: Bool = true
    @State private var showTraceJSON: Bool = false

    private var turnCheckboxIcon: String {
        if turn.isAllEnabled { return "checkmark.square.fill" }
        if turn.isAnyEnabled { return "minus.square.fill" }
        return "square"
    }

    /// Strict 3-meaning semantic accent: Emerald (Local/Free), Violet (Cloud/Hybrid), Neutral Slate (Manual/Saved).
    private var executionBadgeColor: Color {
        switch turn.routeKind {
        case .filters: return PromptRoomTheme.emerald
        case .generative, .hybrid: return PromptRoomTheme.violet
        case .savedLook, .manual: return PromptRoomTheme.slateTagText
        }
    }

    private var checkboxColor: Color {
        switch turn.routeKind {
        case .generative, .hybrid: return PromptRoomTheme.violet
        default: return PromptRoomTheme.cobalt
        }
    }

    private var hasDistinctPresetTitle: Bool {
        turn.modelPrompt.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            != turn.userPrompt.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            // Node Header: Prompt Provenance + Collapse + Overflow Menu
            HStack(alignment: .top, spacing: 8) {
                if turn.hasAnyWork {
                    Button {
                        onToggleTurn(turn.id)
                    } label: {
                        Image(systemName: turnCheckboxIcon)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(turn.isAnyEnabled ? checkboxColor : PromptRoomTheme.textTertiary)
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 1)
                    .help(turn.isAnyEnabled ? "Disable all ops in this node" : "Enable all ops in this node")
                }

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Text(hasDistinctPresetTitle ? turn.userPrompt : "“\(turn.userPrompt)”")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(turn.isAnyEnabled || !turn.hasAnyWork ? PromptRoomTheme.textPrimary : PromptRoomTheme.textSecondary)
                            .lineLimit(2)

                        if turn.hasAnyWork && !turn.isAnyEnabled {
                            Text("OFF")
                                .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(PromptRoomTheme.controlBg, in: RoundedRectangle(cornerRadius: 4))
                                .foregroundStyle(PromptRoomTheme.textTertiary)
                        }
                    }

                    // Show triggering prompt underneath when invoked from a named preset
                    if hasDistinctPresetTitle {
                        Text("“\(turn.modelPrompt)”")
                            .font(.system(size: 10.5))
                            .foregroundStyle(PromptRoomTheme.textSecondary)
                            .lineLimit(2)
                    }
                }

                Spacer(minLength: 4)

                Button {
                    withAnimation(.easeInOut(duration: 0.14)) {
                        isExpanded.toggle()
                    }
                } label: {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(PromptRoomTheme.textSecondary)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(isExpanded ? "Collapse controls" : "Expand controls")

                Menu {
                    Button {
                        onEditPrompt(turn.id)
                    } label: {
                        Label("Edit & Re-run Prompt", systemImage: "pencil")
                    }

                    if turn.generativeEdit == nil && turn.routeKind == .filters {
                        Button {
                            onRetryWithAI(turn.id)
                        } label: {
                            Label("Retry with Gemini AI Edit", systemImage: "wand.and.stars")
                        }
                        .disabled(isProcessing)
                    }

                    if turn.isAnyEnabled {
                        Button {
                            onSaveTurnLook(turn.id)
                        } label: {
                            Label("Save Turn as Look…", systemImage: "bookmark")
                        }
                    }

                    Divider()

                    Button {
                        onCopyJSON(turn.id)
                    } label: {
                        Label("Copy Recipe JSON", systemImage: "curlybraces")
                    }

                    Button {
                        onCopySwift(turn.id)
                    } label: {
                        Label("Copy Swift Code", systemImage: "swift")
                    }

                    Button {
                        onCopyBugReport(turn.id)
                    } label: {
                        Label("Copy Diagnostics", systemImage: "doc.text.magnifyingglass")
                    }

                    Divider()

                    Button(role: .destructive) {
                        onDeleteTurn(turn.id)
                    } label: {
                        Label("Delete Turn", systemImage: "trash")
                    }
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 14))
                        .foregroundStyle(PromptRoomTheme.textSecondary)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Pipeline node actions")
            }

            // Observability Strip: Semantic Execution Pill + Honest Split Latency + { } Trace Button
            HStack(spacing: 6) {
                HStack(spacing: 5) {
                    Circle()
                        .fill(executionBadgeColor)
                        .frame(width: 6, height: 6)
                    Text(turn.shortExecutionBadge)
                        .font(.system(size: 9.5, weight: .bold, design: .monospaced))
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(executionBadgeColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 5))
                .foregroundStyle(executionBadgeColor)

                if let breakdown = turn.formattedLatencyBreakdown {
                    Text(breakdown)
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(PromptRoomTheme.textSecondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                }

                Spacer(minLength: 4)

                Button {
                    withAnimation(.easeInOut(duration: 0.14)) {
                        showTraceJSON.toggle()
                    }
                } label: {
                    Text(showTraceJSON ? "{ } Hide" : "{ } Trace")
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(
                            showTraceJSON ? PromptRoomTheme.cobalt.opacity(0.22) : PromptRoomTheme.cardInnerBg,
                            in: RoundedRectangle(cornerRadius: 5)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 5)
                                .stroke(showTraceJSON ? PromptRoomTheme.cobalt.opacity(0.55) : PromptRoomTheme.hairline, lineWidth: 1)
                        )
                        .foregroundStyle(showTraceJSON ? PromptRoomTheme.cobalt : PromptRoomTheme.textSecondary)
                }
                .buttonStyle(.plain)
                .help("Inspect compiled JSON trace, planned tasks, and Swift export")
            }

            // Inline Expandable { } Trace Drawer (JSON + Copy JSON / Copy Swift)
            if showTraceJSON {
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 6) {
                        Text("PIPELINE TRACE")
                            .font(.system(size: 9, weight: .bold, design: .monospaced))
                            .foregroundStyle(PromptRoomTheme.textTertiary)

                        Spacer()

                        Button {
                            onCopyJSON(turn.id)
                        } label: {
                            Label("JSON", systemImage: "doc.on.doc")
                                .font(.system(size: 9.5, weight: .medium))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)

                        Button {
                            onCopySwift(turn.id)
                        } label: {
                            Label("Swift", systemImage: "swift")
                                .font(.system(size: 9.5, weight: .medium))
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }

                    if !turn.plannedTasks.isEmpty {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("PLANNED TASKS")
                                .font(.system(size: 8.5, weight: .bold, design: .monospaced))
                                .foregroundStyle(PromptRoomTheme.textTertiary)
                            ForEach(Array(turn.plannedTasks.enumerated()), id: \.offset) { idx, task in
                                Text("\(idx + 1). \(task)")
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(PromptRoomTheme.textPrimary.opacity(0.9))
                            }
                        }
                    }

                    if let translated = turn.translatedIntent {
                        Text("Router: \(translated)")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(PromptRoomTheme.violet)
                    }

                    ScrollView(.horizontal, showsIndicators: true) {
                        Text(StudioViewModel.prettyPrintedJSON(for: turn))
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(PromptRoomTheme.slateTagText)
                            .textSelection(.enabled)
                    }
                    .frame(maxHeight: 140)
                }
                .padding(10)
                .background(PromptRoomTheme.cardInnerBg, in: RoundedRectangle(cornerRadius: 8))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(PromptRoomTheme.hairline, lineWidth: 1)
                )
            }

            if isExpanded {
                // Gemini Generative Edit Layer Card (independently toggleable + optional Masked Blend & Feather controls)
                if let gen = turn.generativeEdit {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(alignment: .top, spacing: 8) {
                            Button {
                                onToggleGenerative(turn.id)
                            } label: {
                                Image(systemName: gen.isEnabled ? "checkmark.square.fill" : "square")
                                    .font(.system(size: 14.5, weight: .semibold))
                                    .foregroundStyle(gen.isEnabled ? PromptRoomTheme.violet : PromptRoomTheme.textTertiary)
                            }
                            .buttonStyle(.plain)
                            .help(gen.isEnabled ? "Disable Gemini AI Edit layer" : "Enable Gemini AI Edit layer")

                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text("Gemini Generative Edit")
                                        .font(.system(size: 11.5, weight: .semibold))
                                        .foregroundStyle(gen.isEnabled ? PromptRoomTheme.violet : PromptRoomTheme.textSecondary)
                                    Spacer()
                                    if let cm = gen.customMask {
                                        let isHighlighted = (inspectedCustomMask == cm)
                                        Button {
                                            onInspectCustomMask(cm)
                                        } label: {
                                            HStack(spacing: 3.5) {
                                                Circle()
                                                    .fill(isHighlighted ? PromptRoomTheme.vermilion : PromptRoomTheme.violet)
                                                    .frame(width: 5, height: 5)
                                                Text("MASK: \(cm.badgeLabel)")
                                                    .font(.system(size: 9, weight: .semibold, design: .monospaced))
                                            }
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(
                                                isHighlighted ? PromptRoomTheme.vermilion.opacity(0.20) : PromptRoomTheme.violet.opacity(0.18),
                                                in: RoundedRectangle(cornerRadius: 4)
                                            )
                                            .overlay(
                                                RoundedRectangle(cornerRadius: 4)
                                                    .stroke(
                                                        isHighlighted ? PromptRoomTheme.vermilion.opacity(0.6) : PromptRoomTheme.violet.opacity(0.45),
                                                        lineWidth: 1
                                                    )
                                            )
                                            .foregroundStyle(isHighlighted ? PromptRoomTheme.vermilion : PromptRoomTheme.violet)
                                        }
                                        .buttonStyle(.plain)
                                        .help("Click to toggle rubylith mask overlay on canvas for this generative edit")
                                    }
                                    Text(gen.resolutionBadge)
                                        .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                                        .foregroundStyle(PromptRoomTheme.textSecondary)
                                }
                                Text(gen.modelName)
                                    .font(.system(size: 10, design: .monospaced))
                                    .foregroundStyle(PromptRoomTheme.textTertiary)
                                    .textSelection(.enabled)
                                Text(gen.editPrompt)
                                    .font(.system(size: 11))
                                    .foregroundStyle(PromptRoomTheme.textSecondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }

                        if let cm = gen.customMask {
                            HStack(spacing: 8) {
                                Button {
                                    onToggleGenerativeMaskBlend(turn.id)
                                } label: {
                                    HStack(spacing: 4) {
                                        Image(systemName: gen.enforceMaskBlend ? "checkmark.circle.fill" : "circle")
                                            .font(.system(size: 10, weight: .semibold))
                                        Text(gen.enforceMaskBlend ? "Mask Blend ON" : "Full Gemini Output")
                                            .font(.system(size: 10, weight: .semibold))
                                    }
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 3.5)
                                    .background(
                                        gen.enforceMaskBlend ? PromptRoomTheme.violet.opacity(0.20) : PromptRoomTheme.cardBg,
                                        in: RoundedRectangle(cornerRadius: 5)
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 5)
                                            .stroke(
                                                gen.enforceMaskBlend ? PromptRoomTheme.violet.opacity(0.55) : PromptRoomTheme.hairline,
                                                lineWidth: 1
                                            )
                                    )
                                    .foregroundStyle(gen.enforceMaskBlend ? PromptRoomTheme.violet : PromptRoomTheme.textSecondary)
                                }
                                .buttonStyle(.plain)
                                .disabled(!gen.isEnabled)
                                .help(gen.enforceMaskBlend
                                    ? "Preserving 100% original full-res pixels outside the mask (click to view full Gemini output)"
                                    : "Showing full unmasked Gemini output (click to re-enable masked pixel preservation)")

                                if gen.enforceMaskBlend {
                                    Button {
                                        onInvertGenerativeMask(turn.id)
                                    } label: {
                                        HStack(spacing: 3) {
                                            Image(systemName: "rectangle.lefthalf.inset.filled.arrow.left")
                                                .font(.system(size: 9, weight: .semibold))
                                            Text("Invert")
                                                .font(.system(size: 9.5, weight: .semibold))
                                        }
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 3.5)
                                        .background(
                                            cm.isInverted ? PromptRoomTheme.vermilion.opacity(0.20) : PromptRoomTheme.cardBg,
                                            in: RoundedRectangle(cornerRadius: 5)
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 5)
                                                .stroke(
                                                    cm.isInverted ? PromptRoomTheme.vermilion.opacity(0.55) : PromptRoomTheme.hairline,
                                                    lineWidth: 1
                                                )
                                        )
                                        .foregroundStyle(cm.isInverted ? PromptRoomTheme.vermilion : PromptRoomTheme.textSecondary)
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(!gen.isEnabled)
                                    .help("Flip generative blend mask between inside and outside")

                                    Text("Feather")
                                        .font(.system(size: 10, weight: .medium))
                                        .foregroundStyle(PromptRoomTheme.textSecondary)

                                    Slider(
                                        value: Binding(
                                            get: { cm.feather },
                                            set: { newVal in
                                                onUpdateGenerativeMaskFeather(turn.id, newVal)
                                            }
                                        ),
                                        in: 0.0...1.0,
                                        onEditingChanged: { editing in
                                            if editing {
                                                onBeginInteractiveEdit()
                                            } else {
                                                onEndInteractiveEdit()
                                            }
                                        }
                                    )
                                    .tint(PromptRoomTheme.violet)
                                    .controlSize(.mini)
                                    .disabled(!gen.isEnabled)

                                    Text("\(Int((cm.feather * 100).rounded()))%")
                                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                                        .foregroundStyle(PromptRoomTheme.textPrimary)
                                        .frame(width: 30, alignment: .trailing)
                                } else {
                                    Spacer()
                                }
                            }
                            .padding(.leading, 22)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 9)
                    .background(
                        RoundedRectangle(cornerRadius: 8)
                            .fill(gen.isEnabled ? PromptRoomTheme.violet.opacity(0.11) : PromptRoomTheme.cardInnerBg)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(gen.isEnabled ? PromptRoomTheme.violet.opacity(0.36) : PromptRoomTheme.hairline, lineWidth: 1)
                    )
                    .opacity(gen.isEnabled ? 1.0 : 0.6)
                }

                if let translated = turn.translatedIntent, !showTraceJSON {
                    HStack(alignment: .top, spacing: 5) {
                        Image(systemName: "sparkle.magnifyingglass")
                            .font(.system(size: 10))
                            .foregroundStyle(PromptRoomTheme.sparkleGold)
                        Text(translated)
                            .font(.system(size: 10.5))
                            .foregroundStyle(PromptRoomTheme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .background(PromptRoomTheme.cardInnerBg, in: RoundedRectangle(cornerRadius: 6))
                }

                if !turn.filterSteps.isEmpty {
                    VStack(spacing: 8) {
                        ForEach(turn.filterSteps) { step in
                            let isHighlighted: Bool = {
                                if let om = step.objectMask {
                                    return inspectedObjectMask == om
                                }
                                if let cm = step.customMask {
                                    return inspectedCustomMask == cm
                                }
                                if let dm = step.depthMask {
                                    return inspectedDepthMask == dm
                                }
                                return inspectedCustomMask == nil && inspectedDepthMask == nil && inspectedObjectMask == nil && activeOverlayMaskTarget == step.target
                            }()
                            FilterStepRow(
                                step: step,
                                isMaskHighlighted: isHighlighted,
                                onToggle: { onToggleStep(step.id) },
                                onInvertMask: { onInvertStepMask(step.id) },
                                onInspectMask: {
                                    if let om = step.objectMask {
                                        onInspectObjectMask(om)
                                    } else if let cm = step.customMask {
                                        onInspectCustomMask(cm)
                                    } else if let dm = step.depthMask {
                                        onInspectDepthMask(dm)
                                    } else {
                                        onInspectMaskTarget(step.target)
                                    }
                                },
                                onUpdateDepthMask: { newMask in
                                    onUpdateStepDepthMask(step.id, newMask)
                                },
                                onUpdateParameter: onUpdateParameter,
                                onResetParameter: onResetParameter,
                                onBeginInteractiveEdit: onBeginInteractiveEdit,
                                onEndInteractiveEdit: onEndInteractiveEdit
                            )
                        }
                    }
                }
            }
        }
        .padding(12)
        .background(PromptRoomTheme.cardBg, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .stroke(
                    turn.isAnyEnabled || !turn.hasAnyWork ? PromptRoomTheme.hairline : PromptRoomTheme.hairline.opacity(0.5),
                    lineWidth: 1
                )
        )
        .opacity(turn.isAnyEnabled || !turn.hasAnyWork ? 1.0 : 0.68)
    }
}

// MARK: - Consistent 2-Line Filter Step Row (High-Contrast Monospace Class + Interactive Mask Tag + 2-Line Sliders)

struct FilterStepRow: View {
    let step: FilterStep
    let isMaskHighlighted: Bool
    let onToggle: () -> Void
    let onInvertMask: () -> Void
    let onInspectMask: () -> Void
    let onUpdateDepthMask: (DepthRangeMask) -> Void
    let onUpdateParameter: (UUID, String, ScalarValue) -> Void
    let onResetParameter: (UUID, String, String) -> Void
    let onBeginInteractiveEdit: () -> Void
    let onEndInteractiveEdit: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            // Consistent 2-line filter header (Line 1: Friendly Name + Mask Tag, Line 2: Selectable Monospace Class)
            HStack(alignment: .top, spacing: 8) {
                Button(action: onToggle) {
                    Image(systemName: step.isEnabled ? "checkmark.square.fill" : "square")
                        .font(.system(size: 14.5, weight: .semibold))
                        .foregroundStyle(step.isEnabled ? PromptRoomTheme.cobalt : PromptRoomTheme.textTertiary)
                }
                .buttonStyle(.plain)
                .padding(.top, 1)

                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .center, spacing: 6) {
                        Text(StudioViewModel.friendlyName(forFilterNamed: step.filterName))
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(step.isEnabled ? PromptRoomTheme.textPrimary : PromptRoomTheme.textSecondary)
                            .lineLimit(1)

                        Spacer(minLength: 4)

                        if step.canInvertMask {
                            let badgeText = step.objectMask?.badgeLabel
                                ?? step.depthMask?.badgeLabel
                                ?? step.customMask?.badgeLabel
                                ?? PromptRoomTheme.maskDisplayLabel(for: step.target)
                            HStack(spacing: 4) {
                                Button(action: onInspectMask) {
                                    HStack(spacing: 3.5) {
                                        Circle()
                                            .fill(
                                                isMaskHighlighted
                                                    ? PromptRoomTheme.vermilion
                                                    : (step.isMaskInverted ? PromptRoomTheme.vermilion : (step.objectMask != nil ? PromptRoomTheme.emerald : (step.depthMask != nil ? PromptRoomTheme.violet : PromptRoomTheme.textTertiary)))
                                            )
                                            .frame(width: 5, height: 5)
                                        Text("MASK: \(badgeText)")
                                            .font(.system(size: 9, weight: .semibold, design: .monospaced))
                                    }
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2.5)
                                    .background(
                                        isMaskHighlighted
                                            ? PromptRoomTheme.vermilion.opacity(0.20)
                                            : PromptRoomTheme.slateTagBg,
                                        in: RoundedRectangle(cornerRadius: 4)
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 4)
                                            .stroke(
                                                isMaskHighlighted ? PromptRoomTheme.vermilion.opacity(0.6) : PromptRoomTheme.hairline,
                                                lineWidth: 1
                                            )
                                    )
                                    .foregroundStyle(
                                        isMaskHighlighted ? PromptRoomTheme.vermilion : PromptRoomTheme.slateTagText
                                    )
                                }
                                .buttonStyle(.plain)
                                .help("Click to toggle rubylith mask overlay on canvas for \(badgeText.lowercased())")

                                Button(action: onInvertMask) {
                                    Image(systemName: "rectangle.lefthalf.inset.filled.arrow.left")
                                        .font(.system(size: 9, weight: .semibold))
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 2.5)
                                        .background(
                                            step.isMaskInverted ? PromptRoomTheme.vermilion.opacity(0.20) : PromptRoomTheme.cardBg,
                                            in: RoundedRectangle(cornerRadius: 4)
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 4)
                                                .stroke(
                                                    step.isMaskInverted ? PromptRoomTheme.vermilion.opacity(0.55) : PromptRoomTheme.hairline,
                                                    lineWidth: 1
                                                )
                                        )
                                        .foregroundStyle(
                                            step.isMaskInverted ? PromptRoomTheme.vermilion : PromptRoomTheme.textSecondary
                                        )
                                }
                                .buttonStyle(.plain)
                                .help(step.isMaskInverted
                                    ? "Inverted (acting outside mask) — click to flip back inside"
                                    : "Invert mask to apply this filter outside \(badgeText.lowercased())")
                            }
                        }
                    }

                    Text(step.filterName)
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(PromptRoomTheme.slateTagText.opacity(0.78))
                        .textSelection(.enabled)
                        .lineLimit(1)
                }
            }

            if let dm = step.depthMask {
                HStack(spacing: 6) {
                    Text("Z")
                        .font(.system(size: 9, weight: .bold, design: .monospaced))
                        .foregroundStyle(PromptRoomTheme.violet)
                    Slider(
                        value: Binding(
                            get: { dm.minDepth },
                            set: { lo in
                                var next = dm
                                next.minDepth = min(lo, max(0.0, dm.maxDepth - 0.04))
                                onUpdateDepthMask(next)
                            }
                        ),
                        in: 0.0...0.95,
                        onEditingChanged: { editing in
                            if editing {
                                onBeginInteractiveEdit()
                            } else {
                                onEndInteractiveEdit()
                            }
                        }
                    )
                    .tint(PromptRoomTheme.violet)
                    .controlSize(.mini)

                    Slider(
                        value: Binding(
                            get: { dm.maxDepth },
                            set: { hi in
                                var next = dm
                                next.maxDepth = max(hi, min(1.0, dm.minDepth + 0.04))
                                onUpdateDepthMask(next)
                            }
                        ),
                        in: 0.05...1.0,
                        onEditingChanged: { editing in
                            if editing {
                                onBeginInteractiveEdit()
                            } else {
                                onEndInteractiveEdit()
                            }
                        }
                    )
                    .tint(PromptRoomTheme.violet)
                    .controlSize(.mini)

                    Text("\(Int((dm.minDepth * 100).rounded()))–\(Int((dm.maxDepth * 100).rounded()))%")
                        .font(.system(size: 9.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(PromptRoomTheme.textSecondary)
                        .frame(width: 48, alignment: .trailing)
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .background(PromptRoomTheme.violet.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
            }

            if !step.parameters.isEmpty {
                VStack(spacing: 8) {
                    ForEach(step.parameters.keys.sorted(), id: \.self) { key in
                        if let val = step.parameters[key] {
                            ParameterControlRow(
                                stepId: step.id,
                                filterName: step.filterName,
                                parameterKey: key,
                                value: val,
                                isEnabled: step.isEnabled,
                                onUpdate: onUpdateParameter,
                                onReset: { onResetParameter(step.id, step.filterName, key) },
                                onBeginInteractiveEdit: onBeginInteractiveEdit,
                                onEndInteractiveEdit: onEndInteractiveEdit
                            )
                        }
                    }
                }
                .padding(.leading, 22)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(PromptRoomTheme.cardInnerBg)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(step.isEnabled ? PromptRoomTheme.hairline : PromptRoomTheme.hairline.opacity(0.45), lineWidth: 1)
        )
        .opacity(step.isEnabled ? 1.0 : 0.58)
    }
}

// MARK: - True 2-Line Parameter Control Row (Zero Label Truncation + Full-Width Precision Slider)

struct ParameterControlRow: View {
    let stepId: UUID
    let filterName: String
    let parameterKey: String
    let value: ScalarValue
    let isEnabled: Bool
    let onUpdate: (UUID, String, ScalarValue) -> Void
    let onReset: () -> Void
    let onBeginInteractiveEdit: () -> Void
    let onEndInteractiveEdit: () -> Void
    private let info: CoreImageProcessor.ParameterInfo

    @State private var localDouble: Double = 0.0
    @State private var textInput: String = ""

    init(
        stepId: UUID,
        filterName: String,
        parameterKey: String,
        value: ScalarValue,
        isEnabled: Bool,
        onUpdate: @escaping (UUID, String, ScalarValue) -> Void,
        onReset: @escaping () -> Void,
        onBeginInteractiveEdit: @escaping () -> Void,
        onEndInteractiveEdit: @escaping () -> Void
    ) {
        self.stepId = stepId
        self.filterName = filterName
        self.parameterKey = parameterKey
        self.value = value
        self.isEnabled = isEnabled
        self.onUpdate = onUpdate
        self.onReset = onReset
        self.onBeginInteractiveEdit = onBeginInteractiveEdit
        self.onEndInteractiveEdit = onEndInteractiveEdit
        self.info = CoreImageProcessor.shared.parameterInfo(forFilterNamed: filterName, parameterKey: parameterKey)
    }

    var body: some View {
        Group {
            switch value {
            case .number(let d):
                VStack(alignment: .leading, spacing: 4) {
                    // Line 1: Full-width human-readable label on left + tabular SF Mono numeric field on right
                    HStack(spacing: 8) {
                        Text(info.displayName)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(PromptRoomTheme.textPrimary.opacity(0.86))
                            .lineLimit(1)
                            .onTapGesture(count: 2) {
                                if isEnabled { onReset() }
                            }
                            .help("Double-click to reset \(info.displayName) to default (\(String(format: "%.2f", info.defaultValue)))")

                        Spacer(minLength: 6)

                        TextField("", text: $textInput)
                            .font(.system(size: 11, weight: .medium, design: .monospaced))
                            .foregroundStyle(PromptRoomTheme.textPrimary)
                            .frame(width: 60)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(PromptRoomTheme.cardBg, in: RoundedRectangle(cornerRadius: 4))
                            .overlay(RoundedRectangle(cornerRadius: 4).stroke(PromptRoomTheme.hairline, lineWidth: 1))
                            .textFieldStyle(.plain)
                            .multilineTextAlignment(.trailing)
                            .disabled(!isEnabled)
                            .onSubmit {
                                commitTextChange()
                            }
                    }

                    // Line 2: Full-width Cobalt-tinted slider underneath for 2x precision
                    Slider(
                        value: Binding(
                            get: { localDouble },
                            set: { newVal in
                                localDouble = newVal
                                textInput = formatNumeric(newVal)
                                let tol = max((info.sliderMax - info.sliderMin) * 0.0005, 1e-5)
                                if abs(newVal - d) > tol {
                                    onUpdate(stepId, parameterKey, .number(newVal))
                                }
                            }
                        ),
                        in: info.sliderMin...info.sliderMax,
                        onEditingChanged: { editing in
                            if editing {
                                onBeginInteractiveEdit()
                            } else {
                                onEndInteractiveEdit()
                            }
                        }
                    )
                    .tint(PromptRoomTheme.cobalt)
                    .controlSize(.mini)
                    .disabled(!isEnabled)
                }
                .onAppear {
                    localDouble = d
                    textInput = formatNumeric(d)
                }
                .onChange(of: d) { _, newD in
                    if abs(newD - localDouble) > 1e-4 {
                        localDouble = newD
                        textInput = formatNumeric(newD)
                    }
                }

            case .boolean(let b):
                HStack {
                    Text(info.displayName)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(PromptRoomTheme.textPrimary.opacity(0.86))
                    Spacer()
                    Toggle("", isOn: Binding(
                        get: { b },
                        set: { newB in
                            if newB != b {
                                onBeginInteractiveEdit()
                                onUpdate(stepId, parameterKey, .boolean(newB))
                                onEndInteractiveEdit()
                            }
                        }
                    ))
                    .tint(PromptRoomTheme.cobalt)
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .disabled(!isEnabled)
                }

            case .string(let s):
                HStack(spacing: 8) {
                    Text(info.displayName)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(PromptRoomTheme.textPrimary.opacity(0.86))
                        .lineLimit(1)

                    Spacer(minLength: 8)

                    if let options = info.stringOptions, !options.isEmpty {
                        Picker("", selection: Binding(
                            get: { options.contains(s) ? s : options[0] },
                            set: { newStr in
                                if newStr != s {
                                    onBeginInteractiveEdit()
                                    onUpdate(stepId, parameterKey, .string(newStr))
                                    onEndInteractiveEdit()
                                }
                            }
                        )) {
                            ForEach(options, id: \.self) { opt in
                                Text(opt).tag(opt)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .controlSize(.small)
                        .disabled(!isEnabled)
                    } else {
                        Text(s)
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(PromptRoomTheme.textPrimary)
                    }
                }
            }
        }
    }

    private func formatNumeric(_ val: Double) -> String {
        if abs(val) >= 100.0 {
            return String(format: "%.1f", val)
        }
        return String(format: "%.2f", val)
    }

    private func commitTextChange() {
        guard let parsed = Double(textInput) else {
            textInput = formatNumeric(localDouble)
            return
        }

        if case .number(let currentD) = value {
            if abs(parsed - currentD) > 1e-4 {
                localDouble = parsed
                onBeginInteractiveEdit()
                onUpdate(stepId, parameterKey, .number(parsed))
                onEndInteractiveEdit()
            }
        }
    }
}
