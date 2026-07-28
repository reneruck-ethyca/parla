import XCTest
@testable import TranscribeCore

final class TranscriptExporterTests: XCTestCase {
    private let exporter = TranscriptExporter()
    private let date = Date(timeIntervalSince1970: 1_700_000_000)

    func testPlainTextRenderContainsHeaderAndBody() {
        let text = exporter.render("hello world", format: .plainText, date: date, model: "Parakeet")
        XCTAssertTrue(text.contains("TranscribeMac transcript"))
        XCTAssertTrue(text.contains("Recorded:"))
        XCTAssertTrue(text.contains("Model: Parakeet"))
        XCTAssertTrue(text.contains("hello world"))
        XCTAssertTrue(text.hasSuffix("\n"))
    }

    func testMarkdownRenderUsesHeadings() {
        let text = exporter.render("hello", format: .markdown, date: date)
        XCTAssertTrue(text.hasPrefix("# TranscribeMac transcript"))
        XCTAssertTrue(text.contains("*Recorded:"))
        XCTAssertFalse(text.contains("Model:")) // no model passed
        XCTAssertTrue(text.contains("hello"))
    }

    func testRenderTrimsWhitespace() {
        let text = exporter.render("   padded   \n", format: .plainText, date: date)
        XCTAssertTrue(text.contains("padded"))
        XCTAssertFalse(text.contains("   padded"))
    }

    func testSuggestedFileNameExtensions() {
        XCTAssertTrue(exporter.suggestedFileName(format: .plainText).hasSuffix(".txt"))
        XCTAssertTrue(exporter.suggestedFileName(format: .markdown).hasSuffix(".md"))
        XCTAssertTrue(exporter.suggestedFileName(format: .plainText).hasPrefix("transcript-"))
    }

    func testSuggestedFileNameCustomPrefix() {
        let name = exporter.suggestedFileName(prefix: "recording", format: .plainText, date: date)
        XCTAssertTrue(name.hasPrefix("recording-"))
        XCTAssertTrue(name.hasSuffix(".txt"))
    }

    func testWriteThenReadBack() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("exporter-test-\(UUID().uuidString).txt")
        defer { try? FileManager.default.removeItem(at: url) }

        try exporter.write("round trip", to: url, format: .plainText, date: date)
        let read = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(read.contains("round trip"))
    }
}
