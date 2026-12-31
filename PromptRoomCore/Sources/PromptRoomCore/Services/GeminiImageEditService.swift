import CoreImage
import Foundation
import ImageIO
import Security
import UniformTypeIdentifiers

// MARK: - Provider Protocol (Clean Abstraction for BYOK Gemini or Future Firebase AI Logic)

public struct GenerativeEditResult: @unchecked Sendable {
    public let image: CIImage
    public let width: Int
    public let height: Int
    public let modelName: String
    public let responseText: String?

    public init(image: CIImage, width: Int, height: Int, modelName: String, responseText: String?) {
        self.image = image
        self.width = width
        self.height = height
        self.modelName = modelName
        self.responseText = responseText
    }
}

public struct DepthMapResult: @unchecked Sendable {
    public let rawDepthImage: CIImage
    public let width: Int
    public let height: Int
    public let modelName: String
    public let elapsedSec: Double

    public init(rawDepthImage: CIImage, width: Int, height: Int, modelName: String, elapsedSec: Double) {
        self.rawDepthImage = rawDepthImage
        self.width = width
        self.height = height
        self.modelName = modelName
        self.elapsedSec = elapsedSec
    }
}

public struct ObjectSegmentationEntry: Sendable {
    public let id: String
    public let label: String
    public let hexColor: String
    public let r: Float
    public let g: Float
    public let b: Float

    public init(id: String, label: String, hexColor: String, r: Float, g: Float, b: Float) {
        self.id = id
        self.label = label
        self.hexColor = hexColor
        self.r = r
        self.g = g
        self.b = b
    }
}

public struct ObjectDetectionResult: @unchecked Sendable {
    public let rawSegmentationImage: CIImage
    public let entries: [ObjectSegmentationEntry]
    public let width: Int
    public let height: Int
    public let modelName: String
    public let elapsedSec: Double

    public init(
        rawSegmentationImage: CIImage,
        entries: [ObjectSegmentationEntry],
        width: Int,
        height: Int,
        modelName: String,
        elapsedSec: Double
    ) {
        self.rawSegmentationImage = rawSegmentationImage
        self.entries = entries
        self.width = width
        self.height = height
        self.modelName = modelName
        self.elapsedSec = elapsedSec
    }
}

public struct SingleObjectMaskResult: @unchecked Sendable {
    public let rawMaskImage: CIImage
    public let label: String
    public let width: Int
    public let height: Int
    public let modelName: String
    public let elapsedSec: Double

    public init(rawMaskImage: CIImage, label: String, width: Int, height: Int, modelName: String, elapsedSec: Double) {
        self.rawMaskImage = rawMaskImage
        self.label = label
        self.width = width
        self.height = height
        self.modelName = modelName
        self.elapsedSec = elapsedSec
    }
}

public protocol GenerativeImageEditProvider: Sendable {
    func editImage(
        _ image: CIImage,
        prompt: String,
        model: String?,
        maskGuideImage: CIImage?,
        maskDescription: String?,
        maskIsInverted: Bool
    ) async throws -> GenerativeEditResult
    func generateImage(prompt: String, aspectRatio: String?, model: String?) async throws -> GenerativeEditResult
}

/// Pluggable segmentation/depth provider (implemented by `GeminiImageEditService`; allows private hosts
/// to insert native iPhone depth maps or metered proxy backends without duplicating parsing logic).
public protocol SceneLayerProvider: Sendable {
    func fetchDepthMap(for image: CIImage, model: String?) async throws -> DepthMapResult
    func detectObjectLayers(for image: CIImage, model: String?) async throws -> ObjectDetectionResult
    func fetchSingleObjectMask(for image: CIImage, objectPrompt: String, model: String?) async throws -> SingleObjectMaskResult
}

/// Identifies the Nano Banana 3 operation being dispatched over a `GeminiRequestTransport`.
public enum GeminiOperationKind: String, Sendable {
    case editImage
    case generateImage
    case depthMap
    case detectObjectLayers
    case singleObjectMask
}

/// Pluggable HTTP transport for Gemini `generateContent` calls.
/// Default `DirectBYOKGeminiTransport` sends directly to `generativelanguage.googleapis.com` using the user's BYOK key.
/// External apps can supply a custom transport (e.g., managed proxy, App Attest, or custom auth) while reusing all shared NB3 logic.
public protocol GeminiRequestTransport: Sendable {
    func sendGenerateContent(
        model: String,
        operation: GeminiOperationKind,
        payloadData: Data,
        timeoutInterval: TimeInterval
    ) async throws -> (Data, HTTPURLResponse)
}

/// Default direct BYOK transport calling Google's Gemini REST API with `GeminiSettingsStore.loadAPIKey()`.
public struct DirectBYOKGeminiTransport: GeminiRequestTransport {
    private let apiKeyProvider: @Sendable () -> String?

    public init(apiKeyProvider: @escaping @Sendable () -> String? = { GeminiSettingsStore.loadAPIKey() }) {
        self.apiKeyProvider = apiKeyProvider
    }

