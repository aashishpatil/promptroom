import CoreImage
import Foundation
import HuggingFace
import MLX
import MLXLMCommon
import MLXNN
import MLXVLM
import Tokenizers

// MARK: - Direct HuggingFace & Tokenizers Bridges (No Macro Approval Required)

private struct HubBridge: MLXLMCommon.Downloader {
    private let upstream: HuggingFace.HubClient

    init(_ upstream: HuggingFace.HubClient = HubClient()) {
        self.upstream = upstream
    }

    func download(
        id: String,
        revision: String?,
        matching patterns: [String],
        useLatest: Bool,
        progressHandler: @Sendable @escaping (Foundation.Progress) -> Void
    ) async throws -> URL {
        guard let repoID = HuggingFace.Repo.ID(rawValue: id) else {
            throw GemmaServiceError.modelInvocationFailed("Invalid Hugging Face repository ID: \(id)")
        }
        return try await upstream.downloadSnapshot(
            of: repoID,
            revision: revision ?? "main",
            matching: patterns,
            progressHandler: { @MainActor progress in
                progressHandler(progress)
            }
        )
    }
}

private struct TokenizerBridge: MLXLMCommon.Tokenizer {
    private let upstream: any Tokenizers.Tokenizer

    init(_ upstream: any Tokenizers.Tokenizer) {
        self.upstream = upstream
    }

    func encode(text: String, addSpecialTokens: Bool) -> [Int] {
        upstream.encode(text: text, addSpecialTokens: addSpecialTokens)
    }

    func decode(tokenIds: [Int], skipSpecialTokens: Bool) -> String {
        upstream.decode(tokens: tokenIds, skipSpecialTokens: skipSpecialTokens)
    }

    func convertTokenToId(_ token: String) -> Int? {
        upstream.convertTokenToId(token)
    }

    func convertIdToToken(_ id: Int) -> String? {
        upstream.convertIdToToken(id)
    }

    var bosToken: String? { upstream.bosToken }
    var eosToken: String? { upstream.eosToken }
    var unknownToken: String? { upstream.unknownToken }

    func applyChatTemplate(
        messages: [[String: any Sendable]],
        tools: [[String: any Sendable]]?,
        additionalContext: [String: any Sendable]?
    ) throws -> [Int] {
        do {
            return try upstream.applyChatTemplate(
                messages: messages, tools: tools, additionalContext: additionalContext
            )
        } catch Tokenizers.TokenizerError.missingChatTemplate {
            throw MLXLMCommon.TokenizerError.missingChatTemplate
        }
    }
}

private struct TransformersTokenizerLoader: MLXLMCommon.TokenizerLoader {
    func load(from directory: URL) async throws -> any MLXLMCommon.Tokenizer {
        let upstream = try await Tokenizers.AutoTokenizer.from(modelFolder: directory)
        return TokenizerBridge(upstream)
    }
}

public enum PromptIntent: Equatable, Sendable {
    /// Cancel/clear all previous filters and revert to the original image.
    case cancelAllPrevious
    /// Undo only the most recent prompt turn.
    case undoLast
    /// Cancel all previous filters first, then apply the new effect prompt to the original image.
    case cancelPreviousAndApply(newPrompt: String)
    /// Apply the prompt on top of the current cumulative image.
    case applyOnTop(prompt: String)
}

/// Unified result returned by `GemmaModelService.fetchEditPlan(...)`.
/// Supports local Core Image filters, Gemini Nano Banana generative edits, or hybrid (generative + filters),
/// plus optional single-pass v5 `plannedTasks` scratchpad checklist.
public struct EditPlan: Sendable {
    public let plannedTasks: [String]
    public let generativePrompt: String?
    public let filterSteps: [FilterStep]
    public let rawJSON: String
    public let translatedIntent: String?
    public let replacesActiveStack: Bool
    public let llmLatencySec: Double?
    public let promptTokenCount: Int?
    public let generationTokenCount: Int?

    public init(
        plannedTasks: [String],
        generativePrompt: String?,
        filterSteps: [FilterStep],
        rawJSON: String,
        translatedIntent: String?,
        replacesActiveStack: Bool,
        llmLatencySec: Double? = nil,
        promptTokenCount: Int? = nil,
        generationTokenCount: Int? = nil
    ) {
        self.plannedTasks = plannedTasks
        self.generativePrompt = generativePrompt
        self.filterSteps = filterSteps
        self.rawJSON = rawJSON
        self.translatedIntent = translatedIntent
        self.replacesActiveStack = replacesActiveStack
        self.llmLatencySec = llmLatencySec
        self.promptTokenCount = promptTokenCount
        self.generationTokenCount = generationTokenCount
    }

    public var routeKind: TurnRouteKind {
        if generativePrompt != nil && !filterSteps.isEmpty {
            return .hybrid
        }
        if generativePrompt != nil {
            return .generative
        }
        return .filters
    }
}

/// Decodes v5 single-pass scratchpad envelope `{"tasks":[...],"steps":[...]}`.
private struct V5ScratchpadEnvelope: Decodable {
    let tasks: [String]?
    let steps: [RawPlannedAction]
}

/// Internal flexible step decoder supporting both `CIFilter` scalar params and `"GenerativeEdit"` string `"prompt"`.
private struct RawPlannedAction: Decodable {
    let filterName: String
    let target: String
    let scalarParameters: [String: ScalarValue]
    let stringParameters: [String: String]

    private enum CodingKeys: String, CodingKey {
        case filterName
        case target
        case parameters
    }

    private struct DynamicKey: CodingKey {
        var stringValue: String
        var intValue: Int?
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { self.stringValue = "\(intValue)"; self.intValue = intValue }
    }

    init(from decoder: any Swift.Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.filterName = try container.decode(String.self, forKey: .filterName)
        self.target = (try? container.decode(String.self, forKey: .target)) ?? "full"

        var scalars: [String: ScalarValue] = [:]
        var strings: [String: String] = [:]
        if let paramContainer = try? container.nestedContainer(keyedBy: DynamicKey.self, forKey: .parameters) {
            for key in paramContainer.allKeys {
                if let boolVal = try? paramContainer.decode(Bool.self, forKey: key) {
                    scalars[key.stringValue] = .boolean(boolVal)
                } else if let numVal = try? paramContainer.decode(Double.self, forKey: key) {
                    scalars[key.stringValue] = .number(numVal)
                } else if let strVal = try? paramContainer.decode(String.self, forKey: key) {
                    strings[key.stringValue] = strVal
                }
            }
        }
        self.scalarParameters = scalars
        self.stringParameters = strings
    }
}

public enum GemmaServiceError: LocalizedError {
    case emptyPrompt
    case adapterNotFound(String)
    case invalidJSONResponse(String)
    case modelInvocationFailed(String)

    public var errorDescription: String? {
        switch self {
        case .emptyPrompt:
            return "Please enter a description of the image effect you want."
        case .adapterNotFound(let details):
            return "Core Image LoRA adapter could not be located: \(details)"
        case .invalidJSONResponse(let raw):
            return "Could not decode filter JSON array from model response: \(raw)"
        case .modelInvocationFailed(let reason):
            return "On-device MLX inference failed: \(reason)"
        }
    }
}

// MARK: - Native GPU Token-Trie LogitProcessor

/// Immutable prefix-trie node shared across generation steps, with precomputed GPU index arrays.
private final class TokenTrieNode: @unchecked Sendable {
    var children: [Int: TokenTrieNode] = [:]
    var terminalValue: String?
    var cachedIndices1D: MLXArray?
    var cachedIndices2D: MLXArray?

    func insert(_ tokens: [Int], terminalValue: String? = nil) {
        var current = self
        for token in tokens {
            if let next = current.children[token] {
                current = next
            } else {
                let next = TokenTrieNode()
                current.children[token] = next
                current = next
            }
        }
        if let terminalValue {
            current.terminalValue = terminalValue
        }
    }

    func finalizeIndices() {
        if !children.isEmpty {
            let indices = MLXArray(children.keys.map { UInt32($0) })
            cachedIndices1D = indices
            cachedIndices2D = indices[.newAxis, 0...]
            for child in children.values {
                child.finalizeIndices()
            }
        }
    }
}

/// Thread-safe cache of pre-broadcast `-1e9` penalty buffers keyed by `(logits.shape, dtype)`.
private final class PenaltyBufferCache: @unchecked Sendable {
    private struct Key: Hashable {
        let shape: [Int]
        let dtypeDesc: String
    }

    private let lock = NSLock()
    private var buffers: [Key: MLXArray] = [:]

    func negInfBuffer(shape: [Int], dtype: DType) -> MLXArray {
        let key = Key(shape: shape, dtypeDesc: String(describing: dtype))
        lock.lock()
        if let cached = buffers[key] {
            lock.unlock()
            return cached
        }
        lock.unlock()

        let scalar = MLXArray(-1e9, dtype: dtype)
        let buffer = MLX.broadcast(scalar, to: shape)
        eval(buffer)

        lock.lock()
        buffers[key] = buffer
        lock.unlock()
        return buffer
    }
}

/// Precomputed immutable token tries for valid visual single-image Core Image filter names,
/// target scopes, per-filter valid parameter keys, and enum values (HSL channel + LUT stock).
private struct CompiledSchemaTries: Sendable {
    let filterTrie: TokenTrieNode
    let targetTrie: TokenTrieNode
    let paramTriesByFilter: [String: TokenTrieNode]
    let hslChannelTrie: TokenTrieNode
    let lutValueTrie: TokenTrieNode
    let filterPrefix: [Int]
    let targetPrefix: [Int]
    let endQuoteCommaToken: Int
    let quoteToken: Int?
    let paramOpenPrefix: [Int]
    let paramNextKeyToken: Int?
    let paramKeyEndToken: Int?
    let paramStringKeyEndToken: Int?
    let channelPrefixTokens: [Int]
    let channelPrefixAltTokens: [Int]
    let lutPrefixTokens: [Int]
    let lutPrefixAltTokens: [Int]
    let paramCloseTokens: Set<Int>
    let enumCloseTokens: Set<Int>
    let penaltyCache: PenaltyBufferCache

    func withTargetTrie(_ customTargetTrie: TokenTrieNode) -> CompiledSchemaTries {
        CompiledSchemaTries(
            filterTrie: filterTrie,
            targetTrie: customTargetTrie,
            paramTriesByFilter: paramTriesByFilter,
            hslChannelTrie: hslChannelTrie,
            lutValueTrie: lutValueTrie,
            filterPrefix: filterPrefix,
            targetPrefix: targetPrefix,
            endQuoteCommaToken: endQuoteCommaToken,
            quoteToken: quoteToken,
            paramOpenPrefix: paramOpenPrefix,
            paramNextKeyToken: paramNextKeyToken,
            paramKeyEndToken: paramKeyEndToken,
            paramStringKeyEndToken: paramStringKeyEndToken,
            channelPrefixTokens: channelPrefixTokens,
            channelPrefixAltTokens: channelPrefixAltTokens,
            lutPrefixTokens: lutPrefixTokens,
            lutPrefixAltTokens: lutPrefixAltTokens,
            paramCloseTokens: paramCloseTokens,
            enumCloseTokens: enumCloseTokens,
            penaltyCache: penaltyCache
        )
    }
}

/// Zero-allocation native Swift MLX `LogitProcessor` that constrains:
/// 1. `"filterName":"..."` strictly to verified visual single-image Core Image/Metal filters + `"GenerativeEdit"`
/// 2. `"target":"..."` strictly to valid scopes
/// 3. `"parameters":{"<key>":` and `,"<key>":` strictly to the active filter's valid parameter keys (skipping `"GenerativeEdit"` prompt text)
/// 4. `"channel":"..."` on `HSLAdjust` and `"lut":"..."` on `ApplyLUT` strictly to valid enum values.
private struct SchemaTrieLogitProcessor: LogitProcessor, Sendable {
    private final class Cursor: @unchecked Sendable {
        var generatedTokens: [Int] = []
        var pendingToken: MLXArray?
    }

    let tries: CompiledSchemaTries
    private let cursor = Cursor()

    init(tries: CompiledSchemaTries) {
        self.tries = tries
    }

    func copy() -> SchemaTrieLogitProcessor {
        let cloned = SchemaTrieLogitProcessor(tries: tries)
        cloned.cursor.generatedTokens = cursor.generatedTokens
        cloned.cursor.pendingToken = cursor.pendingToken
        return cloned
    }

    mutating func prompt(_ prompt: MLXArray) {
        cursor.generatedTokens.removeAll(keepingCapacity: true)
        cursor.pendingToken = nil
    }

    mutating func didSample(token: MLXArray) {
        // Defer GPU->CPU scalar read until next logits pass so TokenIterator's asyncEval stays pipelined
        cursor.pendingToken = token
    }

    @inline(__always)
    private func sliceMatches(_ generatedTokens: [Int], _ endIndex: Int, _ pattern: [Int]) -> Bool {
        let pCount = pattern.count
        guard pCount > 0, endIndex >= pCount else { return false }
        let start = endIndex - pCount
        for i in 0..<pCount {
            if generatedTokens[start + i] != pattern[i] {
                return false
            }
        }
        return true
    }

