import Foundation

/// Pure-Foundation JSON persistence for user-constructed saved look recipes.
/// Stores versioned `SavedLookRecipe` arrays in `Application Support/PromptRoom/saved_looks.json`
/// (with automatic one-time migration from legacy `CoreImageStudio/saved_looks.json`).
public final class SavedLookStore: Sendable {
    public static let shared = SavedLookStore()

    private let fileURL: URL
    private let legacyFileURL: URL?

    public init(customFileURL: URL? = nil) {
        if let customFileURL {
            self.fileURL = customFileURL
            self.legacyFileURL = nil
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            self.fileURL = appSupport
                .appendingPathComponent("PromptRoom", isDirectory: true)
                .appendingPathComponent("saved_looks.json")
            self.legacyFileURL = appSupport
                .appendingPathComponent("CoreImageStudio", isDirectory: true)
                .appendingPathComponent("saved_looks.json")
        }
    }

    public func loadAll() -> [SavedLookRecipe] {
        let fm = FileManager.default
        let sourceURL: URL
        if fm.fileExists(atPath: fileURL.path) {
            sourceURL = fileURL
        } else if let legacy = legacyFileURL, fm.fileExists(atPath: legacy.path) {
            sourceURL = legacy
        } else {
            return []
        }
        guard let data = try? Data(contentsOf: sourceURL) else {
            return []
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([SavedLookRecipe].self, from: data)) ?? []
    }

    public func persist(_ recipes: [SavedLookRecipe]) throws {
        let dir = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(recipes)
        try data.write(to: fileURL, options: .atomic)
    }

    public func exportJSON(for recipe: SavedLookRecipe) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(recipe)
    }

    public func importRecipe(from data: Data) throws -> SavedLookRecipe {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(SavedLookRecipe.self, from: data)
        // Assign fresh ID so importing duplicates never collides
        return SavedLookRecipe(
            id: UUID(),
            name: decoded.name,
            notes: decoded.notes,
            nodes: decoded.nodes,
            createdAt: Date(),
            schemaVersion: decoded.schemaVersion
        )
    }
}