    private static let apiClientHeaderValue: String = {
        let version = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedVersion = (version?.isEmpty == false) ? version! : "1.0"
        #if os(iOS)
        return "promptroom-ios/\(resolvedVersion)"
        #else
        return "promptroom-macos/\(resolvedVersion)"
        #endif
    }()

    public func sendGenerateContent(
        model: String,
        operation: GeminiOperationKind,
        payloadData: Data,
        timeoutInterval: TimeInterval
    ) async throws -> (Data, HTTPURLResponse) {
        guard let apiKey = apiKeyProvider(), !apiKey.isEmpty else {
            throw GeminiEditError.missingAPIKey
        }
        guard let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(model):generateContent") else {
            throw GeminiEditError.invalidResponse("Invalid Gemini model name: \(model)")
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = timeoutInterval
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        request.setValue(Self.apiClientHeaderValue, forHTTPHeaderField: "x-goog-api-client")
        request.httpBody = payloadData

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await URLSession.shared.data(for: request)
        } catch {
            throw GeminiEditError.networkUnavailable(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else {
            throw GeminiEditError.invalidResponse("Non-HTTP response")
        }
        return (data, http)
    }
}

public enum GeminiEditError: LocalizedError {
    case missingAPIKey
    case imageEncodingFailed
    case invalidResponse(String)
    case httpError(statusCode: Int, message: String)
    case noImageReturned(text: String?)
    case networkUnavailable(String)

    public var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            return "No Gemini API key configured. Click 'Gemini Key' in the toolbar to add your BYOK Gemini API key."
        case .imageEncodingFailed:
            return "Failed to encode the current photograph for Gemini image editing."
        case .invalidResponse(let detail):
            return "Unexpected response from Gemini API: \(detail)"
        case .httpError(let code, let message):
            if code == 401 || code == 403 {
                return "Gemini API authentication failed (\(code)): \(message). Check your API key in Gemini Settings."
            }
            if code == 429 {
                return "Gemini API rate limit or quota exceeded (429): \(message)."
            }
            return "Gemini API error (\(code)): \(message)"
        case .noImageReturned(let text):
            if let text, !text.isEmpty {
                return "Gemini did not return an edited image: \(text)"
            }
            return "Gemini completed the request without returning an image."
        case .networkUnavailable(let detail):
            return "Could not reach Gemini API (check internet connection): \(detail)"
        }
    }
}

// MARK: - Cross-Platform Keychain & Settings Store (macOS Developer-ID / Ad-Hoc Safe + Native iOS Keychain)

public enum GeminiSettingsStore {
    /// Dedicated Keychain service created strictly by Developer-ID-signed PromptRoom builds (and all sandboxed iOS builds).
    /// Keeping this distinct from old ad-hoc macOS services avoids triggering legacy CDHash ACL password prompts at launch.
    private static let signedKeychainService = "com.promptroom.app.credentials"
    private static let legacyKeychainServices = ["com.promptroom.app", "com.ciimagetrain.CoreImageStudio"]
    private static let keychainAccount = "gemini_api_key"
    private static let modelKey = "gemini_selected_image_model"
    private static let customModelKey = "gemini_custom_image_model"
    private static let confirmCloudKey = "gemini_confirm_before_cloud_edit"

    private struct CredentialEnvelope: Codable {
        let geminiAPIKey: String
    }

    /// Returns `true` when the running app binary can safely use the system Keychain without ad-hoc ACL prompts.
    /// On iOS, apps always have a sandboxed Keychain access group; on macOS, checks for an Apple Developer Team ID.
    public static let hasStableDeveloperSignature: Bool = {
        #if os(macOS)
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let selfCode = code else {
            return false
        }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(selfCode, [], &staticCode) == errSecSuccess, let sCode = staticCode else {
            return false
        }
        var infoRef: CFDictionary?
        guard SecCodeCopySigningInformation(sCode, SecCSFlags(rawValue: kSecCSSigningInformation), &infoRef) == errSecSuccess,
              let info = infoRef as? [String: Any],
              let teamID = info[kSecCodeInfoTeamIdentifier as String] as? String,
              !teamID.isEmpty else {
            return false
        }
        return true
        #else
        return true
        #endif
    }()

