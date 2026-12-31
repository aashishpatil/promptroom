import AppKit
import CoreImage
import SwiftUI
import PromptRoomCore

private struct RenderBatchJob: Decodable {
    let id: String
    let inputPath: String
    let outputPath: String
    let cropRect: NormalizedRect?
    let steps: [FilterStep]
}

private struct InferBatchJob: Decodable {
    let id: String
    let prompt: String
    let imagePath: String?
}

private struct InferBatchOutput: Encodable {
    let id: String
    let prompt: String
    let route: String
    let plannedTasks: [String]
    let generativePrompt: String?
    let translatedIntent: String?
    let steps: [FilterStep]
    let rawJSON: String
    let latencySec: Double
}

@main
struct CoreImageStudioApp: App {
    @State private var viewModel: StudioViewModel

    init() {
        let args = CommandLine.arguments

        if let idx = args.firstIndex(of: "--render-batch"), idx + 1 < args.count {
            let jobsPath = args[idx + 1]
            Self.runHeadless {
                try await Self.executeRenderBatch(jobsPath: jobsPath)
            }
        }

        if let idx = args.firstIndex(of: "--infer-batch"), idx + 2 < args.count {
            let inPath = args[idx + 1]
            let outPath = args[idx + 2]
            Self.runHeadless {
                try await Self.executeInferBatch(inPath: inPath, outPath: outPath, routingMode: .filtersOnly)
            }
        }

        if let idx = args.firstIndex(of: "--route-batch"), idx + 2 < args.count {
            let inPath = args[idx + 1]
            let outPath = args[idx + 2]
            Self.runHeadless {
                try await Self.executeInferBatch(inPath: inPath, outPath: outPath, routingMode: .auto)
            }
        }

        if let idx = args.firstIndex(of: "--vision-test"), idx + 2 < args.count {
            let imagePath = args[idx + 1]
            let prompt = args[idx + 2]
            Self.runHeadless {
                let url = URL(fileURLWithPath: imagePath)
                guard let ciImg = CIImage(contentsOf: url, options: [.applyOrientationProperty: true]) else {
                    throw NSError(domain: "VisionTest", code: 1, userInfo: [NSLocalizedDescriptionKey: "Failed to load \(imagePath)"])
                }
                _ = try await GemmaModelService.shared.ensureModelLoaded { loadState in
                    print("[State] \(loadState)")
                    fflush(stdout)
                }
                let prefixStatus = await GemmaModelService.shared.prefixCacheStatus
                print("[State] Prefix KV-cache: \(prefixStatus)")
                fflush(stdout)
                let start = Date()
                let plan = try await GemmaModelService.shared.fetchEditPlan(
                    for: prompt,
                    image: ciImg,
                    forceVision: true,
                    routingMode: .auto
                )
                let dt = Date().timeIntervalSince(start)
                print("VISION TEST: \(prompt) (\(String(format: "%.2f", dt))s)")
                print("  Route  : \(plan.routeKind.rawValue)")
                print("  Intent : \(plan.translatedIntent ?? "DIRECT")")
                if let gen = plan.generativePrompt {
                    print("  GenEdit: \(gen)")
                }
                print("  Steps (\(plan.filterSteps.count)): \(plan.rawJSON)")
                fflush(stdout)
            }
        }

        if args.contains("--smoke-test") {
            Self.runHeadless {
                let testPrompts = [
                    "Wam vintage feel with 1920s and warm glow",
                    "give it a depressing look",
                    "cyberpunk green monochrome tint",
                    "make the background look apocalyptic",
                    "brighten my dog's face and blur the background",
                    "soften the skin on her face and make the background black and white",
                    "add a blue tint"
                ]
                _ = try await GemmaModelService.shared.ensureModelLoaded { loadState in
                    print("[State] \(loadState)")
                    fflush(stdout)
                }
                let prefixStatus = await GemmaModelService.shared.prefixCacheStatus
                print("[State] Prefix KV-cache: \(prefixStatus)")
                fflush(stdout)
                for prompt in testPrompts {
                    let start = Date()
                    let (steps, rawJSON, intent, _) = try await GemmaModelService.shared.fetchFilterChain(for: prompt)
                    let dt = Date().timeIntervalSince(start)
                    print("PROMPT: \(prompt) (\(String(format: "%.2f", dt))s)")
                    print("  Path  : \(intent.map { "FALLBACK (\($0))" } ?? "DIRECT")")
                    print("  Steps (\(steps.count)): \(rawJSON)")
                    fflush(stdout)
                }
            }
        }

        _viewModel = State(initialValue: StudioViewModel())
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    var body: some Scene {
        WindowGroup("PromptRoom") {
            ContentView(viewModel: viewModel)
                .frame(minWidth: 1080, minHeight: 680)
                .preferredColorScheme(.dark)
        }
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") {
                    viewModel.isShowingGeminiSettings = true
                }
                .keyboardShortcut(",", modifiers: .command)
            }