    @inline(__always)
    private func afterContains(_ generatedTokens: [Int], _ start: Int, _ end: Int, _ token: Int) -> Bool {
        for i in start..<end {
            if generatedTokens[i] == token {
                return true
            }
        }
        return false
    }

    @inline(__always)
    private func afterContainsAny(_ generatedTokens: [Int], _ start: Int, _ end: Int, _ set: Set<Int>) -> Bool {
        for i in start..<end {
            if set.contains(generatedTokens[i]) {
                return true
            }
        }
        return false
    }

    @inline(__always)
    private func afterFirstIndex(_ generatedTokens: [Int], of token: Int, from start: Int, to end: Int) -> Int? {
        for i in start..<end {
            if generatedTokens[i] == token {
                return i
            }
        }
        return nil
    }

    @inline(__always)
    private func isKeyCompleted(_ generatedTokens: [Int], from start: Int, to end: Int) -> Bool {
        for i in start..<end {
            let tok = generatedTokens[i]
            if tok == tries.paramKeyEndToken || tok == tries.paramStringKeyEndToken || tries.paramCloseTokens.contains(tok) {
                return true
            }
        }
        return false
    }

    /// Resolves the most recently emitted `"filterName":"<NAME>","` in `generatedTokens` with zero heap allocations.
    private func mostRecentFilterName(_ generatedTokens: [Int], before endIndex: Int) -> (name: String, startIndex: Int)? {
        let fpLen = tries.filterPrefix.count
        let searchMin = max(fpLen, endIndex - 160)
        guard endIndex >= searchMin else { return nil }

        for idx in stride(from: endIndex, through: searchMin, by: -1) {
            if sliceMatches(generatedTokens, idx, tries.filterPrefix) {
                if let endRel = afterFirstIndex(generatedTokens, of: tries.endQuoteCommaToken, from: idx, to: endIndex) {
                    var node: TokenTrieNode? = tries.filterTrie
                    for k in idx..<endRel {
                        node = node?.children[generatedTokens[k]]
                        if node == nil { break }
                    }
                    if let name = node?.terminalValue {
                        return (name, idx)
                    }
                }
                return nil
            }
        }
        return nil
    }

    private func isInsideOpenParams(_ generatedTokens: [Int], before tokenIdx: Int) -> Bool {
        let poLen = tries.paramOpenPrefix.count
        guard poLen > 0, tokenIdx >= poLen else { return false }
        let paramLookback = max(poLen, tokenIdx - 96)
        guard tokenIdx >= paramLookback else { return false }
        for pIdx in stride(from: tokenIdx, through: paramLookback, by: -1) {
            if tries.paramCloseTokens.contains(generatedTokens[pIdx]) {
                return false
            }
            if sliceMatches(generatedTokens, pIdx, tries.filterPrefix) || sliceMatches(generatedTokens, pIdx, tries.targetPrefix) {
                return false
            }
            if sliceMatches(generatedTokens, pIdx, tries.paramOpenPrefix) {
                return true
            }
        }
        return false
    }

    func process(logits: MLXArray) -> MLXArray {
        if let pending = cursor.pendingToken {
            cursor.generatedTokens.append(pending.item(Int.self))
            cursor.pendingToken = nil
        }
        let generatedTokens = cursor.generatedTokens
        let count = generatedTokens.count
        guard count >= tries.targetPrefix.count else { return logits }

        var activeTrie: TokenTrieNode?
        var subStart = count

        let minLookback = max(0, count - 16)
        for idx in stride(from: count, through: minLookback, by: -1) {
            let fpLen = tries.filterPrefix.count
            if idx >= fpLen && sliceMatches(generatedTokens, idx, tries.filterPrefix) {
                if !afterContains(generatedTokens, idx, count, tries.endQuoteCommaToken) {
                    activeTrie = tries.filterTrie
                    subStart = idx
                }
                break
            }

            let tpLen = tries.targetPrefix.count
            if idx >= tpLen && sliceMatches(generatedTokens, idx, tries.targetPrefix) {
                if !afterContains(generatedTokens, idx, count, tries.endQuoteCommaToken) {
                    activeTrie = tries.targetTrie
                    subStart = idx
                }
                break
            }

            // Enum value after `channel":"` inside HSLAdjust
            if sliceMatches(generatedTokens, idx, tries.channelPrefixTokens) || sliceMatches(generatedTokens, idx, tries.channelPrefixAltTokens) {
                if !afterContainsAny(generatedTokens, idx, count, tries.enumCloseTokens),
                   let (filterName, _) = mostRecentFilterName(generatedTokens, before: idx),
                   filterName == "HSLAdjust" {
                    activeTrie = tries.hslChannelTrie
                    subStart = idx
                }
                break
            }

            // Enum value after `lut":"` inside ApplyLUT
            if sliceMatches(generatedTokens, idx, tries.lutPrefixTokens) || sliceMatches(generatedTokens, idx, tries.lutPrefixAltTokens) {
                if !afterContainsAny(generatedTokens, idx, count, tries.enumCloseTokens),
                   let (filterName, _) = mostRecentFilterName(generatedTokens, before: idx),
                   filterName == "ApplyLUT" {
                    activeTrie = tries.lutValueTrie
                    subStart = idx
                }
                break
            }

            // First parameter key right after `parameters":{"`
            let poLen = tries.paramOpenPrefix.count
            if poLen > 0, idx >= poLen, sliceMatches(generatedTokens, idx, tries.paramOpenPrefix) {
                if !isKeyCompleted(generatedTokens, from: idx, to: count) {
                    if let (filterName, _) = mostRecentFilterName(generatedTokens, before: idx),
                       let paramTrie = tries.paramTriesByFilter[filterName] {
                        activeTrie = paramTrie
                        subStart = idx
                    }
                }
                break
            }

            // Subsequent parameter key right after `,"` or `","` inside an open `parameters":{"...` object
            if idx >= 1 {
                let prevTok = generatedTokens[idx - 1]
                let isNextKeySep = (prevTok == tries.paramNextKeyToken) || (prevTok == tries.endQuoteCommaToken)
                if isNextKeySep {
                    if !isKeyCompleted(generatedTokens, from: idx, to: count),
                       isInsideOpenParams(generatedTokens, before: idx - 1),
                       let (filterName, _) = mostRecentFilterName(generatedTokens, before: idx),
                       filterName != "GenerativeEdit",
                       let paramTrie = tries.paramTriesByFilter[filterName] {
                        activeTrie = paramTrie
                        subStart = idx
                    }
                    break
                }
            }
        }

        guard let root = activeTrie else { return logits }

        var node = root
        for i in subStart..<count {
            guard let next = node.children[generatedTokens[i]] else {
                return logits
            }
            node = next
        }

        guard !node.children.isEmpty else { return logits }
        let cachedIndices = logits.ndim == 2 ? node.cachedIndices2D : node.cachedIndices1D
        guard let broadcastIndices = cachedIndices else { return logits }

        // Mask all vocabulary logits outside the valid trie branch directly on Metal GPU
        let selectedLogits = takeAlong(logits, broadcastIndices, axis: -1)
        let masked = tries.penaltyCache.negInfBuffer(shape: logits.shape, dtype: logits.dtype)
        return putAlong(masked, broadcastIndices, values: selectedLogits, axis: -1)
    }
}

// MARK: - Platform-Aware Runtime Profile (macOS E4B / iOS E2B)

/// Configures base Gemma model variant, memory cache limits, disk space thresholds, and optional asset overrides.
public struct GemmaRuntimeProfile: @unchecked Sendable {
    public let displayName: String
    public let cacheFolderMatchToken: String
    public let bundledModelSubpath: String
    public let hubConfiguration: ModelConfiguration
    public let mlxCacheLimitBytes: Int
    public let estimatedDownloadBytes: Int64
    public let minimumRequiredDiskBytes: Int64
    public let adapterDirectoryOverride: URL?
    public let localBaseModelDirectoryOverride: URL?

    public init(
        displayName: String,
        cacheFolderMatchToken: String,
        bundledModelSubpath: String,
        hubConfiguration: ModelConfiguration,
        mlxCacheLimitBytes: Int,
        estimatedDownloadBytes: Int64,
        minimumRequiredDiskBytes: Int64,
        adapterDirectoryOverride: URL? = nil,
        localBaseModelDirectoryOverride: URL? = nil
    ) {
        self.displayName = displayName
        self.cacheFolderMatchToken = cacheFolderMatchToken
        self.bundledModelSubpath = bundledModelSubpath
        self.hubConfiguration = hubConfiguration
        self.mlxCacheLimitBytes = mlxCacheLimitBytes
        self.estimatedDownloadBytes = estimatedDownloadBytes
        self.minimumRequiredDiskBytes = minimumRequiredDiskBytes
        self.adapterDirectoryOverride = adapterDirectoryOverride
        self.localBaseModelDirectoryOverride = localBaseModelDirectoryOverride
    }

    /// Desktop macOS profile: Gemma 4 E4B 4-bit (~5.15 GB download, 512 MB MLX cache).
    public static let macOSE4B = GemmaRuntimeProfile(
        displayName: "Gemma 4 E4B",
        cacheFolderMatchToken: "gemma-4-e4b",
        bundledModelSubpath: "Models/gemma-4-e4b-it-4bit",
        hubConfiguration: VLMRegistry.gemma4_E4B_it_4bit,
        mlxCacheLimitBytes: 512 * 1024 * 1024,
        estimatedDownloadBytes: 5_150_000_000,
        minimumRequiredDiskBytes: 7_500_000_000
    )

    /// Mobile iOS/iPadOS profile: Gemma 4 E2B 4-bit (~2.55 GB download, tight 32 MB MLX cache to avoid Jetsam OOM).
    public static let iOSE2B = GemmaRuntimeProfile(
        displayName: "Gemma 4 E2B",
        cacheFolderMatchToken: "gemma-4-e2b",
        bundledModelSubpath: "Models/gemma-4-e2b-it-4bit",
        hubConfiguration: VLMRegistry.gemma4_E2B_it_4bit,
        mlxCacheLimitBytes: 32 * 1024 * 1024,
        estimatedDownloadBytes: 2_550_000_000,
        minimumRequiredDiskBytes: 4_000_000_000
    )

    /// Platform default profile (`macOSE4B` on macOS, `iOSE2B` on iOS).
    public static var platformDefault: GemmaRuntimeProfile {
        #if os(iOS)
        return .iOSE2B
        #else
        return .macOSE4B
        #endif
    }
}

// MARK: - Pluggable Edit Planner Protocol

/// Abstraction over local (on-device Gemma) or remote (managed proxy / BYOK cloud) edit planners.
public protocol EditPlanner: Sendable {
    nonisolated func classifyIntent(for rawPrompt: String) -> PromptIntent

    func fetchEditPlan(
        for prompt: String,
        image: CIImage?,
        activeStack: [FilterStep],
        availableLayerTargets: [String],
        forceVision: Bool,
        routingMode: EditRoutingMode,
        onStateChange: (@Sendable (ModelLoadState) -> Void)?
    ) async throws -> EditPlan
}

// MARK: - Native In-Process MLX Gemma 4 + LoRA Service