    /// Private owner-only (`0600`) fallback file used only for unsigned/ad-hoc dev runs (or pre-migration).
    private static var credentialsFileURL: URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return appSupport
            .appendingPathComponent("PromptRoom", isDirectory: true)
            .appendingPathComponent("gemini_credentials.json")
    }

    /// Reads the BYOK Gemini API key silently:
    /// 1. On Developer-ID-signed builds: reads from our stable Keychain service (`com.promptroom.app.credentials`),
    ///    transparently migrating any `0600` local file into Keychain once.
    /// 2. On unsigned/ad-hoc dev builds: reads strictly from the `0600` local file (never triggers Keychain prompts).
    /// 3. Falls back to `GEMINI_API_KEY` env var for headless CLI tests.
    public static func loadAPIKey() -> String? {
        if hasStableDeveloperSignature {
            if let kcKey = readKeychain(service: signedKeychainService) {
                return kcKey
            }
            if let fileKey = readLocalFile() {
                if writeKeychain(fileKey, service: signedKeychainService) {
                    try? FileManager.default.removeItem(at: credentialsFileURL)
                }
                return fileKey
            }
        } else if let fileKey = readLocalFile() {
            return fileKey
        }

        if let envKey = ProcessInfo.processInfo.environment["GEMINI_API_KEY"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !envKey.isEmpty {
            return envKey
        }
        return nil
    }

    public static func hasAPIKey() -> Bool {
        loadAPIKey() != nil
    }

    @discardableResult
    public static func saveAPIKey(_ rawKey: String) -> Bool {
        let trimmed = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return deleteAPIKey()
        }

        if hasStableDeveloperSignature {
            let ok = writeKeychain(trimmed, service: signedKeychainService)
            if ok {
                try? FileManager.default.removeItem(at: credentialsFileURL)
                return true
            }
        }
        return writeLocalFile(trimmed)
    }

    @discardableResult
    public static func deleteAPIKey() -> Bool {
        var allOK = true
        if hasStableDeveloperSignature {
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: signedKeychainService,
                kSecAttrAccount as String: keychainAccount
            ]
            let status = SecItemDelete(query as CFDictionary)
            if status != errSecSuccess && status != errSecItemNotFound {
                allOK = false
            }
        }
        let fileURL = credentialsFileURL
        if FileManager.default.fileExists(atPath: fileURL.path) {
            do {
                try FileManager.default.removeItem(at: fileURL)
            } catch {
                allOK = false
            }
        }
        return allOK
    }

    /// Optional explicit one-time migration helper (triggered ONLY on user click in Settings, never on startup).
    /// Migrates any old ad-hoc Keychain entry into the new Developer-ID Keychain item and deletes the stale entries.
    @discardableResult
    public static func importKeyFromLegacyKeychain() -> Bool {
        for service in legacyKeychainServices {
            if let key = readKeychain(service: service), saveAPIKey(key) {
                for cleanupService in legacyKeychainServices {
                    let delQuery: [String: Any] = [
                        kSecClass as String: kSecClassGenericPassword,
                        kSecAttrService as String: cleanupService,
                        kSecAttrAccount as String: keychainAccount
                    ]
                    SecItemDelete(delQuery as CFDictionary)
                }
                return true
            }
        }
        return false
    }

    private static func readKeychain(service: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: keychainAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess,
              let data = item as? Data,
              let key = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !key.isEmpty else {
            return nil
        }
        return key
    }

    private static func writeKeychain(_ key: String, service: String) -> Bool {
        guard let data = key.data(using: .utf8) else { return false }
        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: keychainAccount
        ]
        let updateStatus = SecItemUpdate(baseQuery as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if updateStatus == errSecSuccess {
            return true
        }
        var addQuery = baseQuery
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        return SecItemAdd(addQuery as CFDictionary, nil) == errSecSuccess
    }

    private static func readLocalFile() -> String? {
        guard let data = try? Data(contentsOf: credentialsFileURL),
              let env = try? JSONDecoder().decode(CredentialEnvelope.self, from: data) else {
            return nil
        }
        let trimmed = env.geminiAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func writeLocalFile(_ key: String) -> Bool {
        let fileURL = credentialsFileURL
        let dirURL = fileURL.deletingLastPathComponent()
        let fm = FileManager.default
        do {
            try fm.createDirectory(at: dirURL, withIntermediateDirectories: true)
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dirURL.path)
            let data = try JSONEncoder().encode(CredentialEnvelope(geminiAPIKey: key))
            try data.write(to: fileURL, options: [.atomic])
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
            return true
        } catch {
            return false
        }
    }

    public static var selectedModel: GeminiImageModel {
        get {
            if let raw = UserDefaults.standard.string(forKey: modelKey),
               let model = GeminiImageModel(rawValue: raw) {
                return model
            }
            return .nanoBanana3
        }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: modelKey)
        }
    }

    public static var customModelOverride: String {
        get {
            UserDefaults.standard.string(forKey: customModelKey) ?? ""
        }
        set {
            UserDefaults.standard.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: customModelKey)
        }
    }

    public static var effectiveModelName: String {
        let custom = customModelOverride.trimmingCharacters(in: .whitespacesAndNewlines)
        return custom.isEmpty ? selectedModel.rawValue : custom
    }

    public static var confirmBeforeCloudEdit: Bool {
        get {
            if UserDefaults.standard.object(forKey: confirmCloudKey) == nil {
                return false
            }
            return UserDefaults.standard.bool(forKey: confirmCloudKey)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: confirmCloudKey)
        }
    }
}

// MARK: - Gemini Nano Banana REST Service (Shared Across macOS & iOS; Pluggable Transport)

