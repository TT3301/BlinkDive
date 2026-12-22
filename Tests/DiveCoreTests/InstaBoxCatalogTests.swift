import XCTest
@testable import DiveCore

final class InstaBoxCatalogTests: XCTestCase {
    private let health = Data(#"{"ok":true,"vlm_model":"","laya_model":"convaiinnovations/laya","asr_model":"Qwen/Qwen3-ASR-1.7B"}"#.utf8)

    func testExistingLayaMachineUsesSystemOneWithNoVisionModel() throws {
        let catalog = try InstaBoxCatalog(health: health)
        let model = try XCTUnwrap(catalog.preferredModel)
        XCTAssertEqual(model.id, "convaiinnovations/laya")
        XCTAssertEqual(model.api, .laya)
        XCTAssertEqual(model.endpoint(port: 8123), "http://127.0.0.1:8123/v1/systemone")
        XCTAssertNil(model.endpoint(port: 0))
        XCTAssertNil(catalog.models.last?.api)
    }

    func testListRejectsASRCacheAndUnloadedModelsAsPlanners() throws {
        let list = Data(#"""
        {"models":[{"id":"qwen","role":"Cached","status":"installed"},
                   {"id":"asr","role":"ASR","status":"loaded"},
                   {"id":"vision","role":"VLM","status":"configured"},
                   {"id":"laya","role":"Laya","status":"loaded"}],
         "install_jobs":{"laya-only":{"status":"downloading"}}}
        """#.utf8)
        let catalog = try InstaBoxCatalog(health: health, list: list)
        XCTAssertEqual(catalog.models.compactMap(\.api), [.laya])
        XCTAssertEqual(catalog.jobs["laya-only"], "downloading")
        XCTAssertNil(catalog.models[0].endpoint(port: 8000))
    }

    func testNestedFleetFieldsAndExplicitReview() throws {
        let list = Data(#"[{"id":"machine","state":"running","template":{"id":"gpu"},"spec":{"gpuType":"l4"}}]"#.utf8)
        let machine = try XCTUnwrap(InstaBoxJSON.machines(from: list).first)
        XCTAssertEqual(machine.template, "gpu")
        XCTAssertEqual(machine.gpu, "l4")
        for label in ["刪除檔案", "发送", "Pay $25", "Send message"] {
            XCTAssertTrue(AppPreferencesStore.holdsForReview(label))
        }
        XCTAssertFalse(AppPreferencesStore.holdsForReview("Sender"))
    }

    func testHealthFallbackWithoutDesktopPlanner() throws {
        let catalog = try InstaBoxCatalog(health: Data(#"{"ok":true,"asr_model":"speech"}"#.utf8))
        XCTAssertTrue(catalog.hasSpeechModel)
        XCTAssertNil(catalog.preferredModel)
        XCTAssertThrowsError(try InstaBoxCatalog(health: Data(#"{"ok":false}"#.utf8)))
    }

    func testBothLoadedModelsHaveIndependentEndpoints() throws {
        let catalog = try InstaBoxCatalog(health: Data(#"{"ok":true,"vlm_model":"vision","laya_model":"decision"}"#.utf8))
        XCTAssertEqual(catalog.preferredModel?.endpoint(port: 8000), "http://127.0.0.1:8000/v1/chat/completions")
        XCTAssertFalse(catalog.hasSpeechModel)
        XCTAssertEqual(catalog.models.compactMap(\.api), [.chat, .laya])
    }
}
