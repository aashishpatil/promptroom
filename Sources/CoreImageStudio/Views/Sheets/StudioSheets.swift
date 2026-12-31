import SwiftUI
import PromptRoomCore

// MARK: - Pro Multi-Format Export Sheet (JPEG / HEIC / PNG + Quality + Copy Image)

struct ExportImageSheet: View {
    let viewModel: StudioViewModel
    @Environment(\.dismiss) private var dismiss

    @State private var format: ImageExportFormat = .jpeg
    @State private var quality: Double = 0.90
    @State private var renderedCGImage: CGImage?
    @State private var encodedData: Data?
    @State private var estimatedBytes: Int?
    @State private var encodeTask: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Export Photograph", systemImage: "square.and.arrow.up")
                    .font(.headline)
                Spacer()
                Button("Close") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }

            Divider()

            HStack {
                Text("Source")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Spacer()
                Text("\(viewModel.selectedImageName) · \(viewModel.imagePixelDimensions)")
                    .font(.caption)
                    .foregroundStyle(.primary)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Format")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)

                Picker("Format", selection: $format) {
                    ForEach(ImageExportFormat.allCases) { f in
                        Text(f.rawValue).tag(f)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            if format.supportsQuality {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Compression Quality")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text("\(Int((quality * 100).rounded()))%")
                            .font(.system(.caption, design: .monospaced))
                    }
                    Slider(value: $quality, in: 0.5...1.0, step: 0.02)
                }
            }

            HStack {
                Text("Estimated File Size")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                if let estimatedBytes {
                    Text(ByteCountFormatter.string(fromByteCount: Int64(estimatedBytes), countStyle: .file))
                        .font(.system(.caption, design: .monospaced).weight(.semibold))
                } else {
                    Text("Calculating…")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(9)
            .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))

            HStack(spacing: 8) {
                Button {
                    viewModel.copyCurrentImageToClipboard()
                    dismiss()
                } label: {
                    Label("Copy Image", systemImage: "doc.on.doc")
                }
                .buttonStyle(.bordered)

                Button {
                    viewModel.saveToPhotosLibrary()
                    dismiss()
                } label: {
                    Label("Photos", systemImage: "photo.badge.arrow.down")
                }
                .buttonStyle(.bordered)

                Spacer()

                Button {
                    viewModel.exportPreencodedData(encodedData, format: format, quality: quality)
                    dismiss()
                } label: {
                    Label("Export \(format.rawValue)…", systemImage: "arrow.down.doc")
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 440)
        .onAppear {
            renderedCGImage = viewModel.renderCurrentFullResCGImage()
            scheduleAsyncEncode(debounceMs: 0)
        }
        .onChange(of: format) { _, _ in scheduleAsyncEncode(debounceMs: 100) }
        .onChange(of: quality) { _, _ in scheduleAsyncEncode(debounceMs: 100) }
        .onDisappear { encodeTask?.cancel() }
    }

    private func scheduleAsyncEncode(debounceMs: Int) {
        encodeTask?.cancel()
        encodedData = nil
        estimatedBytes = nil
        guard let cgImg = renderedCGImage else { return }
        let targetFormat = format
        let targetQuality = quality

        encodeTask = Task {
            if debounceMs > 0 {
                try? await Task.sleep(for: .milliseconds(debounceMs))
                guard !Task.isCancelled else { return }
            }
            let data = await Task.detached(priority: .userInitiated) {
                StudioViewModel.encodeCGImage(cgImg, format: targetFormat, quality: targetQuality)
            }.value
            guard !Task.isCancelled else { return }
            encodedData = data
            estimatedBytes = data?.count
        }
    }
}

// MARK: - AI Generate Base Image Sheet

struct GenerateImageSheet: View {
    let hasGeminiKey: Bool
    let effectiveModelName: String
    let onGenerate: (String, String?) -> Void
    let onOpenGeminiSettings: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var prompt: String = ""
    @State private var aspectRatio: String = "Auto"
    @FocusState private var isPromptFocused: Bool

    private static let aspectOptions = ["Auto", "16:9", "4:3", "3:2", "1:1", "3:4", "9:16"]
    private static let starterIdeas: [(title: String, prompt: String)] = [
        ("Mountain Lake", "A crisp, realistic photograph of a calm alpine mountain lake reflecting dramatic golden hour clouds and pine trees, shot on 35mm lens"),
        ("Rainy Tokyo", "A cinematic street photograph of a rain-slicked Tokyo alleyway at dusk with warm lantern light and subtle neon reflections on wet pavement"),
        ("Window Portrait", "A natural editorial portrait of a smiling woman in a knitted sweater standing beside a sunlit cafe window with soft natural light"),
        ("Autumn Park Dog", "A joyful golden retriever sitting on an autumn park trail surrounded by golden leaves in soft afternoon sunlight, shallow depth of field")
    ]

