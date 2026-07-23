import XCTest
@testable import TranscribeCore

final class SettingsAndCatalogTests: XCTestCase {

    func testCatalogValidDefaultAndFileNames() {
        XCTAssertFalse(ModelCatalog.all.isEmpty)
        XCTAssertNotNil(ModelCatalog.model(withID: ModelCatalog.defaultModel.id))
        XCTAssertEqual(ModelCatalog.defaultModel.id, "parakeet-unified-en-0.6b")

        for m in ModelCatalog.all {
            XCTAssertEqual(ModelCatalog.model(withID: m.id)?.id, m.id)
            XCTAssertFalse(m.availableQuants.isEmpty)
            XCTAssertTrue(m.availableQuants.contains(m.defaultQuant))
            // Filename + repo follow transcribe.cpp / handy-computer conventions.
            XCTAssertEqual(m.fileName(.q5_k_m), "\(m.id)-Q5_K_M.gguf")
            XCTAssertEqual(m.repo, "handy-computer/\(m.id)-gguf")
        }
    }

    func testDownloadURLShape() {
        let m = ModelCatalog.defaultModel
        let url = m.downloadURL(.q5_k_m).absoluteString
        XCTAssertEqual(
            url,
            "https://huggingface.co/handy-computer/parakeet-unified-en-0.6b-gguf/resolve/main/parakeet-unified-en-0.6b-Q5_K_M.gguf"
        )
    }

    func testAllQuantsCovered() {
        XCTAssertEqual(Set(Quant.allCases),
                       Set([.f32, .f16, .q8_0, .q6_k, .q5_k_m, .q4_k_m]))
        XCTAssertEqual(Quant.q5_k_m.rawValue, "Q5_K_M")
    }

    func testSettingsCodableRoundTrip() throws {
        var s = TranscriptionSettings()
        s.mode = .streaming
        s.modelID = "whisper-small"
        s.quant = .q8_0
        s.holdToTalk = true
        s.autoExport = true
        s.exportFormat = .markdown

        let data = try s.encoded()
        let back = try TranscriptionSettings.decoded(from: data)
        XCTAssertEqual(s, back)
    }

    func testDefaultsAreBatchUnifiedQ5() {
        let s = TranscriptionSettings()
        XCTAssertEqual(s.mode, .batch)
        XCTAssertEqual(s.modelID, "parakeet-unified-en-0.6b")
        XCTAssertEqual(s.quant, .q5_k_m)
    }

    func testSelectedModelFallsBackToDefault() {
        var s = TranscriptionSettings()
        s.modelID = "does-not-exist"
        XCTAssertEqual(s.selectedModel.id, ModelCatalog.defaultModel.id)
    }

    func testResolveOverrideOnlyWhenFileExists() throws {
        let s = TranscriptionSettings()

        var withMissing = s
        withMissing.modelPathOverride = "/no/such/model.gguf"
        XCTAssertNil(withMissing.resolvedModelPath())

        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("fake-\(UUID().uuidString).gguf")
        try Data([0]).write(to: tmp)
        defer { try? FileManager.default.removeItem(at: tmp) }

        var withReal = s
        withReal.modelPathOverride = tmp.path
        XCTAssertEqual(withReal.resolvedModelPath(), tmp.path)
    }

    func testExpectedModelPathIncludesQuantUnderTranscribeMac() {
        let url = ModelStore.expectedURL(for: ModelCatalog.defaultModel, quant: .q5_k_m)
        XCTAssertTrue(url.path.contains("TranscribeMac/Models"))
        XCTAssertEqual(url.lastPathComponent, "parakeet-unified-en-0.6b-Q5_K_M.gguf")
    }
}
