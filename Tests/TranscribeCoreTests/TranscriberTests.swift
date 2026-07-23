import XCTest
@testable import TranscribeCore

final class TranscriberTests: XCTestCase {

    func testBatchRunReturnsText() async throws {
        let t = Transcriber(engine: MockEngine())
        let text = try await t.transcribe([Float](repeating: 0, count: 16_000))
        XCTAssertFalse(text.isEmpty)
    }

    func testStreamingRevealsTextIncrementally() async throws {
        let t = Transcriber(engine: MockEngine())
        try await t.startStreaming()

        let first = try await t.feed([0.0])
        let second = try await t.feed([0.0])

        // Committed text should grow as chunks arrive.
        XCTAssertGreaterThanOrEqual(second.committed.count, first.committed.count)

        let final = try await t.finishStreaming()
        XCTAssertTrue(final.contains("mock transcript"))
    }

    func testTranscribeBufferBatch() async throws {
        let t = Transcriber(engine: MockEngine())
        let text = try await t.transcribeBuffer([Float](repeating: 0, count: 32_000),
                                                mode: .batch)
        XCTAssertFalse(text.isEmpty)
    }

    func testTranscribeBufferStreamingChunksAndFinalizes() async throws {
        let t = Transcriber(engine: MockEngine())
        // 3.5 s of audio at 16 kHz, chunked at 1 s → 4 feeds, then finalize.
        let text = try await t.transcribeBuffer([Float](repeating: 0, count: 56_000),
                                                mode: .streaming,
                                                chunk: 16_000)
        XCTAssertTrue(text.contains("mock transcript"))
    }

    func testEmptyBufferStreamingIsSafe() async throws {
        let t = Transcriber(engine: MockEngine())
        // No chunks fed; must not crash. MockEngine.finalizeStream returns the
        // full scripted text regardless of feeds, so we just assert it ran.
        let text = try await t.transcribeBuffer([], mode: .streaming)
        XCTAssertTrue(text.contains("mock transcript"))
    }
}