            CommandGroup(replacing: .newItem) {
                Button("Open Photo…") {
                    viewModel.openFilesystemPanel()
                }
                .keyboardShortcut("o", modifiers: .command)

                Menu("Try Sample Photo") {
                    ForEach(BundledSamplePhoto.allCases) { sample in
                        Button("\(sample.displayName) — \(sample.subtitle)") {
                            viewModel.loadSamplePhoto(sample)
                        }
                    }
                }

                Button("AI Generate Image…") {
                    viewModel.isShowingGenerateImage = true
                }
                .keyboardShortcut("g", modifiers: [.command, .shift])

                Divider()

                Button("Export Image…") {
                    viewModel.isShowingExportSheet = true
                }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(viewModel.displayedNSImage == nil)

                Button("Save to Apple Photos") {
                    viewModel.saveToPhotosLibrary()
                }
                .disabled(viewModel.displayedNSImage == nil)
            }

            CommandGroup(replacing: .undoRedo) {
                Button("Undo") {
                    viewModel.undo()
                }
                .keyboardShortcut("z", modifiers: .command)
                .disabled(!viewModel.canUndo || viewModel.isProcessing)

                Button("Redo") {
                    viewModel.redo()
                }
                .keyboardShortcut("z", modifiers: [.command, .shift])
                .disabled(!viewModel.canRedo || viewModel.isProcessing)
            }

            CommandGroup(after: .pasteboard) {
                Divider()
                Button("Copy Edited Image") {
                    viewModel.copyCurrentImageToClipboard()
                }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled(viewModel.displayedNSImage == nil)

                Button("Paste Filter Recipe JSON") {
                    viewModel.pasteFilterJSONFromClipboard()
                }
                .keyboardShortcut("v", modifiers: [.command, .shift])

                Divider()

                Button("Focus Prompt Composer") {
                    viewModel.requestFocusPrompt()
                }
                .keyboardShortcut("k", modifiers: .command)
            }

            CommandMenu("Canvas") {
                Button("Zoom In") { viewModel.zoomIn() }
                    .keyboardShortcut("+", modifiers: .command)
                Button("Zoom Out") { viewModel.zoomOut() }
                    .keyboardShortcut("-", modifiers: .command)
                Button("Zoom to Fit") { viewModel.zoomToFit() }
                    .keyboardShortcut("0", modifiers: .command)
                Button("Zoom 200%") { viewModel.zoomActualSize() }
                    .keyboardShortcut("1", modifiers: .command)

                Divider()

                Button(viewModel.isSplitComparing ? "Hide Split Compare" : "Split Before / After") {
                    viewModel.isComparingOriginal = false
                    viewModel.isSplitComparing.toggle()
                }
                .keyboardShortcut("\\", modifiers: [.command, .shift])
                .disabled(viewModel.promptTurns.isEmpty)

                Button(viewModel.isComparingOriginal ? "Show Edited" : "Show Original") {
                    viewModel.isSplitComparing = false
                    viewModel.isShowingMaskOverlay = false
                    viewModel.isComparingOriginal.toggle()
                }
                .keyboardShortcut("\\", modifiers: .command)
                .disabled(viewModel.promptTurns.isEmpty)

                Button(viewModel.isShowingMaskOverlay ? "Hide Mask Overlay" : "Show Mask Overlay") {
                    viewModel.toggleMaskOverlay()
                }
                .keyboardShortcut("m", modifiers: [.command, .shift])
                .disabled(viewModel.displayedNSImage == nil)

                Divider()

                Button(viewModel.activeCanvasTool == .crop ? "Exit Crop Mode" : "Crop Image…") {
                    viewModel.beginCropMode()
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(viewModel.displayedNSImage == nil || viewModel.isProcessing)

                Button(viewModel.activeCanvasTool == .mask ? "Finish Mask Selection" : "Select Mask Region…") {
                    viewModel.beginMaskTool()
                }
                .keyboardShortcut("l", modifiers: [.command, .shift])
                .disabled(viewModel.displayedNSImage == nil || viewModel.isProcessing)

                if viewModel.activeCustomMask != nil {
                    Button("Clear Mask Selection") {
                        viewModel.clearCustomMask()
                    }
                }

                Button(viewModel.activeCanvasTool == .depth ? "Exit Depth Layers" : "NB3 Depth Layers…") {
                    viewModel.beginDepthTool()
                }
                .disabled(viewModel.displayedNSImage == nil || viewModel.isProcessing)

                Button(viewModel.activeCanvasTool == .objects ? "Exit Object Layers" : "NB3 Object Layers…") {
                    viewModel.beginObjectsTool()
                }
                .disabled(viewModel.displayedNSImage == nil || viewModel.isProcessing)

                Divider()

                Button(viewModel.isShowingLayersDrawer ? "Hide Scene Layers" : "Show Scene Layers") {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        viewModel.isShowingLayersDrawer.toggle()
                    }
                }
                .keyboardShortcut("p", modifiers: [.command, .shift])
            }