public actor GeminiImageEditService: GenerativeImageEditProvider, SceneLayerProvider {
    public static let shared = GeminiImageEditService()

    private let transport: any GeminiRequestTransport

    public init(transport: any GeminiRequestTransport = DirectBYOKGeminiTransport()) {
        self.transport = transport
    }

    private static let ciContext = CIContext(options: [
        .workingColorSpace: CGColorSpace(name: CGColorSpace.sRGB) as Any,
        .cacheIntermediates: false
    ])

    private var inFlightRequestCount: Int = 0

    /// Dispatches a Gemini `generateContent` JSON payload via `transport`, adding a random stagger (1.0–2.5s)
    /// ONLY when another request is already in flight to avoid same-millisecond burst collisions.
    private func sendPayloadWithInFlightStagger(
        model: String,
        operation: GeminiOperationKind,
        payload: [String: Any],
        timeoutInterval: TimeInterval
    ) async throws -> (Data, HTTPURLResponse) {
        let shouldStagger = inFlightRequestCount > 0
        inFlightRequestCount += 1
        defer { inFlightRequestCount = max(0, inFlightRequestCount - 1) }

        if shouldStagger {
            let jitterSec = Double.random(in: 1.0...2.5)
            try await Task.sleep(nanoseconds: UInt64(jitterSec * 1_000_000_000))
        }

        let payloadData = try JSONSerialization.data(withJSONObject: payload)
        return try await transport.sendGenerateContent(
            model: model,
            operation: operation,
            payloadData: payloadData,
            timeoutInterval: timeoutInterval
        )
    }

    /// Sends the clean photograph + edit instruction (and optional visual magenta-outline guide copy)
    /// to the Gemini Nano Banana REST `generateContent` endpoint.
    public func editImage(
        _ image: CIImage,
        prompt: String,
        model: String? = nil,
        maskGuideImage: CIImage? = nil,
        maskDescription: String? = nil,
        maskIsInverted: Bool = false
    ) async throws -> GenerativeEditResult {
        let targetModel = (model?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? GeminiSettingsStore.effectiveModelName

        guard let encodedPhoto = Self.encodeJPEGWithSize(image, maxDimension: 2048, quality: 0.90) else {
            throw GeminiEditError.imageEncodingFailed
        }

        let guideJPEGData: Data? = maskGuideImage.flatMap {
            Self.encodeJPEGMatchingSize($0, targetSize: encodedPhoto.size, quality: 0.85)
        }
        let cleanPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)

        let preservationInstruction: String
        var parts: [[String: Any]] = []

        if let guideJPEGData {
            let regionHint = maskDescription.map { " (\($0))" } ?? ""
            let zoneDirective = maskIsInverted
                ? "Apply the edit request ONLY OUTSIDE the area enclosed by Image 1's magenta outline, keeping everything INSIDE that outline completely untouched."
                : "Apply the edit request ONLY INSIDE the area enclosed by Image 1's magenta outline, keeping everything OUTSIDE that outline completely untouched."
            preservationInstruction = """
            You are given two images:
            - Image 1 (first image) is ONLY a temporary spatial locator guide with a magenta outline marking the target region\(regionHint). Do NOT copy Image 1's magenta outline.
            - Image 2 (second image) is the CLEAN original photograph that you MUST edit and return.

            \(zoneDirective)
            Edit Image 2 directly so the new content blends seamlessly with Image 2's real background, lighting, shadows, depth of field, bokeh, color tone, and perspective.
            STRICT RULE: Your returned image MUST be completely clean like Image 2—NEVER include any magenta, pink, or purple outline, ring, circle, shape border, or white background anywhere in the output. Return the edited version of Image 2 at the exact same framing and aspect ratio.

            Edit request: \(cleanPrompt)
            """
            // Important: place the CLEAN original photograph LAST so Gemini anchors pixel reconstruction to Image 2 (no outline!)
            parts = [
                ["text": preservationInstruction],
                [
                    "inlineData": [
                        "mimeType": "image/jpeg",
                        "data": guideJPEGData.base64EncodedString()
                    ]
                ],
                [
                    "inlineData": [
                        "mimeType": "image/jpeg",
                        "data": encodedPhoto.data.base64EncodedString()
                    ]
                ]
            ]
        } else {
            preservationInstruction = """
            Edit the provided photograph according to the user's request below.
            Preserve the subject's identity, framing, perspective, and all unmentioned details as faithfully as possible. Return the edited photograph directly.

            Edit request: \(cleanPrompt)
            """
            parts = [
                ["text": preservationInstruction],
                [
                    "inlineData": [
                        "mimeType": "image/jpeg",
                        "data": encodedPhoto.data.base64EncodedString()
                    ]
                ]
            ]
        }

        let payload: [String: Any] = [
            "contents": [
                [
                    "role": "user",
                    "parts": parts
                ]
            ],
            "generationConfig": [
                "responseModalities": ["TEXT", "IMAGE"]
            ]
        ]

        let (data, http) = try await sendPayloadWithInFlightStagger(
            model: targetModel,
            operation: .editImage,
            payload: payload,
            timeoutInterval: 90
        )

        if !(200...299).contains(http.statusCode) {
            let errMsg = Self.extractAPIErrorMessage(from: data) ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
            throw GeminiEditError.httpError(statusCode: http.statusCode, message: errMsg)
        }

        return try Self.parseImageResponse(data: data, modelName: targetModel)
    }

    /// Generates a brand-new photograph from a text prompt using the Gemini Nano Banana REST `generateContent` endpoint.
    public func generateImage(
        prompt: String,
        aspectRatio: String? = nil,
        model: String? = nil
    ) async throws -> GenerativeEditResult {
        let targetModel = (model?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isEmpty ? nil : $0 }
            ?? GeminiSettingsStore.effectiveModelName

        let cleanPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanPrompt.isEmpty else {
            throw GeminiEditError.invalidResponse("Please enter a prompt describing the image to generate.")
        }

        var generationConfig: [String: Any] = [
            "responseModalities": ["TEXT", "IMAGE"]
        ]
        if let ratio = aspectRatio?.trimmingCharacters(in: .whitespacesAndNewlines),
           !ratio.isEmpty,
           ratio.lowercased() != "auto" {
            generationConfig["imageConfig"] = ["aspectRatio": ratio]
        }

        let payload: [String: Any] = [
            "contents": [
                [
                    "role": "user",
                    "parts": [
                        ["text": cleanPrompt]
                    ]
                ]
            ],
            "generationConfig": generationConfig
        ]

        let (data, http) = try await sendPayloadWithInFlightStagger(
            model: targetModel,
            operation: .generateImage,
            payload: payload,
            timeoutInterval: 90
        )

        if !(200...299).contains(http.statusCode) {
            let errMsg = Self.extractAPIErrorMessage(from: data) ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
            throw GeminiEditError.httpError(statusCode: http.statusCode, message: errMsg)
        }

        return try Self.parseImageResponse(data: data, modelName: targetModel)
    }

    /// Requests a pixel-aligned dense depth map from Gemini Nano Banana 3 (`gemini-nano-banana-3`).
    /// Returns raw unmanaged `CIImage` data (`colorSpace: NSNull()`) ready for Metal normalization & `CIGuidedFilter` edge snapping.
    public func fetchDepthMap(
        for image: CIImage,
        model: String? = nil
    ) async throws -> DepthMapResult {
        let explicit = model?.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetModel: String = {
            if let explicit, !explicit.isEmpty { return explicit }
            let custom = GeminiSettingsStore.customModelOverride.trimmingCharacters(in: .whitespacesAndNewlines)
            if !custom.isEmpty { return custom }
            return GeminiImageModel.nanoBanana3.rawValue
        }()

        guard let encodedPhoto = Self.encodeJPEGWithSize(image, maxDimension: 1536, quality: 0.90) else {
            throw GeminiEditError.imageEncodingFailed
        }

        let depthPrompt = """
        Generate a pixel-aligned monocular depth map of this exact photograph as a clean, borderless grayscale PNG image with exact pixel alignment and identical framing and aspect ratio.
        Encoding contract:
        - Pure white (#FFFFFF) represents the closest foreground surfaces nearest to the camera.
        - Mid-grays represent intermediate midground distances smoothly varying with true 3D depth.
        - Pure black (#000000) represents the farthest background, horizon, and sky.
        STRICT RULES: Preserve exact silhouettes and object boundaries from the input photograph. Do NOT add any text, legends, borders, colorbars, or watermarks. Output only the depth map image.
        """

        let t0 = Date()
        let supportsThinking = targetModel.lowercased().contains("nano-banana-3") || targetModel.lowercased().contains("gemini-3")

        func sendDepthRequest(includeThinking: Bool) async throws -> (Data, HTTPURLResponse) {
            var genConfig: [String: Any] = [
                "responseModalities": ["IMAGE"]
            ]
            if includeThinking {
                genConfig["thinkingConfig"] = ["thinkingLevel": "HIGH"]
            }
            let payload: [String: Any] = [
                "contents": [
                    [
                        "role": "user",
                        "parts": [
                            ["text": depthPrompt],
                            [
                                "inlineData": [
                                    "mimeType": "image/jpeg",
                                    "data": encodedPhoto.data.base64EncodedString()
                                ]
                            ]
                        ]
                    ]
                ],
                "generationConfig": genConfig
            ]

            return try await self.sendPayloadWithInFlightStagger(
                model: targetModel,
                operation: .depthMap,
                payload: payload,
                timeoutInterval: 120
            )
        }

        var (data, http) = try await sendDepthRequest(includeThinking: supportsThinking)
        if supportsThinking && http.statusCode == 400 {
            // Graceful fallback if endpoint rejects thinkingConfig on a specific preview model
            (data, http) = try await sendDepthRequest(includeThinking: false)
        }

        if !(200...299).contains(http.statusCode) {
            let errMsg = Self.extractAPIErrorMessage(from: data) ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
            throw GeminiEditError.httpError(statusCode: http.statusCode, message: errMsg)
        }

        let parsed = try Self.parseRawImageData(data: data)
        // Load with unmanaged colorSpace (NSNull) so Core Image never applies sRGB gamma distortion to depth values
        guard let rawCI = CIImage(
            data: parsed.imageData,
            options: [
                .colorSpace: NSNull(),
                .applyOrientationProperty: true
            ]
        ) else {
            throw GeminiEditError.noImageReturned(text: parsed.responseText)
        }

        let extent = rawCI.extent.integral
        return DepthMapResult(
            rawDepthImage: rawCI,
            width: max(1, Int(extent.width)),
            height: max(1, Int(extent.height)),
            modelName: targetModel,
            elapsedSec: Date().timeIntervalSince(t0)
        )
    }

    /// Fixed 8-color maximally separated RGB palette for 1-call NB3 object segmentation.
    public static let segmentationPalette: [(name: String, hex: String, r: Float, g: Float, b: Float)] = [
        ("Red",     "#FF0000", 1.0, 0.0, 0.0),
        ("Green",   "#00FF00", 0.0, 1.0, 0.0),
        ("Blue",    "#0000FF", 0.0, 0.0, 1.0),
        ("Yellow",  "#FFFF00", 1.0, 1.0, 0.0),
        ("Cyan",    "#00FFFF", 0.0, 1.0, 1.0),
        ("Magenta", "#FF00FF", 1.0, 0.0, 1.0),
        ("Orange",  "#FF8000", 1.0, 0.5, 0.0),
        ("Violet",  "#8000FF", 0.5, 0.0, 1.0)
    ]

    /// 1-call Nano Banana 3 semantic/instance object segmentation:
    /// Returns a pixel-aligned flat-color PNG map AND a JSON legend mapping each palette hex to a concise object label.
    public func detectObjectLayers(
        for image: CIImage,
        model: String? = nil
    ) async throws -> ObjectDetectionResult {
        let explicit = model?.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetModel: String = {
            if let explicit, !explicit.isEmpty { return explicit }
            let custom = GeminiSettingsStore.customModelOverride.trimmingCharacters(in: .whitespacesAndNewlines)
            if !custom.isEmpty { return custom }
            return GeminiImageModel.nanoBanana3.rawValue
        }()

        guard let encodedPhoto = Self.encodeJPEGWithSize(image, maxDimension: 1536, quality: 0.90) else {
            throw GeminiEditError.imageEncodingFailed
        }

        let paletteList = Self.segmentationPalette.map { "- \($0.hex) (\($0.name))" }.joined(separator: "\n")
        let segPrompt = """
        Identify the 3 to 8 most prominent, distinct objects or semantic regions in this photograph (for example: person, clothing/jacket, pet, vehicle, boat, building, trees/foliage, water, sky, street/ground, or distinct foreground props).

        You MUST return BOTH:
        1. A clean, borderless, pixel-aligned segmentation map PNG with the exact same framing and aspect ratio as the photograph. Fill each detected object with a flat, solid, unshaded color from ONLY this exact palette (one color per object, pure black #000000 for unlabeled regions, zero outlines, zero gradients, zero text or labels inside the image):
        \(paletteList)
        2. In your text response, output ONLY a valid JSON array mapping each color you used to a short 1-3 word label:
        [{"label": "Woman", "hex": "#FF0000"}, {"label": "Sky", "hex": "#00FFFF"}]
        """

        let t0 = Date()
        let supportsThinking = targetModel.lowercased().contains("nano-banana-3") || targetModel.lowercased().contains("gemini-3")

        func sendSegRequest(includeThinking: Bool) async throws -> (Data, HTTPURLResponse) {
            var genConfig: [String: Any] = [
                "responseModalities": ["TEXT", "IMAGE"]
            ]
            if includeThinking {
                genConfig["thinkingConfig"] = ["thinkingLevel": "HIGH"]
            }
            let payload: [String: Any] = [
                "contents": [
                    [
                        "role": "user",
                        "parts": [
                            ["text": segPrompt],
                            [
                                "inlineData": [
                                    "mimeType": "image/jpeg",
                                    "data": encodedPhoto.data.base64EncodedString()
                                ]
                            ]
                        ]
                    ]
                ],
                "generationConfig": genConfig
            ]

            return try await self.sendPayloadWithInFlightStagger(
                model: targetModel,
                operation: .detectObjectLayers,
                payload: payload,
                timeoutInterval: 120
            )
        }

        var (data, http) = try await sendSegRequest(includeThinking: supportsThinking)
        if supportsThinking && http.statusCode == 400 {
            (data, http) = try await sendSegRequest(includeThinking: false)
        }
        if !(200...299).contains(http.statusCode) {
            let errMsg = Self.extractAPIErrorMessage(from: data) ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
            throw GeminiEditError.httpError(statusCode: http.statusCode, message: errMsg)
        }

        let parsed = try Self.parseRawImageData(data: data)
        guard let rawCI = CIImage(
            data: parsed.imageData,
            options: [
                .colorSpace: NSNull(),
                .applyOrientationProperty: true
            ]
        ) else {
            throw GeminiEditError.noImageReturned(text: parsed.responseText)
        }

        var entries = Self.parseSegmentationLegend(from: parsed.responseText)
        if entries.isEmpty {
            // Fallback: probe all 8 fixed palette entries; CoreImageProcessor will keep only non-empty masks
            entries = Self.segmentationPalette.enumerated().map { idx, pal in
                ObjectSegmentationEntry(
                    id: "object:layer_\(idx + 1)",
                    label: "Layer \(idx + 1)",
                    hexColor: pal.hex,
                    r: pal.r,
                    g: pal.g,
                    b: pal.b
                )
            }
        }

        let extent = rawCI.extent.integral
        return ObjectDetectionResult(
            rawSegmentationImage: rawCI,
            entries: entries,
            width: max(1, Int(extent.width)),
            height: max(1, Int(extent.height)),
            modelName: targetModel,
            elapsedSec: Date().timeIntervalSince(t0)
        )
    }

    /// Referring segmentation for a specific user-named object (e.g. "red coffee mug", "sunglasses", "trench coat").
    public func fetchSingleObjectMask(
        for image: CIImage,
        objectPrompt: String,
        model: String? = nil
    ) async throws -> SingleObjectMaskResult {
        let cleanObj = objectPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanObj.isEmpty else {
            throw GeminiEditError.invalidResponse("Enter an object name to isolate (e.g., jacket, sky, coffee cup).")
        }

        let explicit = model?.trimmingCharacters(in: .whitespacesAndNewlines)
        let targetModel: String = {
            if let explicit, !explicit.isEmpty { return explicit }
            let custom = GeminiSettingsStore.customModelOverride.trimmingCharacters(in: .whitespacesAndNewlines)
            if !custom.isEmpty { return custom }
            return GeminiImageModel.nanoBanana3.rawValue
        }()

        guard let encodedPhoto = Self.encodeJPEGWithSize(image, maxDimension: 1536, quality: 0.90) else {
            throw GeminiEditError.imageEncodingFailed
        }

        let maskPrompt = """
        Generate a pixel-aligned binary segmentation mask PNG for ONLY the following object or region in this photograph: "\(cleanObj)".
        Encoding contract:
        - Pure solid white (#FFFFFF) for pixels belonging to "\(cleanObj)".
        - Pure solid black (#000000) for everything else.
        STRICT RULES: Exact framing, aspect ratio, and silhouette alignment with the input photograph. Do NOT include any text, borders, outlines, gray background, or watermarks. Output only the binary mask image.
        """

        let t0 = Date()
        let supportsThinking = targetModel.lowercased().contains("nano-banana-3") || targetModel.lowercased().contains("gemini-3")

        func sendReq(includeThinking: Bool) async throws -> (Data, HTTPURLResponse) {
            var genConfig: [String: Any] = ["responseModalities": ["IMAGE"]]
            if includeThinking {
                genConfig["thinkingConfig"] = ["thinkingLevel": "HIGH"]
            }
            let payload: [String: Any] = [
                "contents": [
                    [
                        "role": "user",
                        "parts": [
                            ["text": maskPrompt],
                            [
                                "inlineData": [
                                    "mimeType": "image/jpeg",
                                    "data": encodedPhoto.data.base64EncodedString()
                                ]
                            ]
                        ]
                    ]
                ],
                "generationConfig": genConfig
            ]
            return try await self.sendPayloadWithInFlightStagger(
                model: targetModel,
                operation: .singleObjectMask,
                payload: payload,
                timeoutInterval: 120
            )
        }

        var (data, http) = try await sendReq(includeThinking: supportsThinking)
        if supportsThinking && http.statusCode == 400 {
            (data, http) = try await sendReq(includeThinking: false)
        }
        if !(200...299).contains(http.statusCode) {
            let errMsg = Self.extractAPIErrorMessage(from: data) ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
            throw GeminiEditError.httpError(statusCode: http.statusCode, message: errMsg)
        }

        let parsed = try Self.parseRawImageData(data: data)
        guard let rawCI = CIImage(
            data: parsed.imageData,
            options: [
                .colorSpace: NSNull(),
                .applyOrientationProperty: true
            ]
        ) else {
            throw GeminiEditError.noImageReturned(text: parsed.responseText)
        }

        let extent = rawCI.extent.integral
        return SingleObjectMaskResult(
            rawMaskImage: rawCI,
            label: cleanObj,
            width: max(1, Int(extent.width)),
            height: max(1, Int(extent.height)),
            modelName: targetModel,
            elapsedSec: Date().timeIntervalSince(t0)
        )
    }

    private static func parseSegmentationLegend(from text: String?) -> [ObjectSegmentationEntry] {
        guard let text, !text.isEmpty else { return [] }
        guard let startIdx = text.firstIndex(of: "["),
              let endIdx = text.lastIndex(of: "]"),
              startIdx < endIdx else {
            return []
        }
        let jsonSlice = String(text[startIdx...endIdx])
        guard let data = jsonSlice.data(using: .utf8),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return []
        }

        var usedIDs: Set<String> = []
        var result: [ObjectSegmentationEntry] = []

        for item in arr {
            guard let rawLabel = (item["label"] as? String) ?? (item["name"] as? String) ?? (item["object"] as? String),
                  let rawHex = (item["hex"] as? String) ?? (item["color"] as? String) else {
                continue
            }
            let label = rawLabel.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !label.isEmpty, let rgb = parseHexRGB(rawHex) else { continue }

            // Snap to nearest canonical palette entry if close so minor hex typos still match cleanly
            let snappedHex = rawHex.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
            let slugBase = slugify(label)
            var candidateID = "object:\(slugBase)"
            var suffix = 2
            while usedIDs.contains(candidateID) {
                candidateID = "object:\(slugBase)_\(suffix)"
                suffix += 1
            }
            usedIDs.insert(candidateID)

            result.append(ObjectSegmentationEntry(
                id: candidateID,
                label: label,
                hexColor: snappedHex.hasPrefix("#") ? snappedHex : "#\(snappedHex)",
                r: rgb.r,
                g: rgb.g,
                b: rgb.b
            ))
        }
        return result
    }

    public static func parseHexRGB(_ raw: String) -> (r: Float, g: Float, b: Float)? {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("#") { cleaned.removeFirst() }
        guard cleaned.count == 6, let val = UInt32(cleaned, radix: 16) else { return nil }
        let r = Float((val >> 16) & 0xFF) / 255.0
        let g = Float((val >> 8) & 0xFF) / 255.0
        let b = Float(val & 0xFF) / 255.0
        return (r, g, b)
    }

    public static func slugify(_ raw: String) -> String {
        let lower = raw.lowercased()
        let allowed = lower.map { ch -> Character in
            if ch.isLetter || ch.isNumber { return ch }
            return "_"
        }
        let collapsed = String(allowed)
            .split(separator: "_")
            .joined(separator: "_")
        return collapsed.isEmpty ? "object" : collapsed
    }

    // MARK: - Image Encoding & Response Parsing

    private static func encodeJPEGWithSize(_ image: CIImage, maxDimension: CGFloat, quality: Double) -> (data: Data, size: CGSize)? {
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
        guard targetRect.width > 0, targetRect.height > 0,
              let cgImage = ciContext.createCGImage(normalized, from: targetRect) else {
            return nil
        }

        let mutableData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            mutableData as CFMutableData,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }

        let options: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
        CGImageDestinationAddImage(dest, cgImage, options as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return (mutableData as Data, targetRect.size)
    }

    private static func encodeJPEGMatchingSize(_ image: CIImage, targetSize: CGSize, quality: Double) -> Data? {
        let ext = image.extent
        guard !ext.isEmpty, ext.width > 0, ext.height > 0,
              targetSize.width > 0, targetSize.height > 0 else {
            return nil
        }
        var normalized = image
        if ext.origin != .zero {
            normalized = normalized.transformed(by: CGAffineTransform(translationX: -ext.origin.x, y: -ext.origin.y))
        }
        let sx = targetSize.width / ext.width
        let sy = targetSize.height / ext.height
        if abs(sx - 1.0) > 0.001 || abs(sy - 1.0) > 0.001 {
            normalized = normalized.transformed(by: CGAffineTransform(scaleX: sx, y: sy))
        }
        let targetRect = CGRect(origin: .zero, size: targetSize).integral
        guard targetRect.width > 0, targetRect.height > 0,
              let cgImage = ciContext.createCGImage(normalized.cropped(to: targetRect), from: targetRect) else {
            return nil
        }
        let mutableData = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(
            mutableData as CFMutableData,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            return nil
        }
        let options: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
        CGImageDestinationAddImage(dest, cgImage, options as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return mutableData as Data
    }

    private static func extractAPIErrorMessage(from data: Data) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let errorObj = root["error"] as? [String: Any],
              let message = errorObj["message"] as? String else {
            return String(data: data, encoding: .utf8)?.prefix(240).description
        }
        return message
    }

    private static func parseRawImageData(data: Data) throws -> (imageData: Data, responseText: String?) {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let candidates = root["candidates"] as? [[String: Any]],
              let first = candidates.first,
              let content = first["content"] as? [String: Any],
              let parts = content["parts"] as? [[String: Any]] else {
            let preview = String(data: data, encoding: .utf8)?.prefix(240).description ?? "unreadable JSON"
            throw GeminiEditError.invalidResponse(preview)
        }

        var collectedText: [String] = []
        var returnedImageData: Data?

        for part in parts {
            if let text = part["text"] as? String {
                let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty { collectedText.append(t) }
            }
            let inline = (part["inlineData"] as? [String: Any]) ?? (part["inline_data"] as? [String: Any])
            if let inline,
               let mime = (inline["mimeType"] as? String) ?? (inline["mime_type"] as? String),
               mime.lowercased().hasPrefix("image/"),
               let b64 = inline["data"] as? String,
               let decoded = Data(base64Encoded: b64) {
                returnedImageData = decoded
            }
        }

        let textNote = collectedText.isEmpty ? nil : collectedText.joined(separator: " ")
        guard let imgData = returnedImageData else {
            throw GeminiEditError.noImageReturned(text: textNote)
        }
        return (imgData, textNote)
    }

    private static func parseImageResponse(data: Data, modelName: String) throws -> GenerativeEditResult {
        let parsed = try parseRawImageData(data: data)

        guard let ciImage = CIImage(data: parsed.imageData, options: [.applyOrientationProperty: true]) else {
            throw GeminiEditError.noImageReturned(text: parsed.responseText)
        }

        let extent = ciImage.extent.integral
        return GenerativeEditResult(
            image: ciImage,
            width: max(1, Int(extent.width)),
            height: max(1, Int(extent.height)),
            modelName: modelName,
            responseText: parsed.responseText
        )
    }
}