public actor GemmaModelService: EditPlanner {
    public static let shared = GemmaModelService()

    public let profile: GemmaRuntimeProfile

    public init(profile: GemmaRuntimeProfile = .platformDefault) {
        self.profile = profile
    }

    private let devProjectRootPath: String? = {
        guard let raw = ProcessInfo.processInfo.environment["PROMPTROOM_DEV_ROOT"], !raw.isEmpty else {
            return nil
        }
        return raw
    }()

    private struct PrefixCacheEntry: @unchecked Sendable {
        let tokens: [Int]
        let cache: [any KVCache]
        let state: LMOutput.State?
    }

    private var modelContainer: ModelContainer?
    private var compiledTries: CompiledSchemaTries?
    private var prefixCacheEntry: PrefixCacheEntry?
    public private(set) var prefixCacheTokenCount: Int = 0
    public private(set) var prefixCacheStatus: String = "not initialized"
    private var loadedSourceDescription: String = ""
    private var loadingTask: Task<ModelContainer, Error>?

    private static let visionCIContext = CIContext(options: [
        .workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB) as Any,
        .cacheIntermediates: false
    ])

    /// System prompt for Vision-Aware Photo Inspection (Untouched Base Gemma 4 VLM with LoRA disabled).
    /// Inspects the actual pixels of the user's loaded photograph before choosing concrete Core Image adjustments
    /// or routing to Gemini Generative Edit when pixel synthesis/removal is physically required.
    private static let visionIntentSystemPrompt = """
    You are an expert colorist and photo-editing intent router/translator for an Apple Core Image & Metal filter compiler paired with a generative AI image editor (Gemini Nano Banana).
    Carefully inspect the provided photograph for exposure, dark shadows, blown highlights, white balance or color cast, contrast, saturation/vibrance, sharpness, haze, perspective tilt, and subject vs background lighting.

    FIRST, decide if the user's request requires CREATING, DELETING, REPLACING, or STRUCTURALLY ALTERING pixels (e.g., removing objects/people/power lines, adding hats/glasses/clouds/snow/rain, swapping backgrounds or scenes, changing clothing/hair/pose/expression, editing text, or turning the photo into anime/oil painting/3D render).
    - If generative pixel editing IS required (and allowed), output on the FIRST line:
      GENERATIVE: <concise preservation-safe edit prompt>
      And if the user ALSO asked for color/tone/blur/grain/LUT/spatial grading (e.g., "and make it warm golden hour"), output 1 to 3 atomic Core Image/Metal lines below it.
    - If Core Image or Metal filters alone CAN satisfy the request (lighting, exposure, contrast, color grade, white balance, bokeh/background blur, skin softening, sharpening, bloom, vignette, B&W, sepia, infrared, film grain, halation, dehaze, clarity, selective HSL colors, split toning, cinema LUTs, tilt-shift, directional 3D key light, or perspective straightening), DO NOT output GENERATIVE—output ONLY 1 to 4 short atomic editing instructions, ONE per line (no bullets, no numbering, no commentary, no CIFilter class names).

    CRITICAL RULES:
    - Tailor every adjustment to the actual image!
    - NEVER drop target scopes! If the user mentions a target region (face, person's face, dog's face, cat's face, subject, person, background, sky, highlights, shadows, or color areas), EVERY line for that region MUST explicitly end with that target using canonical wording: "on the subject", "on the background", "on the face", "on the sky", "on highlights", or "on shadows".
    - If the user ONLY asks to edit a specific region (e.g. "fix the lighting on the subject" or "make the background black and white"), keep ALL output lines scoped to that requested region—do NOT add unsolicited full-image adjustments.
    - NEVER output no-op preservation lines like "keep subject in color" or "leave background unchanged" (masking preserves unedited regions automatically).
    - NEVER translate "glow" into "blur" or "soft focus"; always say "add a bloom glow".
    - Use ONLY these concrete Core Image & Metal terms:
      brighten exposure, darken exposure, lift shadows, deepen shadows, recover highlights, warm up color temperature, cool down color temperature, boost vibrance, boost saturation, desaturate, add a <color> tint (blue, green, red, purple, orange, yellow, cyan, pink), increase contrast, lower contrast, black and white, noir, sepia, vintage fade, instant film, blur, bokeh blur, sharpen, soften skin, add a bloom glow, add gloom, add dark vignette corners, add film grain, add red halation, dehaze, boost clarity, selective HSL color adjustment, split tone shadows and highlights, apply cinema film LUT, tilt-shift blur, directional 3D key light, fix vertical perspective.

    Examples:
    User request: Auto enhance this photo
    Output:
    Lift the shadows
    Recover bright highlights
    Boost vibrance moderately
    Sharpen details subtly

    User request: Fix the lighting on the subject
    Output:
    Lift the shadows on the subject
    Brighten exposure on the subject
    Increase contrast slightly on the subject

    User request: Make the background black and white
    Output:
    Make the background black and white

    User request: Remove the tourists behind her and warm up the colors
    Output:
    GENERATIVE: Remove the people walking in the background while keeping the foreground woman and street unchanged
    Warm up color temperature slightly
    Add a subtle bloom glow
    """

    /// Shared concise system prompt for the fine-tuned PromptRoom v9 LoRA planner
    /// (compact `{"steps":[...]}` schema, canonical LUTs, DepthBokeh, dynamic scene layers, and Gemini routing).
    /// Must match `V9_SYSTEM_PROMPT` in `scripts/build_dataset_v9.py` and `scripts/release_gate.py` byte-for-byte.
    private static let plannerSystemPrompt = """
    You are PromptRoom's Core Image, Metal & Generative edit planner.
    Output ONLY compact JSON: {"steps":[{"filterName":"...","target":"<scope>","parameters":{...}}]}.
    Valid target scopes: full, subject (person/woman/man/child/pet/foreground), background (backdrop/behind), face (skin/eyes), top (sky), highlights, shadows, color:red|orange|yellow|green|cyan|blue|purple, region, depth:near, depth:mid, depth:far, or an object:<slug> listed in [Available Layers: ...].
    Pro Metal tools (local): HSLAdjust(channel,hue,saturation,luminance), SplitTone(shadowHue,shadowSat,highlightHue,highlightSat,balance), FilmGrain(amount,size,halation), Dehaze(amount,clarity), ApplyLUT(lut:CinemaPrint|EmeraldPrint|Tungsten800|WarmPortrait400|SilverMono400|TealOrangePro,intensity).
    Spatial tools (local): TiltShift(radius,focusY,bandWidth,angle), DirectionalLight(lightX,lightY,intensity,warmth,spread,relief), PerspectiveTilt(vertical,horizontal,rotateDeg), DepthBokeh(focusDepth,aperture,focusBand,radius).
    Rules:
    1. Split multi-scope requests (even on one line with "and", "but", "while") into separate steps with each exact target; use depth:* or object:<slug> targets only when matching [Available Layers: ...] or [Active Stack: ...], and preserve existing targets during [Active Stack: ...] follow-ups.
    2. Preserve every requested adjective and effect; use GenerativeEdit (target:"full") only for object removal/addition/replacement/restyle, paired with local Core Image/Metal/Spatial filters when color/tone/blur/grain/LUT/depth edits are also requested.
    """

    /// System prompt for Fallback Step (Untouched Base Gemma 4 E4B with LoRA disabled).
    /// Triggered ONLY when Direct Fine-Tuned Gemma fails strict validation on an abstract mood, novel generative request, or unfamiliar phrasing.
    private static let intentSystemPrompt = """
    You are a photo-editing intent router and translator for an Apple Core Image & Metal filter compiler paired with a generative AI image editor.
    FIRST, decide if the user's request requires CREATING, DELETING, REPLACING, or STRUCTURALLY ALTERING pixels (removing objects/people, adding items/weather/clouds, changing clothes/hair/expression/background scene, editing text, or anime/oil painting/3D style transfer).
    - If generative pixel editing IS required, output on the FIRST line:
      GENERATIVE: <concise preservation-safe edit prompt>
      And if the user ALSO asked for color/tone/blur/grain/LUT/spatial grading, list 1 to 3 short atomic Core Image/Metal lines underneath.
    - Otherwise, output ONLY 2 to 3 short atomic editing instructions, ONE per line (no bullets, no numbering, no explanations, no CIFilter class names).

    CRITICAL RULES:
    - NEVER drop target scopes! If the user mentions a target (the face, person's face, dog's face, cat's face, subject, person, background, sky, highlights, or shadows), EVERY translated line MUST explicitly repeat that target (e.g. "Cool down the background", "Darken the background", "Warm up on highlights", "Cool down on shadows").
    - NEVER translate "glow" or "warm glow" into "soft focus" or "blur"! Always say "add a bloom glow".
    - Use ONLY these concrete Core Image & Metal terms:
      brighten exposure, darken exposure, lift shadows, deepen shadows, recover highlights, warm up color temperature, cool down color temperature, boost vibrance, boost saturation, desaturate, add a <color> tint (blue, green, red, purple, orange, yellow, cyan, pink), increase contrast, lower contrast, black and white, noir, sepia, vintage fade, instant film, blur, bokeh blur, sharpen, soften skin, add a bloom glow, add gloom, add dark vignette corners, pixelate, posterize, add film grain, add red halation, dehaze, boost clarity, selective HSL color adjustment, split tone shadows and highlights, apply cinema film LUT, tilt-shift blur, directional 3D key light, fix vertical perspective.

    Examples:
    Input: give it a depressing look
    Output:
    Cool down the color temperature
    Desaturate the colors
    Darken the exposure

    Input: remove the power lines from the sky
    Output:
    GENERATIVE: Remove the overhead power lines from the sky while keeping the rest of the scene unchanged

    Input: put sunglasses on the dog and blur the background
    Output:
    GENERATIVE: Put stylish dark sunglasses on the dog while preserving the dog's face and surroundings
    Apply bokeh blur to the background
    """

    private static let excludedFilterPatterns: [String] = [
        "BlendMode", "Compositing", "Transition",
        "CIArea", "CIRowAverage", "CIColumnAverage",
        "CIBlendWith", "CIColorAbsoluteDifference", "CILabDeltaE",
        "CIColorMap", "CIDisplacementDistortion", "CIGlassDistortion",
        "CIShadedMaterial", "CIPalettize", "CIPaletteCentroid",
        "CIEdgePreserveUpsampleFilter", "CIGuidedFilter",
        "CICoreMLModelFilter", "CICameraCalibrationLensCorrection",
        "CIDepthBlurEffect", "CIMaskedVariableBlur", "CIMix", "CIKMeans",
        "CILinearToSRGBToneCurve", "CISRGBToneCurveToLinear",
        // Vector/data-only filters that act as identity no-ops without non-scalar CIVector/Data inputs
        "CIColorMatrix", "CIColorPolynomial", "CIColorCrossPolynomial",
        "CIColorCube", "CIColorCurves", "CIToneCurve",
        "CIConvolution", "CIAffine", "CIPerspective", "CICrop",
        // Non-photographic utility / mask / color-space / math pipeline filters
        "CIDepthToDisparity", "CIDisparityToDepth",
        "CIConvertRGBtoLab", "CIConvertLabToRGB",
        "CISaliencyMapFilter", "CISampleNearest",
        "CIHistogramDisplayFilter", "CIClamp",
        "CIMaskToAlpha", "CIMaximumComponent", "CIMinimumComponent",
        "CIDistanceGradientFromRedMask", "CISignedDistanceGradientFromRedMask",
        "CIHeightFieldFromMask", "CIColorThresholdOtsu", "CIColorThreshold",
        "CIPersonSegmentation", "CISystemToneMap", "CIToneMapHeadroom"
    ]

    /// Classifies whether the user prompt asks to cancel/reset previous filters or stack on top.
    public nonisolated func classifyIntent(for rawPrompt: String) -> PromptIntent {
        let trimmed = rawPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()

        let undoPatterns = [
            "undo",
            "undo last",
            "undo the last",
            "undo previous",
            "remove last filter",
            "remove the last filter",
            "revert last"
        ]
        if undoPatterns.contains(lower) {
            return .undoLast
        }

        let cancelPrefixes = [
            "cancel previous filters and ",
            "cancel all previous filters and ",
            "cancel previous effects and ",
            "clear previous filters and ",
            "clear all filters and ",
            "remove previous filters and ",
            "remove all filters and ",
            "reset filters and ",
            "reset and ",
            "start over and ",
            "discard previous filters and ",
            "ignore previous filters and "
        ]
        for prefix in cancelPrefixes {
            if lower.hasPrefix(prefix) {
                let remainder = String(trimmed.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
                if !remainder.isEmpty {
                    return .cancelPreviousAndApply(newPrompt: remainder)
                }
            }
        }

        let exactCancelPhrases = [
            "cancel",
            "cancel previous",
            "cancel previous filters",
            "cancel all filters",
            "cancel filters",
            "clear filters",
            "clear all filters",
            "clear previous filters",
            "remove previous filters",
            "remove all filters",
            "remove filters",
            "reset",
            "reset image",
            "reset filters",
            "reset all filters",
            "start over",
            "revert to original",
            "original image",
            "no filters"
        ]
        if exactCancelPhrases.contains(lower) ||
            lower.contains("cancel previous filter") ||
            lower.contains("cancel all previous") ||
            lower.contains("clear previous filter") ||
            lower.contains("remove previous filter") ||
            lower.contains("revert to the original") {
            return .cancelAllPrevious
        }

        return .applyOnTop(prompt: trimmed)
    }

    // MARK: - Model & LoRA Adapter Loading (Local Dev / Bundled / HF First-Launch Download with Disk Check & Cancel)

    /// Minimum free disk space required before auto-downloading the platform's default Gemma 4 4-bit weights.
    public static var minimumRequiredDiskBytes: Int64 { GemmaRuntimeProfile.platformDefault.minimumRequiredDiskBytes }
    public static var estimatedDownloadBytes: Int64 { GemmaRuntimeProfile.platformDefault.estimatedDownloadBytes }

    /// Returns available disk bytes on the active volume (for pre-flight download checks on macOS and iOS).
    public nonisolated static func availableDiskSpaceBytes() -> Int64? {
        let volumeURL = PromptRoomCoreResources.volumeCheckURL()
        let values = try? volumeURL.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        if let important = values?.volumeAvailableCapacityForImportantUsage, important > 0 {
            return important
        }
        if let regular = values?.volumeAvailableCapacity, regular > 0 {
            return Int64(regular)
        }
        return nil
    }

    /// When `--force-hf-download` is passed, bypasses the dev workspace model folder to exercise the real Hugging Face Hub path.
    private static var forceHuggingFaceDownload: Bool {
        CommandLine.arguments.contains("--force-hf-download")
    }

    /// Checks whether Gemma 4 base weights are already present locally (workspace, bundle, or Hugging Face cache).
    public nonisolated func isBaseModelCachedLocally() -> Bool {
        if !Self.forceHuggingFaceDownload,
           Self.resolveLocalBaseModelDirectory(profile: profile, devRoot: devProjectRootPath) != nil {
            return true
        }
        // Check platform Hugging Face hub cache locations for the active Gemma 4 variant
        let fm = FileManager.default
        let cacheRoots = PromptRoomCoreResources.huggingFaceCacheRoots()
        let matchToken = profile.cacheFolderMatchToken.lowercased()
        for root in cacheRoots {
            guard let entries = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { continue }
            for entry in entries where entry.lastPathComponent.lowercased().contains(matchToken) {
                let snapshots = entry.appendingPathComponent("snapshots", isDirectory: true)
                if let snaps = try? fm.contentsOfDirectory(at: snapshots, includingPropertiesForKeys: nil) {
                    for snap in snaps {
                        let cfg = snap.appendingPathComponent("config.json").path
                        let idx = snap.appendingPathComponent("model.safetensors.index.json").path
                        let single = snap.appendingPathComponent("model.safetensors").path
                        if fm.fileExists(atPath: cfg) && (fm.fileExists(atPath: idx) || fm.fileExists(atPath: single)) {
                            return true
                        }
                    }
                }
            }
        }
        return false
    }

    /// Cancels an active first-launch download/load task cleanly so the user can skip or pause without stalling.
    public func cancelModelLoading() {
        loadingTask?.cancel()
        loadingTask = nil
    }

    /// Releases transient MLX Metal allocator buffers without unloading weights (recommended after inference / before 48 MP exports on iOS).
    public func clearMemoryCache() {
        MLX.Memory.clearCache()
    }

    /// Unloads the in-memory model container, prefix KV-cache, and Metal buffers (for iOS memory warnings or backgrounding).
    public func unloadModel() {
        loadingTask?.cancel()
        loadingTask = nil
        modelContainer = nil
        compiledTries = nil
        prefixCacheEntry = nil
        prefixCacheTokenCount = 0
        prefixCacheStatus = "unloaded"
        loadedSourceDescription = ""
        MLX.Memory.clearCache()
    }

    /// Helper for smooth, accurate download byte/speed/ETA tracking across `Foundation.Progress` trees.
    /// Note: On a parent `Foundation.Progress` with child file progresses (as used by `HubClient.downloadSnapshot`),
    /// `completedUnitCount` only increments when a child finishes, while `fractionCompleted` accurately aggregates
    /// all in-flight child transfers. We therefore derive `completedBytes` from `totalBytes * fractionCompleted`
    /// and compute throughput over a rolling recent time window so resumes & startup delays never skew speed/ETA.
    private final class DownloadRateTracker: @unchecked Sendable {
        private let lock = NSLock()
        private var lastEmitTime: Date = .distantPast
        private var lastFraction: Double = -1.0
        private var samples: [(time: Date, bytes: Int64)] = []

        func makeProgress(from progress: Foundation.Progress) -> ModelDownloadProgress? {
            lock.lock()
            defer { lock.unlock() }

            let fraction = max(0.0, min(1.0, progress.fractionCompleted))
            let now = Date()
            // Throttle UI updates to ~8 Hz unless crossing completion boundary
            if fraction < 0.999 && abs(fraction - lastFraction) < 0.002 && now.timeIntervalSince(lastEmitTime) < 0.15 {
                return nil
            }
            lastEmitTime = now
            lastFraction = fraction

            let rawTotal = progress.totalUnitCount
            let totalBytes: Int64 = rawTotal > 100_000_000 ? rawTotal : GemmaModelService.estimatedDownloadBytes
            let completedBytes = min(totalBytes, Int64((Double(totalBytes) * fraction).rounded()))

            samples.append((time: now, bytes: completedBytes))
            // Keep rolling ~8 second window for smooth, responsive throughput + ETA
            let windowCutoff = now.addingTimeInterval(-8.0)
            while samples.count > 2, let first = samples.first, first.time < windowCutoff {
                samples.removeFirst()
            }

            var throughput: Double?
            var eta: Double?
            if let oldest = samples.first, let newest = samples.last {
                let dt = newest.time.timeIntervalSince(oldest.time)
                let db = newest.bytes - oldest.bytes
                if dt >= 0.75 && db > 250_000 {
                    let bps = Double(db) / dt
                    throughput = bps
                    let remaining = max(0, totalBytes - completedBytes)
                    if remaining > 0 {
                        eta = Double(remaining) / bps
                    }
                }
            }

            return ModelDownloadProgress(
                fraction: fraction,
                completedBytes: completedBytes,
                totalBytes: totalBytes,
                bytesPerSecond: throughput,
                estimatedSecondsRemaining: eta
            )
        }
    }

    /// Loads base Gemma 4 on Metal and injects our bundled Core Image LoRA adapter.
    /// Coalesces concurrent calls so the model is loaded only once per app session.
    public func ensureModelLoaded(
        onStateChange: (@Sendable (ModelLoadState) -> Void)? = nil
    ) async throws -> ModelContainer {
        if let existing = modelContainer {
            onStateChange?(.ready(source: loadedSourceDescription))
            return existing
        }

        if let inFlight = loadingTask {
            return try await inFlight.value
        }

        let activeProfile = self.profile
        let devRoot = self.devProjectRootPath
        let task = Task<ModelContainer, Error> {
            // Cap MLX Metal buffer cache so Core Image + MLX share unified memory smoothly
            MLX.Memory.cacheLimit = activeProfile.mlxCacheLimitBytes

            let configuration: ModelConfiguration
            let sourceLabel: String

            if !Self.forceHuggingFaceDownload,
               let localModelDir = Self.resolveLocalBaseModelDirectory(profile: activeProfile, devRoot: devRoot) {
                onStateChange?(.loading(message: "Loading \(activeProfile.displayName) Vision + Text on Metal…", step: 2))
                configuration = ModelConfiguration(
                    directory: localModelDir,
                    extraEOSTokens: ["<turn|>"]
                )
                sourceLabel = "Local Metal · Vision Ready"
            } else {
                onStateChange?(.downloading(ModelDownloadProgress(
                    fraction: 0.0,
                    completedBytes: 0,
                    totalBytes: activeProfile.estimatedDownloadBytes,
                    bytesPerSecond: nil,
                    estimatedSecondsRemaining: nil
                )))
                configuration = activeProfile.hubConfiguration
                sourceLabel = "Cached Metal · Vision Ready"
            }

            let tracker = DownloadRateTracker()
            let container = try await VLMModelFactory.shared.loadContainer(
                from: HubBridge(),
                using: TransformersTokenizerLoader(),
                configuration: configuration,
                progress: .download { progress in
                    guard !Task.isCancelled else { return }
                    let fraction = max(0.0, min(1.0, progress.fractionCompleted))
                    if fraction < 0.999 {
                        if let snap = tracker.makeProgress(from: progress) {
                            onStateChange?(.downloading(snap))
                        }
                    } else {
                        onStateChange?(.loading(message: "Loading \(activeProfile.displayName) Vision weights on Metal…", step: 2))
                    }
                }
            )
            try Task.checkCancellation()

            // Load our bundled BF16 Core Image v10 LoRA adapter on top of the base model
            onStateChange?(.loading(message: "Injecting Core Image v10 LoRA adapter…", step: 3))
            guard let adapterDir = Self.resolveAdapterDirectory(profile: activeProfile, devRoot: devRoot) else {
                throw GemmaServiceError.adapterNotFound(
                    "Missing CoreImageAdapter/adapters.safetensors in app bundle or workspace."
                )
            }

            let adapter = try LoRAContainer.from(directory: adapterDir)
            let loadedTuple: (CompiledSchemaTries?, PrefixCacheEntry?, String) = try await container.perform { context in
                try adapter.load(into: context.model)
                context.model.setLoRAEnabled(true)
                let filterNames = Self.loadVisualSingleImageFilterNames(devRoot: devRoot)
                let compiledTries = Self.compileSchemaTries(tokenizer: context.tokenizer, validFilterNames: filterNames)
                let (builtPrefix, statusMsg) = try await Self.warmupAndBuildPrefixCache(context: context, tries: compiledTries)
                return (compiledTries, builtPrefix, statusMsg)
            }
            let tries = loadedTuple.0
            let verifiedPrefix = loadedTuple.1
            let prefixStatus = loadedTuple.2
            try Task.checkCancellation()

            self.modelContainer = container
            self.compiledTries = tries
            self.prefixCacheEntry = verifiedPrefix
            self.prefixCacheTokenCount = verifiedPrefix?.tokens.count ?? 0
            self.prefixCacheStatus = prefixStatus
            self.loadedSourceDescription = sourceLabel
            onStateChange?(.ready(source: sourceLabel))
            return container
        }

        loadingTask = task
        do {
            let container = try await task.value
            loadingTask = nil
            return container
        } catch is CancellationError {
            loadingTask = nil
            throw CancellationError()
        } catch {
            loadingTask = nil
            onStateChange?(.failed(error.localizedDescription))
            throw error
        }
    }

    // MARK: - Vision-Aware & Direct-First Inference Pipeline

    /// Returns `true` when the user prompt asks to inspect, diagnose, or auto-enhance the actual photograph.
    public nonisolated static func shouldUseVisionInspection(for prompt: String) -> Bool {
        let lower = prompt.lowercased()
        let diagnosticPhrases = [
            "auto enhance",
            "auto-enhance",
            "auto fix",
            "auto-fix",
            "fix this",
            "fix the photo",
            "fix the image",
            "fix the lighting",
            "fix lighting",
            "fix exposure",
            "fix the exposure",
            "fix white balance",
            "fix the white balance",
            "fix color balance",
            "fix the colors",
            "fix colors",
            "improve this",
            "improve the photo",
            "improve the lighting",
            "enhance this",
            "make this photo look better",
            "make this image look better",
            "make it look better",
            "make this look better",
            "what's wrong",
            "whats wrong",
            "what does this photo need",
            "what filters would look good",
            "suggest filters",
            "analyze",
            "inspect",
            "look at this",
            "look at the photo",
            "look at the image",
            "based on the image",
            "based on the photo",
            "balance this",
            "balance the exposure",
            "balance exposure",
            "balance lighting",
            "balance shadows",
            "too dark",
            "too bright",
            "too warm",
            "too cool",
            "too yellow",
            "too blue",
            "overexposed",
            "underexposed",
            "backlit",
            "washed out",
            "looks flat",
            "looks dull",
            "without blowing out",
            "match the mood"
        ]
        return diagnosticPhrases.contains { lower.contains($0) }
    }

    /// Downscales and bakes any `CIImage` into a compact sRGB `CGImage` (<= 512px) for fast Gemma 4 Vision encoding.
    public nonisolated static func prepareCGImageForVision(_ image: CIImage, maxDimension: CGFloat = 512.0) -> CGImage? {
        let extent = image.extent
        guard !extent.isEmpty, extent.width.isFinite, extent.height.isFinite, extent.width > 0, extent.height > 0 else {
            return nil
        }

        var normalized = image
        if extent.origin != .zero {
            normalized = normalized.transformed(by: CGAffineTransform(translationX: -extent.origin.x, y: -extent.origin.y))
        }

        let maxSide = max(extent.width, extent.height)
        if maxSide > maxDimension {
            let scale = maxDimension / maxSide
            normalized = normalized.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        }

        let targetRect = normalized.extent.integral
        guard targetRect.width > 0, targetRect.height > 0 else { return nil }
        return visionCIContext.createCGImage(normalized, from: targetRect)
    }

    /// Detects conversational follow-up refinements referencing the existing active filter stack
    /// (e.g., "make it less intense", "dial it back", "remove the vignette", "less grain", "softer depth bokeh").
    public nonisolated static func shouldTreatAsStackRefinement(prompt: String, activeStack: [FilterStep]) -> Bool {
        guard !activeStack.isEmpty else { return false }
        let lower = prompt.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let refinementPatterns = [
            "less intense", "more intense", "make it subtler", "more subtle",
            "dial it back", "dial back", "tone it down", "tone down the effect",
            "half as strong", "50% strength", "stronger", "push it further",
            "turn down the", "turn up the", "ease off", "too strong", "too heavy",
            "too much", "a bit less", "a little less", "slightly less",
            "remove the ", "remove halation", "drop the ", "without the ", "take off the ",
            "less blur", "more blur", "less vignette", "less glow", "less contrast",
            "less saturation", "less sepia", "less grain", "less sharpening",
            "make the grain finer", "add subtle red halation",
            "make it warmer", "make it cooler", "make it brighter", "make it darker",
            "more contrast", "more warmth", "less warmth", "more grain",
            "more halation", "less halation", "more dehaze", "less dehaze",
            "more clarity", "less clarity", "stronger lut", "subtler lut",
            "subtler split toning", "stronger split toning",
            "wider tilt-shift", "narrower tilt-shift",
            "softer depth bokeh", "wider focus band", "rack focus",
            "reduce it", "boost it"
        ]
        return refinementPatterns.contains { lower.contains($0) }
    }

    /// Formats the active filter stack into a compact JSON prefix for stateful follow-up editing,
    /// preserving all regional and dynamic scene-layer targets (`region`, `depth:*`, `object:*`) natively for v9.
    private static func formatActiveStackPrompt(activeStack: [FilterStep], followUp: String) -> String {
        let enabledSteps = activeStack.filter(\.isEnabled)
        let slimSteps: [[String: Any]] = enabledSteps.map { step in
            var paramsObj: [String: Any] = [:]
            for (k, v) in step.parameters {
                switch v {
                case .number(let d):
                    paramsObj[k] = (d * 1000).rounded() / 1000
                case .boolean(let b):
                    paramsObj[k] = b
                case .string(let s):
                    paramsObj[k] = s
                }
            }
            return [
                "filterName": step.filterName,
                "target": step.target,
                "parameters": paramsObj
            ]
        }
        let stackJSON: String
        if let data = try? JSONSerialization.data(withJSONObject: slimSteps, options: [.sortedKeys]),
           let str = String(data: data, encoding: .utf8) {
            stackJSON = str
        } else {
            stackJSON = "[]"
        }
        return "[Active Stack: \(stackJSON)]\nFollow-up: \(followUp)"
    }

    /// Parses dynamic layer target scopes (`depth:*`, `object:*`, `region`) already embedded inside a prompt's
    /// `[Available Layers: ...]` header or `[Active Stack: ...]` JSON (used for CLI `--route-batch` and stateful turns).
    private nonisolated static func extractEmbeddedDynamicTargets(from prompt: String) -> [String] {
        var found: [String] = []
        if prompt.hasPrefix("[Available Layers:"),
           let closeIdx = prompt.firstIndex(of: "]") {
            let headerBody = prompt[prompt.index(prompt.startIndex, offsetBy: "[Available Layers:".count)..<closeIdx]
            for rawItem in headerBody.split(separator: ",") {
                let tok = rawItem.trimmingCharacters(in: .whitespacesAndNewlines)
                if tok == "region" || tok.hasPrefix("depth:") || tok.hasPrefix("object:") {
                    found.append(tok)
                }
            }
        }
        if prompt.contains("[Active Stack:"),
           let regex = try? NSRegularExpression(pattern: #""target"\s*:\s*"([^"]+)""#) {
            let nsRange = NSRange(prompt.startIndex..<prompt.endIndex, in: prompt)
            for match in regex.matches(in: prompt, range: nsRange) where match.numberOfRanges >= 2 {
                if let r = Range(match.range(at: 1), in: prompt) {
                    let tgt = String(prompt[r])
                    if tgt == "region" || tgt.hasPrefix("depth:") || tgt.hasPrefix("object:") {
                        found.append(tgt)
                    }
                }
            }
        }
        return found
    }

    private nonisolated static func buildTargetTrie(
        tokenizer: any MLXLMCommon.Tokenizer,
        scopes: Set<String>,
        endQuoteCommaToken: Int
    ) -> TokenTrieNode {
        let trie = TokenTrieNode()
        for scope in scopes.sorted() {
            let tokens = tokenizer.encode(text: scope, addSpecialTokens: false) + [endQuoteCommaToken]
            trie.insert(tokens)
        }
        trie.finalizeIndices()
        return trie
    }

    private static let wiredMemoryPolicy = MLXLMCommon.WiredSumPolicy()

    private nonisolated static func activeWiredTicket() -> WiredMemoryTicket {
        wiredMemoryPolicy.ticket(size: 256 * 1024 * 1024, kind: .active)
    }

    private nonisolated static func makeGenerationComponents(tries: CompiledSchemaTries?) -> GenerationComponents {
        guard let tries else {
            return GenerationComponents()
        }
        return GenerationComponents().appendingLogitProcessor {
            SchemaTrieLogitProcessor(tries: tries)
        }
    }

    private nonisolated static func collectGeneratedText(
        input: LMInput,
        cache: [any KVCache]? = nil,
        state: LMOutput.State? = nil,
        parameters: GenerateParameters,
        context: ModelContext,
        components: GenerationComponents,
        wiredMemoryTicket: WiredMemoryTicket
    ) async throws -> (text: String, promptTokens: Int, genTokens: Int) {
        let stream = try generate(
            input: input,
            cache: cache,
            state: state,
            parameters: parameters,
            context: context,
            components: components,
            wiredMemoryTicket: wiredMemoryTicket
        )
        var textOut = ""
        var promptT = 0
        var genT = 0
        for await event in stream {
            switch event {
            case .chunk(let chunk):
                textOut += chunk
            case .info(let info):
                promptT += info.promptTokenCount
                genT += info.generationTokenCount
            default:
                break
            }
        }
        return (textOut.trimmingCharacters(in: .whitespacesAndNewlines), promptT, genT)
    }

    private nonisolated static func warmupAndBuildPrefixCache(
        context: ModelContext,
        tries: CompiledSchemaTries?
    ) async throws -> (entry: PrefixCacheEntry?, status: String) {
        let ticket = Self.activeWiredTicket()
        let components = makeGenerationComponents(tries: tries)

        let warmupInputA = try await context.processor.prepare(input: UserInput(
            chat: [.system(Self.plannerSystemPrompt), .user("Alpha")],
            additionalContext: ["enable_thinking": false]
        ))
        let warmupInputB = try await context.processor.prepare(input: UserInput(
            chat: [.system(Self.plannerSystemPrompt), .user("123")],
            additionalContext: ["enable_thinking": false]
        ))

        let warmupParams = GenerateParameters(maxTokens: 1, temperature: 0.0)
        _ = try await collectGeneratedText(
            input: warmupInputA,
            parameters: warmupParams,
            context: context,
            components: components,
            wiredMemoryTicket: ticket
        )

        guard warmupInputA.image == nil, warmupInputA.video == nil, warmupInputA.audio == nil, warmupInputA.text.mask == nil,
              warmupInputB.image == nil, warmupInputB.video == nil, warmupInputB.audio == nil, warmupInputB.text.mask == nil else {
            return (nil, "inactive: text mask or media present on text-only prompt")
        }

        let tokensA = warmupInputA.text.tokens.flattened().asArray(Int.self)
        let tokensB = warmupInputB.text.tokens.flattened().asArray(Int.self)
        let maxCommon = min(tokensA.count, tokensB.count)
        var commonCount = 0
        while commonCount < maxCommon && tokensA[commonCount] == tokensB[commonCount] {
            commonCount += 1
        }
        guard commonCount > 50 else {
            return (nil, "inactive: commonCount=\(commonCount) <= 50")
        }

        let prefixTokens = Array(tokensA.prefix(commonCount))
        let defaultParams = GenerateParameters(maxTokens: 448, temperature: 0.0)
        let cache = try context.model.newCache(parameters: defaultParams)
        let prefixLMInput = LMInput(tokens: MLXArray(prefixTokens).expandedDimensions(axis: 0))
        let prepResult = try context.model.prepare(
            prefixLMInput,
            cache: cache,
            state: nil,
            prefill: defaultParams.prefill
        )
        let prefixState: LMOutput.State?
        switch prepResult {
        case .logits(let out):
            prefixState = out.state
        case .tokens:
            prefixState = nil
        }
        eval(cache)

        // Self-check: verify prefix KV-cache clone generates identical valid JSON to full prefill
        let checkUserInput = UserInput(
            chat: [.system(Self.plannerSystemPrompt), .user("Warm warmth slightly")],
            additionalContext: ["enable_thinking": false]
        )
        let checkLMInput = try await context.processor.prepare(input: checkUserInput)
        let checkTokens = checkLMInput.text.tokens.flattened().asArray(Int.self)
        guard checkTokens.count > prefixTokens.count, checkTokens.starts(with: prefixTokens) else {
            return (nil, "inactive: checkTokens(\(checkTokens.count)) did not share prefix(\(prefixTokens.count))")
        }

        let checkParams = GenerateParameters(maxTokens: 160, temperature: 0.0)
        let uncached = try await collectGeneratedText(
            input: checkLMInput,
            parameters: checkParams,
            context: context,
            components: components,
            wiredMemoryTicket: ticket
        )

        let suffixTokens = Array(checkTokens[prefixTokens.count...])
        let suffixInput = LMInput(tokens: MLXArray(suffixTokens).expandedDimensions(axis: 0))
        let clonedCache = cache.map { $0.copy() }
        let cached = try await collectGeneratedText(
            input: suffixInput,
            cache: clonedCache,
            state: prefixState,
            parameters: checkParams,
            context: context,
            components: components,
            wiredMemoryTicket: ticket
        )

        guard !cached.text.isEmpty,
              cached.text == uncached.text,
              Self.decodePlannedPayload(from: cached.text) != nil else {
            return (nil, "inactive: equivalence check failed (cached='\(cached.text.prefix(120))' vs uncached='\(uncached.text.prefix(120))')")
        }
        return (
            PrefixCacheEntry(tokens: prefixTokens, cache: cache, state: prefixState),
            "active (\(prefixTokens.count) tokens, self-check PASSED)"
        )
    }

    private nonisolated static func applyPrefixCacheIfEligible(
        lmInput: LMInput,
        prefixCache: PrefixCacheEntry?
    ) -> (input: LMInput, cache: [any KVCache]?, state: LMOutput.State?) {
        guard let prefix = prefixCache,
              lmInput.image == nil,
              lmInput.video == nil,
              lmInput.audio == nil,
              lmInput.text.mask == nil else {
            return (lmInput, nil, nil)
        }
        let allTokens = lmInput.text.tokens.flattened().asArray(Int.self)
        guard allTokens.count > prefix.tokens.count,
              allTokens.starts(with: prefix.tokens) else {
            return (lmInput, nil, nil)
        }
        let suffixTokens = Array(allTokens[prefix.tokens.count...])
        let suffixInput = LMInput(tokens: MLXArray(suffixTokens).expandedDimensions(axis: 0))
        let clonedCache = prefix.cache.map { $0.copy() }
        return (suffixInput, clonedCache, prefix.state)
    }

    /// Backward-compatible wrapper returning a filter-only chain (used by CLI eval/benchmark harness).
    public func fetchFilterChain(
        for prompt: String,
        image: CIImage? = nil,
        activeStack: [FilterStep] = [],
        forceVision: Bool = false,
        onStateChange: (@Sendable (ModelLoadState) -> Void)? = nil
    ) async throws -> (steps: [FilterStep], rawJSON: String, translatedIntent: String?, replacesActiveStack: Bool) {
        let plan = try await fetchEditPlan(
            for: prompt,
            image: image,
            activeStack: activeStack,
            forceVision: forceVision,
            routingMode: .filtersOnly,
            onStateChange: onStateChange
        )
        return (plan.filterSteps, plan.rawJSON, plan.translatedIntent, plan.replacesActiveStack)
    }

    /// Runs our Unified Single-Pass Routing + Native Multimodal + Stateful on-device Metal pipeline:
    /// - `.aiEdit`: Directly plans a Gemini Nano Banana generative edit (zero local LLM wait).
    /// - `.filtersOnly` (also used for all 30 built-in UI presets): 100% local Core Image, zero cloud routing.
    /// - `.auto`:
    ///   0. Stateful Follow-Up Refinement (`[Active Stack: ...]\nFollow-up: ...`) when tweaking active filters.
    ///   1. Unified Single-Pass v4 LoRA: emits `[CIFilter...]` OR `[GenerativeEdit]` OR hybrid `[GenerativeEdit, CIFilter...]` in 1 pass.
    ///   2. Base Gemma VLM/Text Fallback: if Pass 1 fails strict validation (or Vision is forced), inspects photo/text and can output
    ///      either Core Image atomic lines or `GENERATIVE: ...` (+ optional Core Image lines).
    public func fetchEditPlan(
        for prompt: String,
        image: CIImage? = nil,
        activeStack: [FilterStep] = [],
        availableLayerTargets: [String] = [],
        forceVision: Bool = false,
        routingMode: EditRoutingMode = .auto,
        onStateChange: (@Sendable (ModelLoadState) -> Void)? = nil
    ) async throws -> EditPlan {
        let cleanPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanPrompt.isEmpty else {
            throw GemmaServiceError.emptyPrompt
        }

        // Explicit AI Edit override: route straight to Gemini Nano Banana with zero local latency
        if routingMode == .aiEdit {
            let escaped = cleanPrompt.replacingOccurrences(of: "\"", with: "\\\"")
            let json = "[{\"filterName\":\"GenerativeEdit\",\"target\":\"full\",\"parameters\":{\"prompt\":\"\(escaped)\"}}]"
            return EditPlan(
                plannedTasks: ["\(cleanPrompt) (gen)"],
                generativePrompt: cleanPrompt,
                filterSteps: [],
                rawJSON: json,
                translatedIntent: "Direct AI Edit (user selected)",
                replacesActiveStack: false
            )
        }

        let allowGenerative = (routingMode == .auto)
        let container = try await ensureModelLoaded(onStateChange: onStateChange)
        let llmStart = Date()
        var totalPromptTokens = 0
        var totalGenTokens = 0
        let baseTries = self.compiledTries
        let prefixEntry = self.prefixCacheEntry

        let baseStaticTargets: Set<String> = Set(
            ["full", "subject", "background", "face", "top"] + MetalFilterEngine.gpuMaskTargets
        )
        let activeStackTargets: [String] = activeStack.filter(\.isEnabled).map(\.target).filter {
            $0 == "region" || $0.hasPrefix("depth:") || $0.hasPrefix("object:")
        }
        let embeddedTargets = Self.extractEmbeddedDynamicTargets(from: cleanPrompt)
        var extraDynamicTargets = Set<String>()
        for t in availableLayerTargets + activeStackTargets + embeddedTargets {
            let trimmedT = t.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedT.isEmpty && !baseStaticTargets.contains(trimmedT) {
                extraDynamicTargets.insert(trimmedT)
            }
        }
        let validTargets: Set<String> = baseStaticTargets.union(extraDynamicTargets)
        let allValidTargetsSnapshot = validTargets
        let needsDynamicTrie = !extraDynamicTargets.isEmpty

        let plannerUserPrompt: String
        if !availableLayerTargets.isEmpty,
           !cleanPrompt.hasPrefix("[Available Layers:"),
           !cleanPrompt.hasPrefix("[Active Stack:") {
            plannerUserPrompt = "[Available Layers: \(availableLayerTargets.joined(separator: ", "))]\n\(cleanPrompt)"
        } else {
            plannerUserPrompt = cleanPrompt
        }

        // PATH 0: Stateful Follow-Up Refinement on the Existing Active Stack
        if !forceVision && Self.shouldTreatAsStackRefinement(prompt: cleanPrompt, activeStack: activeStack) {
            let statefulPrompt = Self.formatActiveStackPrompt(activeStack: activeStack, followUp: cleanPrompt)
            let (refinedRaw, pTok, gTok): (String, Int, Int) = try await container.perform { context in
                context.model.setLoRAEnabled(true)
                let requestTries: CompiledSchemaTries?
                if needsDynamicTrie, let bt = baseTries {
                    let dynTrie = Self.buildTargetTrie(
                        tokenizer: context.tokenizer,
                        scopes: allValidTargetsSnapshot,
                        endQuoteCommaToken: bt.endQuoteCommaToken
                    )
                    requestTries = bt.withTargetTrie(dynTrie)
                } else {
                    requestTries = baseTries
                }
                let components = Self.makeGenerationComponents(tries: requestTries)
                let userInput = UserInput(
                    chat: [
                        .system(Self.plannerSystemPrompt),
                        .user(statefulPrompt)
                    ],
                    additionalContext: ["enable_thinking": false]
                )
                let lmInput = try await context.processor.prepare(input: userInput)
                let (effectiveInput, activeCache, activeState) = Self.applyPrefixCacheIfEligible(
                    lmInput: lmInput,
                    prefixCache: prefixEntry
                )
                let params = GenerateParameters(maxTokens: 448, temperature: 0.0)
                let ticket = Self.activeWiredTicket()
                return try await Self.collectGeneratedText(
                    input: effectiveInput,
                    cache: activeCache,
                    state: activeState,
                    parameters: params,
                    context: context,
                    components: components,
                    wiredMemoryTicket: ticket
                )
            }
            totalPromptTokens += pTok
            totalGenTokens += gTok

            if let refined = Self.validateStrictDirectPlan(raw: refinedRaw, validTargets: validTargets, allowGenerative: false) {
                let finalJSON = Self.encodeCleanJSON(steps: refined.filterSteps, fallback: refinedRaw)
                return EditPlan(
                    plannedTasks: refined.plannedTasks,
                    generativePrompt: nil,
                    filterSteps: refined.filterSteps,
                    rawJSON: finalJSON,
                    translatedIntent: "Refined active stack",
                    replacesActiveStack: true,
                    llmLatencySec: Date().timeIntervalSince(llmStart),
                    promptTokenCount: totalPromptTokens > 0 ? totalPromptTokens : nil,
                    generationTokenCount: totalGenTokens > 0 ? totalGenTokens : nil
                )
            }
        }

        let wantsVisionFirst = (image != nil) && (forceVision || Self.shouldUseVisionInspection(for: cleanPrompt))
        var directRaw = ""

        // PASS 1: Fast Direct Unified Fine-Tuned v9 LoRA (compact `{"steps":[...]}`, Filters, GenerativeEdit, and Hybrid in 1 pass!)
        if !wantsVisionFirst {
            let (rawText, pTok, gTok): (String, Int, Int) = try await container.perform { context in
                context.model.setLoRAEnabled(true)
                let requestTries: CompiledSchemaTries?
                if needsDynamicTrie, let bt = baseTries {
                    let dynTrie = Self.buildTargetTrie(
                        tokenizer: context.tokenizer,
                        scopes: allValidTargetsSnapshot,
                        endQuoteCommaToken: bt.endQuoteCommaToken
                    )
                    requestTries = bt.withTargetTrie(dynTrie)
                } else {
                    requestTries = baseTries
                }
                let components = Self.makeGenerationComponents(tries: requestTries)
                let userInput = UserInput(
                    chat: [
                        .system(Self.plannerSystemPrompt),
                        .user(plannerUserPrompt)
                    ],
                    additionalContext: ["enable_thinking": false]
                )
                let lmInput = try await context.processor.prepare(input: userInput)
                let (effectiveInput, activeCache, activeState) = Self.applyPrefixCacheIfEligible(
                    lmInput: lmInput,
                    prefixCache: prefixEntry
                )
                let params = GenerateParameters(maxTokens: 448, temperature: 0.0)
                let ticket = Self.activeWiredTicket()
                return try await Self.collectGeneratedText(
                    input: effectiveInput,
                    cache: activeCache,
                    state: activeState,
                    parameters: params,
                    context: context,
                    components: components,
                    wiredMemoryTicket: ticket
                )
            }
            directRaw = rawText
            totalPromptTokens += pTok
            totalGenTokens += gTok

            if let directPlan = Self.validateStrictDirectPlan(
                raw: directRaw,
                validTargets: validTargets,
                prompt: cleanPrompt,
                allowGenerative: allowGenerative
            ) {
                let isEmbeddedStateful = cleanPrompt.hasPrefix("[Active Stack:")
                let finalJSON = directPlan.generativePrompt == nil
                    ? Self.encodeCleanJSON(steps: directPlan.filterSteps, fallback: directRaw)
                    : directRaw
                return EditPlan(
                    plannedTasks: directPlan.plannedTasks,
                    generativePrompt: directPlan.generativePrompt,
                    filterSteps: directPlan.filterSteps,
                    rawJSON: finalJSON,
                    translatedIntent: nil,
                    replacesActiveStack: isEmbeddedStateful,
                    llmLatencySec: Date().timeIntervalSince(llmStart),
                    promptTokenCount: totalPromptTokens > 0 ? totalPromptTokens : nil,
                    generationTokenCount: totalGenTokens > 0 ? totalGenTokens : nil
                )
            }
        }

        // Lazy Vision rasterization & telemetry ONLY when Vision-first is requested or Pass 1 fell through to Pass 2
        let visionCGImage: CGImage? = image.flatMap { Self.prepareCGImageForVision($0) }
        let photoTelemetry: String? = (visionCGImage != nil) ? image.flatMap { CoreImageProcessor.shared.analyzePhotoTelemetry(for: $0) } : nil

        // PASS 2: Vision-Aware (or Text Fallback) Base Gemma 4 (`setLoRAEnabled(false)`)
        let usedVision = (visionCGImage != nil)
        let (fallbackRaw, fbPromptTok, fbGenTok): (String, Int, Int) = try await container.perform { context in
            context.model.setLoRAEnabled(false)
            let modeDirective = allowGenerative
                ? ""
                : "\nIMPORTANT: Generative AI editing is disabled for this request. Do NOT output GENERATIVE; approximate using Core Image filter instructions only."
            let userInput: UserInput
            if let visionCGImage {
                let ciImage = CIImage(cgImage: visionCGImage)
                let promptWithStats = photoTelemetry.map { "\($0)\nUser request: \(cleanPrompt)" } ?? "User request: \(cleanPrompt)"
                userInput = UserInput(
                    chat: [
                        .system(Self.visionIntentSystemPrompt + modeDirective),
                        .user(promptWithStats, images: [.ciImage(ciImage)])
                    ],
                    processing: UserInput.Processing(resize: CGSize(width: 512, height: 512)),
                    additionalContext: ["enable_thinking": false]
                )
            } else {
                userInput = UserInput(
                    chat: [
                        .system(Self.intentSystemPrompt + modeDirective),
                        .user(cleanPrompt)
                    ],
                    additionalContext: ["enable_thinking": false]
                )
            }
            let lmInput = try await context.processor.prepare(input: userInput)
            let params = GenerateParameters(maxTokens: 128, temperature: 0.0)
            let ticket = Self.activeWiredTicket()
            let stream = try generate(input: lmInput, parameters: params, context: context, wiredMemoryTicket: ticket)
            var output = ""
            var promptT = 0
            var genT = 0
            for await event in stream {
                switch event {
                case .chunk(let text):
                    output += text
                case .info(let info):
                    promptT += info.promptTokenCount
                    genT += info.generationTokenCount
                default:
                    break
                }
            }
            return (output, promptT, genT)
        }
        totalPromptTokens += fbPromptTok
        totalGenTokens += fbGenTok

        let (parsedGenPrompt, atomicLines) = Self.parseStep1IntentLinesWithRouting(
            rawOutput: fallbackRaw,
            originalPrompt: cleanPrompt,
            allowGenerative: allowGenerative
        )

        // Pure generative route discovered by Pass 2 Base Gemma
        if let genPrompt = parsedGenPrompt, atomicLines == nil {
            let escaped = genPrompt.replacingOccurrences(of: "\"", with: "\\\"")
            let json = "[{\"filterName\":\"GenerativeEdit\",\"target\":\"full\",\"parameters\":{\"prompt\":\"\(escaped)\"}}]"
            let intentDesc = usedVision ? "Vision Router: Generative AI Edit" : "Router: Generative AI Edit"
            return EditPlan(
                plannedTasks: ["\(genPrompt) (gen)"],
                generativePrompt: genPrompt,
                filterSteps: [],
                rawJSON: json,
                translatedIntent: intentDesc,
                replacesActiveStack: false,
                llmLatencySec: Date().timeIntervalSince(llmStart),
                promptTokenCount: totalPromptTokens > 0 ? totalPromptTokens : nil,
                generationTokenCount: totalGenTokens > 0 ? totalGenTokens : nil
            )
        }

        let compileInputs = atomicLines ?? [cleanPrompt]
        let translatedIntentDisplay: String?
        if let atomicLines {
            let joined = atomicLines.joined(separator: " · ")
            if parsedGenPrompt != nil {
                translatedIntentDisplay = (usedVision ? "Vision Hybrid: " : "Hybrid: ") + "AI Edit + " + joined
            } else {
                translatedIntentDisplay = usedVision ? "Vision: \(joined)" : joined
            }
        } else {
            translatedIntentDisplay = nil
        }

        // Compile atomic lines with CoreImage LoRA + GPU Token-Trie constrained decoding.
        // Detect explicit region targets ("face", "background", "subject", "top") per line so targets are NEVER
        // silently collapsed to "full" during joint compilation or non-canonical Vision phrasings.
        let lineTargets: [String?] = compileInputs.map { Self.explicitTargetScope(forLine: $0) }
        let requiredNonFullTargets = Set(lineTargets.compactMap { $0 })
        let allLinesScopedToRegions = !compileInputs.isEmpty && lineTargets.allSatisfy { $0 != nil }

        let (compiledSteps, compilePromptTok, compileGenTok): ([FilterStep], Int, Int) = try await container.perform { context in
            context.model.setLoRAEnabled(true)
            let components = Self.makeGenerationComponents(tries: baseTries)
            let params = GenerateParameters(maxTokens: 448, temperature: 0.0)
            let ticket = Self.activeWiredTicket()
            var promptT = 0
            var genT = 0

            // Fast single-pass joint compilation only when all requested region targets survive intact
            if compileInputs.count >= 2 {
                let jointPrompt = compileInputs.joined(separator: ". ") + "."
                let userInput = UserInput(
                    chat: [
                        .system(Self.plannerSystemPrompt),
                        .user(jointPrompt)
                    ],
                    additionalContext: ["enable_thinking": false]
                )
                let lmInput = try await context.processor.prepare(input: userInput)
                let (effectiveInput, activeCache, activeState) = Self.applyPrefixCacheIfEligible(
                    lmInput: lmInput,
                    prefixCache: prefixEntry
                )
                let jointResult = try await Self.collectGeneratedText(
                    input: effectiveInput,
                    cache: activeCache,
                    state: activeState,
                    parameters: params,
                    context: context,
                    components: components,
                    wiredMemoryTicket: ticket
                )
                promptT += jointResult.promptTokens
                genT += jointResult.genTokens
                let jointSteps = Self.decodeAndMergeSteps(from: [jointResult.text])
                let emittedTargets = Set(jointSteps.map(\.target))
                let preservedAllTargets = requiredNonFullTargets.isSubset(of: emittedTargets)
                let leakedFullWhenRegionOnly = allLinesScopedToRegions && emittedTargets.contains("full")
                if jointSteps.count >= max(2, compileInputs.count - 1)
                    && preservedAllTargets
                    && !leakedFullWhenRegionOnly {
                    return (jointSteps, promptT, genT)
                }
            }

            // Per-line compilation with line-level target fidelity enforcement
            var perLineTagged: [(raw: String, enforcedTarget: String?)] = []
            for (idx, line) in compileInputs.enumerated() {
                let userInput = UserInput(
                    chat: [
                        .system(Self.plannerSystemPrompt),
                        .user(line)
                    ],
                    additionalContext: ["enable_thinking": false]
                )
                let lmInput = try await context.processor.prepare(input: userInput)
                let (effectiveInput, activeCache, activeState) = Self.applyPrefixCacheIfEligible(
                    lmInput: lmInput,
                    prefixCache: prefixEntry
                )
                let lineResult = try await Self.collectGeneratedText(
                    input: effectiveInput,
                    cache: activeCache,
                    state: activeState,
                    parameters: params,
                    context: context,
                    components: components,
                    wiredMemoryTicket: ticket
                )
                promptT += lineResult.promptTokens
                genT += lineResult.genTokens
                perLineTagged.append((lineResult.text, lineTargets[idx]))
            }
            return (Self.decodeAndMergeStepsWithTargetEnforcement(from: perLineTagged), promptT, genT)
        }
        totalPromptTokens += compilePromptTok
        totalGenTokens += compileGenTok

        let mergedSteps = compiledSteps
        guard parsedGenPrompt != nil || !mergedSteps.isEmpty else {
            throw GemmaServiceError.invalidJSONResponse(
                "Prompt: \"\(cleanPrompt)\" | Direct: \(directRaw) | Fallback Intent: \(translatedIntentDisplay ?? "none")"
            )
        }

        let finalRawJSON = Self.encodeCleanJSON(steps: mergedSteps, fallback: "[]")
        let fallbackTasks = (parsedGenPrompt.map { ["\($0) (gen)"] } ?? []) + (atomicLines ?? [])
        return EditPlan(
            plannedTasks: fallbackTasks,
            generativePrompt: parsedGenPrompt,
            filterSteps: mergedSteps,
            rawJSON: finalRawJSON,
            translatedIntent: translatedIntentDisplay,
            replacesActiveStack: false,
            llmLatencySec: Date().timeIntervalSince(llmStart),
            promptTokenCount: totalPromptTokens > 0 ? totalPromptTokens : nil,
            generationTokenCount: totalGenTokens > 0 ? totalGenTokens : nil
        )
    }

    /// Public read-only access to PromptRoom's canonical planner system prompt so alternate cloud planners
    /// can emit the exact same `{"steps":[...]}` schema and reuse `parseAndValidateEditPlan(...)`.
    public nonisolated static var sharedPlannerSystemPrompt: String {
        plannerSystemPrompt
    }

    /// Validates, clamps, and normalizes a raw `{"steps":[...]}` (or `[...]`) planner JSON response into a verified `EditPlan`.
    /// Shared across on-device Gemma and any external/cloud `EditPlanner` backend.
    public nonisolated static func parseAndValidateEditPlan(
        rawJSON: String,
        prompt: String = "",
        allowGenerative: Bool = true,
        availableLayerTargets: [String] = [],
        replacesActiveStack: Bool = false,
        translatedIntent: String? = nil,
        llmLatencySec: Double? = nil,
        promptTokenCount: Int? = nil,
        generationTokenCount: Int? = nil
    ) -> EditPlan? {
        let baseStaticTargets: Set<String> = Set(
            ["full", "subject", "background", "face", "top"] + MetalFilterEngine.gpuMaskTargets
        )
        let embeddedTargets = extractEmbeddedDynamicTargets(from: prompt)
        let dynamicTargets = Set(availableLayerTargets + embeddedTargets)
            .filter { $0 == "region" || $0.hasPrefix("depth:") || $0.hasPrefix("object:") }
        let validTargets = baseStaticTargets.union(dynamicTargets)

        guard let validated = validateStrictDirectPlan(
            raw: rawJSON,
            validTargets: validTargets,
            prompt: prompt,
            allowGenerative: allowGenerative
        ) else {
            return nil
        }

        let cleanJSON = encodeCleanJSON(steps: validated.filterSteps, fallback: rawJSON)
        return EditPlan(
            plannedTasks: validated.plannedTasks,
            generativePrompt: validated.generativePrompt,
            filterSteps: validated.filterSteps,
            rawJSON: cleanJSON,
            translatedIntent: translatedIntent,
            replacesActiveStack: replacesActiveStack,
            llmLatencySec: llmLatencySec,
            promptTokenCount: promptTokenCount,
            generationTokenCount: generationTokenCount
        )
    }

    /// Parses either v5 `{"tasks":[...],"steps":[...]}` or legacy `[...]` payloads cleanly.
    private static func decodePlannedPayload(from raw: String) -> (tasks: [String], actions: [RawPlannedAction])? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let objStart = trimmed.firstIndex(of: "{"),
           let objEnd = trimmed.lastIndex(of: "}"),
           objStart <= objEnd,
           let objData = String(trimmed[objStart...objEnd]).data(using: .utf8),
           let env = try? JSONDecoder().decode(V5ScratchpadEnvelope.self, from: objData),
           !env.steps.isEmpty {
            return (env.tasks ?? [], env.steps)
        }
        let extracted = extractJSONArray(from: trimmed)
        if let data = extracted.data(using: .utf8),
           let arr = try? JSONDecoder().decode([RawPlannedAction].self, from: data),
           !arr.isEmpty {
            return ([], arr)
        }
        return nil
    }

    /// Strict validator for Pass 1 (Unified Direct LoRA): succeeds ONLY if JSON parses cleanly, is non-empty,
    /// and EVERY action is either a valid `"GenerativeEdit"` (when `allowGenerative == true`) with a non-empty `"prompt"`
    /// OR a verified visual single-image Core Image filter with a valid target scope and valid parameters.
    private static func validateStrictDirectPlan(
        raw: String,
        validTargets: Set<String>,
        prompt: String = "",
        allowGenerative: Bool = true
    ) -> (plannedTasks: [String], generativePrompt: String?, filterSteps: [FilterStep])? {
        guard let parsed = decodePlannedPayload(from: raw) else {
            return nil
        }
        let decoded = parsed.actions

        // Anti-collapse guardrail: never allow an unrequested lone CIPhotoEffectProcess
        if decoded.count == 1,
           decoded[0].filterName == "CIPhotoEffectProcess",
           !prompt.isEmpty {
            let lower = prompt.lowercased()
            let explicitProcess = ["process", "cross-process", "cross process", "retro", "cool film", "ciphotoeffectprocess"]
                .contains { lower.contains($0) }
            if !explicitProcess {
                return nil
            }
        }

        var generativePrompts: [String] = []
        var mergedSteps: [FilterStep] = []
        var seenIndexByKey: [String: Int] = [:]

        for action in decoded {
            if action.filterName == "GenerativeEdit" {
                guard allowGenerative,
                      let gp = action.stringParameters["prompt"]?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !gp.isEmpty else {
                    return nil
                }
                generativePrompts.append(gp)
                continue
            }

            guard validTargets.contains(action.target),
                  let canonical = CoreImageProcessor.shared.resolveCanonicalFilterName(action.filterName),
                  !excludedFilterPatterns.contains(where: { canonical.contains($0) }) else {
                return nil
            }

            var combinedParams = action.scalarParameters
            for (sk, sv) in action.stringParameters {
                combinedParams[sk] = .string(sv)
            }
            let rawStep = FilterStep(
                filterName: action.filterName,
                target: action.target,
                parameters: combinedParams,
                isEnabled: true
            )
            let (cleanedStep, _) = CoreImageProcessor.shared.validateStepSchema(rawStep)
            if !rawStep.parameters.isEmpty && cleanedStep.parameters.isEmpty {
                return nil
            }

            let channelKey = cleanedStep.filterName == "HSLAdjust"
                ? "|\(cleanedStep.parameters["channel"]?.stringValue ?? "")"
                : ""
            let dedupKey = "\(cleanedStep.filterName)|\(cleanedStep.target)\(channelKey)"
            if let existingIdx = seenIndexByKey[dedupKey] {
                for (k, v) in cleanedStep.parameters {
                    let isDefault = CoreImageProcessor.shared.isIdentityDefault(
                        filterName: cleanedStep.filterName,
                        parameterKey: k,
                        value: v
                    )
                    if !isDefault || mergedSteps[existingIdx].parameters[k] == nil {
                        mergedSteps[existingIdx].parameters[k] = v
                    }
                }
            } else {
                seenIndexByKey[dedupKey] = mergedSteps.count
                mergedSteps.append(cleanedStep)
            }
        }

        let combinedGenPrompt = generativePrompts.isEmpty ? nil : generativePrompts.joined(separator: ". ")
        if combinedGenPrompt == nil && mergedSteps.isEmpty {
            return nil
        }
        let resolvedTasks: [String]
        if parsed.tasks.isEmpty {
            resolvedTasks = generativePrompts.map { "\($0) (gen)" } + mergedSteps.map { "\($0.filterName) (\($0.target))" }
        } else {
            resolvedTasks = parsed.tasks
        }
        return (resolvedTasks, combinedGenPrompt, mergedSteps)
    }

    private static func decodeAndMergeSteps(from rawResponses: [String]) -> [FilterStep] {
        decodeAndMergeStepsWithTargetEnforcement(from: rawResponses.map { ($0, nil) })
    }

    /// Decodes per-line Core Image filter arrays, enforcing an explicit line target when a line clearly
    /// scoped its request (e.g., "on subject", "background", "face", "sky") but the step defaulted to `"full"`.
    private static func decodeAndMergeStepsWithTargetEnforcement(
        from taggedResponses: [(raw: String, enforcedTarget: String?)]
    ) -> [FilterStep] {
        var mergedSteps: [FilterStep] = []
        var seenIndexByKey: [String: Int] = [:]

        for (raw, enforcedTarget) in taggedResponses {
            guard let parsed = decodePlannedPayload(from: raw) else {
                continue
            }
            let decoded: [FilterStep] = parsed.actions.compactMap { action in
                guard action.filterName != "GenerativeEdit" else { return nil }
                var combinedParams = action.scalarParameters
                for (sk, sv) in action.stringParameters {
                    combinedParams[sk] = .string(sv)
                }
                return FilterStep(
                    filterName: action.filterName,
                    target: action.target,
                    parameters: combinedParams,
                    isEnabled: true
                )
            }

            for step in decoded {
                if let canonical = CoreImageProcessor.shared.resolveCanonicalFilterName(step.filterName),
                   !excludedFilterPatterns.contains(where: { canonical.contains($0) }) {
                    let resolvedTarget: String
                    if let enforcedTarget, step.target == "full" {
                        resolvedTarget = enforcedTarget
                    } else {
                        resolvedTarget = step.target
                    }
                    let adjusted = FilterStep(
                        id: step.id,
                        filterName: step.filterName,
                        target: resolvedTarget,
                        parameters: step.parameters,
                        isEnabled: step.isEnabled
                    )
                    let (cleanedStep, _) = CoreImageProcessor.shared.validateStepSchema(adjusted)
                    let channelKey = cleanedStep.filterName == "HSLAdjust"
                        ? "::\(cleanedStep.parameters["channel"]?.stringValue ?? "reds")"
                        : ""
                    let dedupKey = "\(cleanedStep.filterName)::\(cleanedStep.target)\(channelKey)"
                    if let existingIdx = seenIndexByKey[dedupKey] {
                        for (k, v) in cleanedStep.parameters {
                            let isDefault = CoreImageProcessor.shared.isIdentityDefault(
                                filterName: cleanedStep.filterName,
                                parameterKey: k,
                                value: v
                            )
                            if !isDefault || mergedSteps[existingIdx].parameters[k] == nil {
                                mergedSteps[existingIdx].parameters[k] = v
                            }
                        }
                    } else {
                        seenIndexByKey[dedupKey] = mergedSteps.count
                        mergedSteps.append(cleanedStep)
                    }
                }
            }
        }

        return mergedSteps
    }

    /// Detects an explicit single-region target scope mentioned in an atomic instruction line.
    /// Priority: `"face"` (more specific than `"subject"`) > `"background"` > `"subject"` > `"top"` (sky).
    private static func explicitTargetScope(forLine line: String) -> String? {
        let lower = line.lowercased()
        let hasFace = lower.range(of: #"\b(face|faces|skin)\b"#, options: .regularExpression) != nil
        let hasBackground = lower.range(of: #"\b(background|backdrop|behind)\b"#, options: .regularExpression) != nil
        let hasSubject = lower.range(of: #"\b(subject|foreground|person|woman|man|dog|cat|pet)\b"#, options: .regularExpression) != nil
        let hasTopSky = lower.range(of: #"\b(sky|top sky|upper sky|top of the frame|top half)\b"#, options: .regularExpression) != nil

        // If a single line mentions multiple distinct scopes (e.g. "subject's face"), face wins over subject;
        // if it mentions both background and subject/face, don't force a single scope.
        if hasFace && !hasBackground { return "face" }
        if hasBackground && !hasFace && !hasSubject { return "background" }
        if hasSubject && !hasBackground && !hasFace { return "subject" }
        if hasTopSky && !hasBackground && !hasSubject && !hasFace { return "top" }
        return nil
    }

    private static func encodeCleanJSON(steps: [FilterStep], fallback: String) -> String {
        if let encoded = try? JSONEncoder().encode(steps),
           let jsonStr = String(data: encoded, encoding: .utf8) {
            return jsonStr
        }
        return fallback
    }

    // MARK: - Helpers (Path Resolution, Intent Parsing, Trie Compilation)

    private static func resolveLocalBaseModelDirectory(profile: GemmaRuntimeProfile, devRoot: String?) -> URL? {
        let fm = FileManager.default
        var candidates: [URL] = []

        if let overrideDir = profile.localBaseModelDirectoryOverride {
            candidates.append(overrideDir)
        }
        if let resURL = Bundle.main.resourceURL {
            candidates.append(resURL.appendingPathComponent(profile.bundledModelSubpath, isDirectory: true))
        }
        if let devRoot, !devRoot.isEmpty {
            let folderName = URL(fileURLWithPath: profile.bundledModelSubpath).lastPathComponent
            candidates.append(URL(fileURLWithPath: "\(devRoot)/models/base/\(folderName)", isDirectory: true))
        }

        for dir in candidates {
            let config = dir.appendingPathComponent("config.json").path
            let weights = dir.appendingPathComponent("model.safetensors").path
            let index = dir.appendingPathComponent("model.safetensors.index.json").path
            if fm.fileExists(atPath: config) && (fm.fileExists(atPath: weights) || fm.fileExists(atPath: index)) {
                return dir
            }
        }
        return nil
    }

    private static func resolveAdapterDirectory(profile: GemmaRuntimeProfile, devRoot: String?) -> URL? {
        let fm = FileManager.default
        var candidates: [URL] = []

        if let overrideDir = profile.adapterDirectoryOverride {
            candidates.append(overrideDir)
        }
        if let resURL = Bundle.main.resourceURL {
            candidates.append(resURL.appendingPathComponent("CoreImageAdapter", isDirectory: true))
        }
        if let devRoot, !devRoot.isEmpty {
            candidates.append(URL(fileURLWithPath: "\(devRoot)/Resources/CoreImageAdapter", isDirectory: true))
            candidates.append(URL(fileURLWithPath: "\(devRoot)/macApp/Resources/CoreImageAdapter", isDirectory: true))
        }

        for dir in candidates {
            let weights = dir.appendingPathComponent("adapters.safetensors").path
            let config = dir.appendingPathComponent("adapter_config.json").path
            if fm.fileExists(atPath: weights) && fm.fileExists(atPath: config) {
                return dir
            }
        }
        return nil
    }

    private static func loadVisualSingleImageFilterNames(devRoot: String?) -> [String] {
        let customForV9 = MetalFilterEngine.customFilterNames + ["GenerativeEdit"]
        if let url = PromptRoomCoreResources.unifiedCatalogURL(devRoot: devRoot),
           let data = try? Data(contentsOf: url),
           let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let filters = root["filters"] as? [[String: Any]] {
            let names = filters.compactMap { entry -> String? in
                guard let takesInput = entry["takesInputImage"] as? Bool, takesInput,
                      let name = entry["filterName"] as? String,
                      CoreImageProcessor.validFilterNames.contains(name) else { return nil }
                if excludedFilterPatterns.contains(where: { name.contains($0) }) { return nil }
                return name
            }.sorted()
            if !names.isEmpty {
                return Array(Set(names + customForV9)).sorted()
            }
        }

        // Runtime fallback directly from Apple Core Image if catalog JSON isn't present
        let runtimeNames = CIFilter.filterNames(inCategory: nil).filter { name in
            guard let f = CIFilter(name: name), f.inputKeys.contains(kCIInputImageKey) else { return false }
            return !excludedFilterPatterns.contains(where: { name.contains($0) })
        }
        return Array(Set(runtimeNames + customForV9)).sorted()
    }

    private static func compileSchemaTries(
        tokenizer: any MLXLMCommon.Tokenizer,
        validFilterNames: [String]
    ) -> CompiledSchemaTries? {
        let endQuoteComma = tokenizer.encode(text: "\",\"", addSpecialTokens: false)
        let quoteEncoded = tokenizer.encode(text: "\"", addSpecialTokens: false)
        let quoteCloseEncoded = tokenizer.encode(text: "\"}}", addSpecialTokens: false)
        let filterPrefix = tokenizer.encode(text: "filterName\":\"", addSpecialTokens: false)
        let targetPrefix = tokenizer.encode(text: "target\":\"", addSpecialTokens: false)
        let paramOpenPrefix = tokenizer.encode(text: "parameters\":{\"", addSpecialTokens: false)
        let paramNextKey = tokenizer.encode(text: ",\"", addSpecialTokens: false)
        let paramKeyEnd = tokenizer.encode(text: "\":", addSpecialTokens: false)
        let paramStringKeyEnd = tokenizer.encode(text: "\":\"", addSpecialTokens: false)
        let channelPrefixTokens = tokenizer.encode(text: "channel\":\"", addSpecialTokens: false)
        let channelPrefixAltTokens = tokenizer.encode(text: "channel\":", addSpecialTokens: false) + quoteEncoded
        let lutPrefixTokens = tokenizer.encode(text: "lut\":\"", addSpecialTokens: false)
        let lutPrefixAltTokens = tokenizer.encode(text: "lut\":", addSpecialTokens: false) + quoteEncoded
        guard let endToken = endQuoteComma.first, !filterPrefix.isEmpty, !targetPrefix.isEmpty else {
            return nil
        }

        let quoteTok = quoteEncoded.count == 1 ? quoteEncoded[0] : nil
        let keyEndTok = paramKeyEnd.count == 1 ? paramKeyEnd[0] : nil
        let stringKeyEndTok = paramStringKeyEnd.count == 1 ? paramStringKeyEnd[0] : nil

        let filterTrie = TokenTrieNode()
        var paramTriesByFilter: [String: TokenTrieNode] = [:]

        for name in validFilterNames {
            let nameToks = tokenizer.encode(text: name, addSpecialTokens: false)
            filterTrie.insert(nameToks, terminalValue: name)
            filterTrie.insert(nameToks + [endToken])

            if let keyEndTok {
                let pTrie = TokenTrieNode()
                let validKeys = name == "GenerativeEdit"
                    ? ["prompt"]
                    : CoreImageProcessor.shared.validParameterKeys(forFilterNamed: name)
                for key in validKeys {
                    let kToks = tokenizer.encode(text: key, addSpecialTokens: false)
                    guard !kToks.isEmpty else { continue }
                    pTrie.insert(kToks + [keyEndTok])
                    if (key == "channel" || key == "lut" || key == "prompt"), let stringKeyEndTok {
                        pTrie.insert(kToks + [stringKeyEndTok])
                    }
                }
                pTrie.finalizeIndices()
                paramTriesByFilter[name] = pTrie
            }
        }
        filterTrie.finalizeIndices()

        let targetTrie = TokenTrieNode()
        for scope in (["full", "subject", "background", "face", "top"] + MetalFilterEngine.gpuMaskTargets) {
            let tokens = tokenizer.encode(text: scope, addSpecialTokens: false) + [endToken]
            targetTrie.insert(tokens)
        }
        targetTrie.finalizeIndices()

        let hslChannelTrie = TokenTrieNode()
        for ch in ["reds", "oranges", "yellows", "greens", "cyans", "blues", "purples", "magentas"] {
            let cToks = tokenizer.encode(text: ch, addSpecialTokens: false)
            hslChannelTrie.insert(cToks + [endToken])
            if !quoteCloseEncoded.isEmpty {
                hslChannelTrie.insert(cToks + quoteCloseEncoded)
            }
            if let quoteTok {
                hslChannelTrie.insert(cToks + [quoteTok])
            }
        }
        hslChannelTrie.finalizeIndices()

        let lutValueTrie = TokenTrieNode()
        for lut in MetalFilterEngine.lutNames {
            let lToks = tokenizer.encode(text: lut, addSpecialTokens: false)
            lutValueTrie.insert(lToks + [endToken])
            if !quoteCloseEncoded.isEmpty {
                lutValueTrie.insert(lToks + quoteCloseEncoded)
            }
            if let quoteTok {
                lutValueTrie.insert(lToks + [quoteTok])
            }
        }
        lutValueTrie.finalizeIndices()

        var closeTokens: Set<Int> = []
        for s in ["}", "}}", "}}]", "}},{", "}},{\""] {
            for t in tokenizer.encode(text: s, addSpecialTokens: false) {
                if tokenizer.decode(tokenIds: [t], skipSpecialTokens: false).contains("}") {
                    closeTokens.insert(t)
                }
            }
        }
        var enumCloseTokens = closeTokens
        enumCloseTokens.insert(endToken)
        if let quoteTok {
            enumCloseTokens.insert(quoteTok)
        }

        return CompiledSchemaTries(
            filterTrie: filterTrie,
            targetTrie: targetTrie,
            paramTriesByFilter: paramTriesByFilter,
            hslChannelTrie: hslChannelTrie,
            lutValueTrie: lutValueTrie,
            filterPrefix: filterPrefix,
            targetPrefix: targetPrefix,
            endQuoteCommaToken: endToken,
            quoteToken: quoteTok,
            paramOpenPrefix: paramOpenPrefix,
            paramNextKeyToken: paramNextKey.count == 1 ? paramNextKey[0] : nil,
            paramKeyEndToken: keyEndTok,
            paramStringKeyEndToken: stringKeyEndTok,
            channelPrefixTokens: channelPrefixTokens,
            channelPrefixAltTokens: channelPrefixAltTokens,
            lutPrefixTokens: lutPrefixTokens,
            lutPrefixAltTokens: lutPrefixAltTokens,
            paramCloseTokens: closeTokens,
            enumCloseTokens: enumCloseTokens,
            penaltyCache: PenaltyBufferCache()
        )
    }

    /// Parses Step 2 Base Gemma output supporting optional `GENERATIVE: <prompt>` routing alongside atomic Core Image lines.
    private static func parseStep1IntentLinesWithRouting(
        rawOutput: String,
        originalPrompt: String,
        allowGenerative: Bool
    ) -> (generativePrompt: String?, atomicLines: [String]?) {
        var cleaned = rawOutput
        if let range = cleaned.range(of: "<channel|>", options: .backwards) {
            cleaned = String(cleaned[range.upperBound...])
        }
        cleaned = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.lowercased().hasPrefix("output:") {
            cleaned = String(cleaned.dropFirst("output:".count)).trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let upper = cleaned.uppercased()
        if upper == "DIRECT" || upper.hasPrefix("DIRECT\n") || upper.hasPrefix("DIRECT.") || upper.hasPrefix("DIRECT ") {
            return (nil, nil)
        }

        var generativePrompt: String?
        var filterLines: [String] = []

        for rawLine in cleaned.components(separatedBy: .newlines) {
            var s = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if let matchRange = s.range(of: #"^(\d+[\.\)]\s*|[-*•]\s*)"#, options: .regularExpression) {
                s.removeSubrange(matchRange)
            }
            let trimmedLine = s.trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
            guard !trimmedLine.isEmpty && trimmedLine.uppercased() != "DIRECT" else { continue }

            if trimmedLine.uppercased().hasPrefix("GENERATIVE:") {
                if allowGenerative {
                    let body = String(trimmedLine.dropFirst("GENERATIVE:".count))
                        .trimmingCharacters(in: CharacterSet(charactersIn: "\"' ."))
                    if !body.isEmpty {
                        generativePrompt = body
                    }
                }
                continue
            }

            let cleanedFilter = trimmedLine.trimmingCharacters(in: CharacterSet(charactersIn: "\"' ."))
            let lowerFilter = cleanedFilter.lowercased()
            // Drop no-op preservation lines emitted by Vision (e.g. "keep subject in color", "leave background unchanged")
            let isNoOpPreservation = lowerFilter.hasPrefix("keep ")
                || lowerFilter.hasPrefix("leave ")
                || lowerFilter.hasPrefix("preserve ")
                || lowerFilter.hasPrefix("do not ")
                || lowerFilter.hasPrefix("don't ")
            if !cleanedFilter.isEmpty && !isNoOpPreservation {
                filterLines.append(cleanedFilter)
            }
        }

        if let generativePrompt {
            let finalLines = filterLines.isEmpty ? nil : Array(filterLines.prefix(4))
            return (generativePrompt, finalLines)
        }

        guard !filterLines.isEmpty else {
            return (nil, nil)
        }

        if filterLines.count == 1 && filterLines[0].caseInsensitiveCompare(originalPrompt) == .orderedSame {
            return (nil, nil)
        }

        return (nil, Array(filterLines.prefix(4)))
    }

    /// Extracts the `[...]` JSON array substring from the model output.
    private static func extractJSONArray(from raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let start = trimmed.firstIndex(of: "["),
           let end = trimmed.lastIndex(of: "]"),
           start <= end {
            return String(trimmed[start...end])
        }
        return trimmed
    }
}
