import Foundation

/// A fake engine so the project builds, runs, and tests pass WITHOUT the native
/// library or a model. Swap in `TranscribeCppEngine` once the binding is wired.
public final class MockEngine: TranscribeEngine {
    private let script = "this is a mock transcript produced without any model"
    private var words: [String] = []
    private var index = 0

    public init() {}

    public func run(_ pcm: [Float]) throws -> String { script }

    public func beginStream() throws {
        words = script.split(separator: " ").map(String.init)
        index = 0
    }

    /// Reveal one more word per fed chunk, so the UI shows live progress.
    public func feed(_ pcm: [Float]) throws {
        if index < words.count { index += 1 }
    }

    public func snapshot() -> (committed: String, tentative: String) {
        let committed = words.prefix(index).joined(separator: " ")
        let tentative = index < words.count ? " " + words[index] : ""
        return (committed, tentative)
    }

    public func finalizeStream() throws -> String {
        words.joined(separator: " ")
    }

    public func cancel() {}
}
