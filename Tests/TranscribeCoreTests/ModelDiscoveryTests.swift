import XCTest
@testable import TranscribeCore

final class ModelDiscoveryTests: XCTestCase {

    private func tempDir() -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("disco-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func touch(_ url: URL) {
        FileManager.default.createFile(atPath: url.path, contents: Data([0]))
    }

    func testEnvVarWins() throws {
        let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("explicit.gguf"); touch(file)

        let r = ModelDiscovery.discover(
            environment: [ModelDiscovery.envKey: file.path],
            directoriesOverride: [tempDir()]
        )
        XCTAssertEqual(r, .found(path: file.path, source: ModelDiscovery.envKey))
    }

    func testOverridePathWhenExists() throws {
        let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("model.gguf"); touch(file)

        let r = ModelDiscovery.discover(override: file.path,
                                        environment: [:],
                                        directoriesOverride: [dir])
        XCTAssertEqual(r.path, file.path)
    }

    func testFindsLooseGgufInDirectory() throws {
        let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("whisper-small-Q5_K_M.gguf"); touch(file)

        let r = ModelDiscovery.discover(environment: [:], directoriesOverride: [dir])
        // contentsOfDirectory returns paths with the /private symlink resolved;
        // compare resolved paths so /var vs /private/var doesn't fail the match.
        let got = try XCTUnwrap(r.path)
        XCTAssertEqual(URL(fileURLWithPath: got).resolvingSymlinksInPath().path,
                       file.resolvingSymlinksInPath().path)
    }

    func testPrefersFileMatchingSelectedModel() throws {
        let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        touch(dir.appendingPathComponent("aaa-other.gguf")) // sorts first alphabetically
        let wanted = dir.appendingPathComponent("parakeet-unified-en-0.6b-Q5_K_M.gguf")
        touch(wanted)

        let r = ModelDiscovery.discover(
            preferredModel: ModelCatalog.model(withID: "parakeet-unified-en-0.6b"),
            preferredQuant: .q5_k_m,
            environment: [:],
            directoriesOverride: [dir]
        )
        XCTAssertEqual(r.path, wanted.path) // matched by id, not alphabetical order
    }

    func testNotFoundListsSearchedDirs() {
        let empty = tempDir(); defer { try? FileManager.default.removeItem(at: empty) }
        let r = ModelDiscovery.discover(environment: [:], directoriesOverride: [empty])
        XCTAssertEqual(r, .notFound(searched: [empty.path]))
        XCTAssertNil(r.path)
    }

    func testGuidanceMentionsCommandAndModelsDir() {
        let g = ModelDiscovery.guidance(searched: ["/tmp/x"])
        XCTAssertTrue(g.contains("download-model.sh"))
        XCTAssertTrue(g.contains("parakeet-unified-en-0.6b"))
        XCTAssertTrue(g.contains("/tmp/x"))
        XCTAssertTrue(g.contains("TranscribeMac/Models"))
    }

    func testDownloadCommandFormat() {
        let cmd = ModelDiscovery.downloadCommand(
            model: ModelCatalog.defaultModel, quant: .q8_0)
        XCTAssertEqual(cmd, "scripts/download-model.sh parakeet-unified-en-0.6b Q8_0")
    }
}
