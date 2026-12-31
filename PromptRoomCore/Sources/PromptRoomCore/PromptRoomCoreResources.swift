import Foundation

/// Centralized cross-platform resource locator for `PromptRoomCore`.
/// Checks host-app `Bundle.main` first (so macOS and iOS apps can ship platform-specific metallibs and LoRA adapters),
/// then falls back to `Bundle.module` (SwiftPM package resources) and optional `PROMPTROOM_DEV_ROOT` overrides.
public enum PromptRoomCoreResources {
    /// Returns the package resource bundle (`Bundle.module`).
    public static var packageBundle: Bundle { Bundle.module }

    /// Resolves `unified_verified_catalog.json` across `Bundle.main`, `Bundle.module`, and dev workspace paths.
    public static func unifiedCatalogURL(
        overrideURL: URL? = nil,
        devRoot: String? = ProcessInfo.processInfo.environment["PROMPTROOM_DEV_ROOT"]
    ) -> URL? {
        if let overrideURL, FileManager.default.fileExists(atPath: overrideURL.path) {
            return overrideURL
        }
        if let mainURL = Bundle.main.url(forResource: "unified_verified_catalog", withExtension: "json") {
            return mainURL
        }
        if let moduleURL = Bundle.module.url(forResource: "unified_verified_catalog", withExtension: "json") {
            return moduleURL
        }
        if let devRoot, !devRoot.isEmpty {
            let candidates = [
                URL(fileURLWithPath: "\(devRoot)/PromptRoomCore/Sources/PromptRoomCore/Resources/unified_verified_catalog.json"),
                URL(fileURLWithPath: "\(devRoot)/Resources/unified_verified_catalog.json"),
                URL(fileURLWithPath: "\(devRoot)/macApp/Resources/unified_verified_catalog.json"),
                URL(fileURLWithPath: "\(devRoot)/data/processed/unified_verified_catalog.json")
            ]
            for url in candidates where FileManager.default.fileExists(atPath: url.path) {
                return url
            }
        }
        return nil
    }

    /// Resolves the compiled Core Image Metal kernel library (`PromptRoomKernels.metallib`).
    /// On iOS/simulator, also checks platform-specific filenames (`PromptRoomKernels-ios`, `PromptRoomKernels-iossim`)
    /// before falling back to the canonical `PromptRoomKernels.metallib` name.
    public static func metalLibraryURL(
        overrideURL: URL? = nil,
        devRoot: String? = ProcessInfo.processInfo.environment["PROMPTROOM_DEV_ROOT"]
    ) -> URL? {
        let fm = FileManager.default
        if let overrideURL, fm.fileExists(atPath: overrideURL.path) {
            return overrideURL
        }

        #if targetEnvironment(simulator)
        let resourceNames = ["PromptRoomKernels-iossim", "PromptRoomKernels"]
        #elseif os(iOS)
        let resourceNames = ["PromptRoomKernels-ios", "PromptRoomKernels"]
        #else
        let resourceNames = ["PromptRoomKernels"]
        #endif

        for name in resourceNames {
            if let bundled = Bundle.main.url(forResource: name, withExtension: "metallib") {
                return bundled
            }
            if let modURL = Bundle.module.url(forResource: name, withExtension: "metallib") {
                return modURL
            }
        }

        if let devRoot, !devRoot.isEmpty {
            let devCandidates = [
                URL(fileURLWithPath: "\(devRoot)/Resources/PromptRoomKernels.metallib"),
                URL(fileURLWithPath: "\(devRoot)/macApp/Resources/PromptRoomKernels.metallib")
            ]
            for url in devCandidates where fm.fileExists(atPath: url.path) {
                return url
            }
        }
        return nil
    }

    /// Returns a sandbox-safe volume URL for checking available disk space on both macOS and iOS.
    public static func volumeCheckURL() -> URL {
        #if os(macOS)
        return FileManager.default.homeDirectoryForCurrentUser
        #else
        return FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        #endif
    }

    /// Returns candidate Hugging Face hub cache roots on the active platform.
    public static func huggingFaceCacheRoots() -> [URL] {
        let fm = FileManager.default
        var roots: [URL] = []
        #if os(macOS)
        let home = fm.homeDirectoryForCurrentUser
        roots.append(home.appendingPathComponent(".cache/huggingface/hub", isDirectory: true))
        roots.append(home.appendingPathComponent("Library/Caches/huggingface/hub", isDirectory: true))
        #else
        if let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first {
            roots.append(caches.appendingPathComponent("huggingface/hub", isDirectory: true))
            roots.append(caches.appendingPathComponent("models", isDirectory: true))
        }
        if let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
            roots.append(appSupport.appendingPathComponent("huggingface/hub", isDirectory: true))
        }
        #endif
        return roots
    }
}
