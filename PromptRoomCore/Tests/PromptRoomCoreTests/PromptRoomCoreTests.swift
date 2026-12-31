import CoreImage
import Foundation
import XCTest
@testable import PromptRoomCore

final class PromptRoomCoreTests: XCTestCase {
    func testBundledCatalogLoadsFromPackageModule() throws {
        let catalogURL = PromptRoomCoreResources.unifiedCatalogURL()
        XCTAssertNotNil(catalogURL, "unified_verified_catalog.json should resolve from Bundle.module")
        let catalog = CoreImageProcessor.singleImageCatalog
        XCTAssertGreaterThan(catalog.count, 50, "Expected verified visual Core Image + Metal filter catalog")
        XCTAssertTrue(catalog.contains(where: { $0.filterName == "CIExposureAdjust" }))
        XCTAssertTrue(catalog.contains(where: { $0.filterName == "ApplyLUT" }))
    }

    func testCoreImageProcessorRendersCGImageWithoutAppKit() async throws {
        let rect = CGRect(x: 0, y: 0, width: 128, height: 96)
        let base = CIImage(color: CIColor(red: 0.35, green: 0.50, blue: 0.72)).cropped(to: rect)
        let steps = [
            FilterStep(
                filterName: "CIExposureAdjust",
                target: "full",
                parameters: ["eV": .number(0.5)]
            ),
            FilterStep(
                filterName: "ApplyLUT",
                target: "full",
                parameters: ["lut": .string("CinemaPrint"), "intensity": .number(0.7)]
            )
        ]

        let result = try await CoreImageProcessor.shared.applyAndRender(
            steps: steps,
            to: base,
            maskSourceID: UUID(),
            maskSourceImage: base
        )

        XCTAssertEqual(result.appliedNames, ["CIExposureAdjust", "ApplyLUT"])
        XCTAssertTrue(result.skippedNames.isEmpty)
        let cgImage = try XCTUnwrap(result.cgImage)
        XCTAssertEqual(cgImage.width, 128)
        XCTAssertEqual(cgImage.height, 96)

        let jpegData = ImageExportEncoder.encode(cgImage, format: .jpeg, quality: 0.9)
        XCTAssertNotNil(jpegData)
        XCTAssertGreaterThan(jpegData?.count ?? 0, 500)
    }

    func testEditTimelineEngineProxyAndEvaluation() async throws {
        let large = CIImage(color: .red).cropped(to: CGRect(x: 0, y: 0, width: 2560, height: 1280))
        let proxy = EditTimelineEngine.makeProxyCIImage(from: large, maxDimension: 640)
        XCTAssertEqual(Int(proxy.extent.width.rounded()), 640)
        XCTAssertEqual(Int(proxy.extent.height.rounded()), 320)

        let seg = EditTimelineEngine.Segment(
            baseImage: proxy,
            maskSourceID: UUID(),
            maskSourceImage: proxy,
            cropRect: nil,
            steps: [FilterStep(filterName: "CIVibrance", target: "full", parameters: ["amount": .number(0.4)])]
        )
        let (_, cg) = try await EditTimelineEngine.evaluate(segments: [seg], fallbackBase: proxy)
        XCTAssertEqual(cg?.width, 640)
        XCTAssertEqual(cg?.height, 320)
    }

    func testSavedLookStoreRoundTrip() throws {
        let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }
        let store = SavedLookStore(customFileURL: tmpDir.appendingPathComponent("looks.json"))

        let recipe = SavedLookRecipe(
            name: "Warm Cinema",
            notes: "Test recipe",
            nodes: [
                .filters(id: UUID(), steps: [
                    FilterStep(filterName: "CITemperatureAndTint", target: "full", parameters: ["temperature": .number(7400)])
                ])
            ]
        )
        try store.persist([recipe])
        let loaded = store.loadAll()
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded.first?.name, "Warm Cinema")
        XCTAssertEqual(loaded.first?.totalFilterCount, 1)
    }

    func testGemmaRuntimeProfilesAndIntentClassifier() {
        XCTAssertEqual(GemmaRuntimeProfile.macOSE4B.cacheFolderMatchToken, "gemma-4-e4b")
        XCTAssertEqual(GemmaRuntimeProfile.iOSE2B.cacheFolderMatchToken, "gemma-4-e2b")
        XCTAssertLessThan(GemmaRuntimeProfile.iOSE2B.mlxCacheLimitBytes, GemmaRuntimeProfile.macOSE4B.mlxCacheLimitBytes)

        XCTAssertEqual(GemmaModelService.shared.classifyIntent(for: "reset all filters"), .cancelAllPrevious)
        XCTAssertEqual(GemmaModelService.shared.classifyIntent(for: "undo"), .undoLast)
        XCTAssertEqual(
            GemmaModelService.shared.classifyIntent(for: "reset and make it noir"),
            .cancelPreviousAndApply(newPrompt: "make it noir")
        )
    }

    func testSharedEditPlanValidatorAndPluggableGeminiTransport() async throws {
        let raw = """
        {"steps":[
          {"filterName":"GenerativeEdit","target":"full","parameters":{"prompt":"Remove the tourists in the background"}},
          {"filterName":"CITemperatureAndTint","target":"depth:far","parameters":{"temperature":7500}}
        ]}
        """
        let plan = try XCTUnwrap(
            GemmaModelService.parseAndValidateEditPlan(
                rawJSON: raw,
                prompt: "Remove tourists and warm up far background",
                allowGenerative: true,
                availableLayerTargets: ["depth:far"]
            )
        )
        XCTAssertEqual(plan.routeKind, .hybrid)
        XCTAssertEqual(plan.generativePrompt, "Remove the tourists in the background")
        XCTAssertEqual(plan.filterSteps.count, 1)
        XCTAssertEqual(plan.filterSteps.first?.target, "depth:far")
        XCTAssertFalse(GemmaModelService.sharedPlannerSystemPrompt.isEmpty)

        // Verify custom GeminiRequestTransport injection (for private proxy backends)
        struct StubTransport: GeminiRequestTransport {
            func sendGenerateContent(
                model: String,
                operation: GeminiOperationKind,
                payloadData: Data,
                timeoutInterval: TimeInterval
            ) async throws -> (Data, HTTPURLResponse) {
                let errJSON = #"{"error":{"message":"stubbed \#(operation.rawValue) for \#(model)"}}"#.data(using: .utf8)!
                let http = HTTPURLResponse(url: URL(string: "https://example.invalid")!, statusCode: 418, httpVersion: nil, headerFields: nil)!
                return (errJSON, http)
            }
        }

        let service: any GenerativeImageEditProvider & SceneLayerProvider = GeminiImageEditService(transport: StubTransport())
        do {
            _ = try await service.generateImage(prompt: "sunset", aspectRatio: "16:9", model: "gemini-nano-banana-3")
            XCTFail("Expected stubbed HTTP error")
        } catch let err as GeminiEditError {
            guard case .httpError(let code, let message) = err else {
                return XCTFail("Unexpected error: \(err)")
            }
            XCTAssertEqual(code, 418)
            XCTAssertTrue(message.contains("generateImage"))
        }
    }
}