            CommandGroup(after: .help) {
                Button("Copy Diagnostics Report") {
                    viewModel.copyBugReport()
                }
            }
        }
    }

    // MARK: - Headless CLI Modes (Render Batch & Inference Batch)

    private static func runHeadless(_ block: @escaping @Sendable () async throws -> Void) -> Never {
        final class RunState: @unchecked Sendable {
            var finished = false
            var exitCode: Int32 = 0
        }
        let state = RunState()
        Task.detached(priority: .userInitiated) {
            defer { state.finished = true }
            do {
                try await block()
            } catch {
                fputs("HEADLESS ERROR: \(error)\n", stderr)
                fflush(stderr)
                state.exitCode = 1
            }
        }
        while !state.finished {
            RunLoop.main.run(mode: .default, before: Date(timeIntervalSinceNow: 0.05))
        }
        exit(state.exitCode)
    }

    private static func executeRenderBatch(jobsPath: String) async throws {
        let data = try Data(contentsOf: URL(fileURLWithPath: jobsPath))
        let jobs = try JSONDecoder().decode([RenderBatchJob].self, from: data)

        var imageCache: [String: (id: UUID, image: CIImage)] = [:]
        var renderedCount = 0

        for job in jobs {
            let cached: (id: UUID, image: CIImage)
            if let existing = imageCache[job.inputPath] {
                cached = existing
            } else {
                let inURL = URL(fileURLWithPath: job.inputPath)
                guard let ciImg = CIImage(contentsOf: inURL, options: [.applyOrientationProperty: true]) else {
                    fputs("WARN: Could not load \(job.inputPath)\n", stderr)
                    continue
                }
                let entry = (UUID(), ciImg)
                imageCache[job.inputPath] = entry
                cached = entry
            }

            let workingImage = CoreImageProcessor.shared.applyCrop(job.cropRect, to: cached.image)
            let maskID = job.cropRect != nil ? UUID() : cached.id

            let result = try await CoreImageProcessor.shared.applyAndRender(
                steps: job.steps,
                to: workingImage,
                maskSourceID: maskID,
                maskSourceImage: workingImage
            )

            guard let nsImage = result.nsImage,
                  let tiff = nsImage.tiffRepresentation,
                  let bitmap = NSBitmapImageRep(data: tiff),
                  let jpegData = bitmap.representation(using: .jpeg, properties: [.compressionFactor: 0.9]) else {
                fputs("WARN: Could not encode JPEG for job \(job.id)\n", stderr)
                continue
            }

            let outURL = URL(fileURLWithPath: job.outputPath)
            try FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try jpegData.write(to: outURL)
            renderedCount += 1
        }

        print("RENDER_BATCH_OK: \(renderedCount)/\(jobs.count)")
        fflush(stdout)
    }

    private static func executeInferBatch(
        inPath: String,
        outPath: String,
        routingMode: EditRoutingMode = .filtersOnly
    ) async throws {
        let data = try Data(contentsOf: URL(fileURLWithPath: inPath))
        let jobs = try JSONDecoder().decode([InferBatchJob].self, from: data)

        _ = try await GemmaModelService.shared.ensureModelLoaded()
        let prefixStatus = await GemmaModelService.shared.prefixCacheStatus
        print("[State] Prefix KV-cache: \(prefixStatus)")
        fflush(stdout)
        var results: [InferBatchOutput] = []

        for job in jobs {
            var loadedImage: CIImage? = nil
            if let imagePath = job.imagePath {
                loadedImage = CIImage(contentsOf: URL(fileURLWithPath: imagePath), options: [.applyOrientationProperty: true])
            }
            let start = Date()
            let plan = try await GemmaModelService.shared.fetchEditPlan(
                for: job.prompt,
                image: loadedImage,
                routingMode: routingMode
            )
            let dt = Date().timeIntervalSince(start)
            results.append(InferBatchOutput(
                id: job.id,
                prompt: job.prompt,
                route: plan.routeKind.rawValue,
                plannedTasks: plan.plannedTasks,
                generativePrompt: plan.generativePrompt,
                translatedIntent: plan.translatedIntent,
                steps: plan.filterSteps,
                rawJSON: plan.rawJSON,
                latencySec: (dt * 100).rounded() / 100
            ))
            print("INFER [\(job.id)]: \(job.prompt) -> \(plan.routeKind.rawValue.uppercased())/\(plan.translatedIntent == nil ? "DIRECT" : "FALLBACK") (\(String(format: "%.2f", dt))s)")
            fflush(stdout)
        }

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let outData = try encoder.encode(results)
        let outURL = URL(fileURLWithPath: outPath)
        try FileManager.default.createDirectory(at: outURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try outData.write(to: outURL)
        print("INFER_BATCH_OK: \(results.count)")
        fflush(stdout)
    }
}