    private var canGenerate: Bool {
        !prompt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && hasGeminiKey
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Start with an AI Generated Image", systemImage: "wand.and.stars")
                    .font(.headline)
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }

            Text("Generate a fresh base photograph with Gemini (\(effectiveModelName)), then grade, mask, or refine it non-destructively with Core Image filters and presets.")
                .font(.caption)
                .foregroundStyle(.secondary)

            if !hasGeminiKey {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Image(systemName: "key.fill")
                            .foregroundStyle(PromptRoomTheme.sparkleGold)
                        Text("No Gemini API key configured yet.")
                            .font(.caption.weight(.medium))
                        Spacer()
                        Button("Add Gemini Key…", action: onOpenGeminiSettings)
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                    }
                    HStack(spacing: 4) {
                        Text("Get your own key from Google AI Studio:")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                        Link("aistudio.google.com/welcome ↗", destination: URL(string: "https://aistudio.google.com/welcome")!)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(PromptRoomTheme.cobalt)
                    }
                }
                .padding(10)
                .background(PromptRoomTheme.sparkleGold.opacity(0.11), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(PromptRoomTheme.sparkleGold.opacity(0.32), lineWidth: 1))
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Image Description")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)

                TextField(
                    "Describe the photograph or scene you want Gemini to generate…",
                    text: $prompt,
                    axis: .vertical
                )
                .lineLimit(3...6)
                .textFieldStyle(.roundedBorder)
                .focused($isPromptFocused)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Quick Starter Ideas")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)

                HStack(spacing: 6) {
                    ForEach(Self.starterIdeas, id: \.title) { idea in
                        Button(idea.title) {
                            prompt = idea.prompt
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                    }
                }
            }

            HStack(spacing: 10) {
                Text("Aspect Ratio:")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)

                Picker("Aspect Ratio", selection: $aspectRatio) {
                    ForEach(Self.aspectOptions, id: \.self) { ratio in
                        Text(ratio).tag(ratio)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
            }

            HStack {
                Spacer()
                Button {
                    onGenerate(prompt, aspectRatio == "Auto" ? nil : aspectRatio)
                    dismiss()
                } label: {
                    Label("Generate Image", systemImage: "wand.and.stars")
                }
                .buttonStyle(.borderedProminent)
                .tint(.indigo)
                .keyboardShortcut(.defaultAction)
                .disabled(!canGenerate)
            }
        }
        .padding(18)
        .frame(width: 520)
        .onAppear {
            isPromptFocused = true
        }
    }
}

// MARK: - Save Look Sheet

struct SaveLookSheet: View {
    let request: SaveLookSheetRequest
    let onSave: (String, String, Bool) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name: String = ""
    @State private var notes: String = ""
    @State private var includeGenerative: Bool = false

    private var canSave: Bool {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        return request.filterCount > 0 || (request.hasGenerative && includeGenerative)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Save Reusable Look", systemImage: "bookmark.fill")
                    .font(.headline)
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }

            Divider()

            VStack(alignment: .leading, spacing: 6) {
                Text("Look Name")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                TextField("e.g. My Warm Street Look", text: $name)
                    .textFieldStyle(.roundedBorder)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Notes (Optional)")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                TextField("Short description of when this look works best…", text: $notes)
                    .textFieldStyle(.roundedBorder)
            }

            if request.hasGenerative {
                Toggle(isOn: $includeGenerative) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Include Gemini AI Edit step(s)")
                            .font(.subheadline.weight(.medium))
                        Text("Leave OFF for photo-specific removals (saves Core Image filters only for instant offline reuse). Turn ON to replay the AI edit prompt on future photos.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .toggleStyle(.checkbox)
                .padding(10)
                .background(Color.indigo.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            }

            HStack {
                let summary: String = {
                    if request.hasGenerative && includeGenerative {
                        return request.filterCount > 0
                            ? "Will save AI Edit prompt + \(request.filterCount) Core Image filter(s)."
                            : "Will save Gemini AI Edit prompt."
                    }
                    return "Will save \(request.filterCount) local Core Image filter(s) — instant & offline."
                }()
                Text(summary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Save Look") {
                    onSave(name, notes, includeGenerative)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(!canSave)
            }
        }
        .padding(18)
        .frame(width: 440)
        .onAppear {
            name = request.defaultName
            includeGenerative = (request.filterCount == 0 && request.hasGenerative)
        }
    }
}

// MARK: - BYOK Gemini API Settings Sheet

struct GeminiSettingsSheet: View {
    let hasExistingKey: Bool
    let selectedModel: GeminiImageModel
    let customModel: String
    let confirmBeforeCloud: Bool
    let onSave: (String?, GeminiImageModel, String, Bool) -> Void
    let onClearKey: () -> Void
    let onImportKeychain: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var apiKeyInput: String = ""
    @State private var modelChoice: GeminiImageModel = .nanoBanana3
    @State private var customModelDraft: String = ""
    @State private var confirmDraft: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Label("Gemini Nano Banana Settings (BYOK)", systemImage: "key.fill")
                    .font(.headline)
                Spacer()
                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }

            Text("Local Core Image & Metal filters always run 100% on-device for free. Your personal Gemini API key is stored in macOS Keychain (signed with PromptRoom's Developer ID) and used only when a prompt requires generative pixel editing or AI image generation.")
                .font(.caption)
                .foregroundStyle(.secondary)

            Divider()

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Gemini API Key")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if hasExistingKey {
                        Label(
                            GeminiSettingsStore.hasStableDeveloperSignature ? "Stored in Keychain" : "Saved locally (private)",
                            systemImage: "checkmark.shield.fill"
                        )
                            .font(.caption2)
                            .foregroundStyle(.green)
                    } else {
                        Text("Not configured")
                            .font(.caption2)
                            .foregroundStyle(.orange)
                    }
                }

                HStack(spacing: 8) {
                    SecureField(
                        hasExistingKey ? "Enter new key to replace saved key…" : "Paste your AIza… Gemini API key",
                        text: $apiKeyInput
                    )
                    .textFieldStyle(.roundedBorder)

                    if hasExistingKey {
                        Button("Clear Key", role: .destructive) {
                            onClearKey()
                            apiKeyInput = ""
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    } else {
                        Button("Import from Keychain…") {
                            onImportKeychain()
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help("One-time import of an existing Gemini API key from macOS Keychain into private local storage (stops startup Keychain prompts).")
                    }
                }

                HStack(spacing: 4) {
                    Text("Need a Gemini API key? Create one at Google AI Studio:")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    Link("aistudio.google.com/welcome ↗", destination: URL(string: "https://aistudio.google.com/welcome")!)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(PromptRoomTheme.cobalt)
                }
                .padding(.top, 2)
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Generative Model")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Spacer()
                    Text("Default: \(GeminiImageModel.nanoBanana3.displayName)")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                }

                TextField("Optional custom model ID (leave blank for \(GeminiImageModel.nanoBanana3.rawValue))", text: $customModelDraft)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.caption, design: .monospaced))
            }

            Toggle(isOn: $confirmDraft) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Ask before sending photo to Gemini in Auto mode")
                        .font(.subheadline)
                    Text("When enabled, Auto mode shows a confirmation bar before uploading your photo to the Gemini API.")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .toggleStyle(.checkbox)

            HStack {
                Spacer()
                Button("Save Settings") {
                    onSave(apiKeyInput.isEmpty ? nil : apiKeyInput, modelChoice, customModelDraft, confirmDraft)
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 480)
        .onAppear {
            modelChoice = selectedModel
            customModelDraft = customModel
            confirmDraft = confirmBeforeCloud
        }
    }
}

// MARK: - Pro Manual CIFilter Picker Sheet

struct ManualFilterPickerSheet: View {
    let customMaskLabel: String?
    let hasDepthMap: Bool
    let activeDepthLabel: String?
    let detectedObjects: [DetectedObjectLayer]
    let initialTarget: String
    let initialInverted: Bool
    let onAdd: (CoreImageProcessor.CatalogFilterItem, String) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var searchText: String = ""
    @State private var selectedCategory: String = "All"
    @State private var selectedTarget: String
    @State private var invertMask: Bool
    @FocusState private var isSearchFocused: Bool

    init(
        customMaskLabel: String?,
        hasDepthMap: Bool,
        activeDepthLabel: String?,
        detectedObjects: [DetectedObjectLayer],
        initialTarget: String = "full",
        initialInverted: Bool = false,
        onAdd: @escaping (CoreImageProcessor.CatalogFilterItem, String) -> Void
    ) {
        self.customMaskLabel = customMaskLabel
        self.hasDepthMap = hasDepthMap
        self.activeDepthLabel = activeDepthLabel
        self.detectedObjects = detectedObjects
        let unwrapped = FilterStep.unwrapInvertedTarget(initialTarget)
        self.initialTarget = unwrapped.baseTarget
        self.initialInverted = initialInverted || unwrapped.isInverted
        self.onAdd = onAdd
        _selectedTarget = State(initialValue: unwrapped.baseTarget)
        _invertMask = State(initialValue: initialInverted || unwrapped.isInverted)
    }

    private var effectiveSelectedTarget: String {
        guard selectedTarget != "full", invertMask else { return selectedTarget }
        return FilterStep.toggledInvertedTarget(selectedTarget)
    }

    private static let cachedCatalog = CoreImageProcessor.singleImageCatalog
    private static let cachedCategories: [String] = {
        let present = Set(cachedCatalog.map(\.category))
        let preferredOrder = [
            "Metal Pro",
            "Spatial Metal",
            "Color Adjustment",
            "Color Effect",
            "Blur",
            "Sharpen",
            "Stylize",
            "Distortion",
            "Halftone",
            "Geometry",
            "Other"
        ]
        return ["All"] + preferredOrder.filter { present.contains($0) }
    }()

    private var catalog: [CoreImageProcessor.CatalogFilterItem] { Self.cachedCatalog }
    private var categories: [String] { Self.cachedCategories }

    private var filteredCatalog: [CoreImageProcessor.CatalogFilterItem] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return catalog.filter { item in
            if selectedCategory != "All" && item.category != selectedCategory {
                return false
            }
            guard !query.isEmpty else { return true }
            return item.filterName.lowercased().contains(query)
                || item.displayName.lowercased().contains(query)
                || item.category.lowercased().contains(query)
                || item.abstract.lowercased().contains(query)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Add Core Image Filter")
                        .font(.headline)
                    Text("\(filteredCatalog.count) of \(catalog.count) single-image CIFilters")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button("Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            .padding(14)

            Divider()

            VStack(spacing: 10) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)

                    TextField("Filter by display name, CIFilter name (e.g. CIVignette), or description…", text: $searchText)
                        .textFieldStyle(.plain)
                        .focused($isSearchFocused)

                    if !searchText.isEmpty {
                        Button {
                            searchText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(Color.secondary.opacity(0.25), lineWidth: 1)
                )

                HStack(spacing: 10) {
                    Text("Target:")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)

                    Picker("Target", selection: $selectedTarget) {
                        if let customMaskLabel {
                            Text(customMaskLabel).tag("region")
                        }
                        if !detectedObjects.isEmpty {
                            ForEach(detectedObjects) { obj in
                                Text("Object: \(obj.label)").tag(obj.id)
                            }
                        }
                        if hasDepthMap {
                            if let activeDepthLabel {
                                Text(activeDepthLabel).tag("depth:range")
                            }
                            Text("Depth: Near").tag("depth:near")
                            Text("Depth: Mid").tag("depth:mid")
                            Text("Depth: Far").tag("depth:far")
                        }
                        Text("Full Image").tag("full")
                        Text("Subject").tag("subject")
                        Text("Background").tag("background")
                        Text("Face").tag("face")
                        Text("Top / Sky").tag("top")
                        Text("Highlights").tag("highlights")
                        Text("Shadows").tag("shadows")
                    }
                    .pickerStyle(.menu)
                    .labelsHidden()
                    .controlSize(.small)

                    if selectedTarget != "full" {
                        Toggle("Invert (Outside)", isOn: $invertMask)
                            .toggleStyle(.checkbox)
                            .font(.caption.weight(.medium))
                            .controlSize(.small)
                            .help("Apply filter everywhere outside the selected mask")
                    }
                }

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(categories, id: \.self) { cat in
                            let isSelected = (cat == selectedCategory)
                            Button {
                                selectedCategory = cat
                            } label: {
                                Text(cat)
                                    .font(.caption2.weight(isSelected ? .semibold : .regular))
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 4)
                                    .background(
                                        isSelected ? Color.accentColor : Color.secondary.opacity(0.14),
                                        in: Capsule()
                                    )
                                    .foregroundStyle(isSelected ? Color.white : Color.primary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)

            Divider()

            if filteredCatalog.isEmpty {
                ContentUnavailableView.search(text: searchText)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(filteredCatalog) { item in
                    HStack(alignment: .center, spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(item.displayName)
                                    .font(.subheadline.weight(.semibold))

                                Text(item.filterName)
                                    .font(.system(.caption, design: .monospaced))
                                    .foregroundStyle(.secondary)

                                Text(item.category)
                                    .font(.system(size: 9, weight: .semibold, design: .rounded))
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Color.accentColor.opacity(0.12), in: Capsule())
                                    .foregroundStyle(Color.accentColor)
                            }

                            if !item.abstract.isEmpty {
                                Text(item.abstract)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                        }

                        Spacer()

                        Button("Add") {
                            onAdd(item, effectiveSelectedTarget)
                            dismiss()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                    .padding(.vertical, 3)
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) {
                        onAdd(item, effectiveSelectedTarget)
                        dismiss()
                    }
                }
                .listStyle(.inset)
            }
        }
        .frame(minWidth: 560, minHeight: 540)
        .onAppear {
            if customMaskLabel != nil {
                selectedTarget = "region"
            }
            isSearchFocused = true
        }
    }
}
