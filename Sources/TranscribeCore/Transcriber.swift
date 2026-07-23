import Foundation

/// The minimal surface transcribe.cpp exposes, isolated behind a protocol so
/// the app never depends on binding specifics. Conformers: `MockEngine` (built
/// in) and `TranscribeCppEngine` (the real binding, once wired).
public protocol TranscribeEngine {
    // Batch: one-shot transcription of a complete utterance.
    func run(_ pcm: [Float]) throws -> String

    // Streaming: feed chunks, read committed (stable) + tentative (in-flight) text.
    func beginStream() throws
    func feed(_ pcm: [Float]) throws
    func snapshot() -> (committed: String, tentative: String)
    func finalizeStream() throws -> String
    func cancel()
}

/// Serializes inference for one model. transcribe.cpp 0.x permits only one
/// in-flight run per model, and inference must stay off the main thread — an
/// actor gives you both (calls queue; work runs on the cooperative pool).
/// For real parallelism, use one Transcriber per model.
public actor Transcriber {
    private let engine: TranscribeEngine

    public init(engine: TranscribeEngine) {
        self.engine = engine
    }

    public func transcribe(_ pcm: [Float]) throws -> String {
        try engine.run(pcm)
    }

    /// Mode-aware transcription of a complete buffer. `.batch` calls the engine
    /// once; `.streaming` opens a stream, feeds fixed-size chunks (default 1 s at
    /// 16 kHz), and finalizes. Used by `transcribe-cli` and covered by tests.
    public func transcribeBuffer(_ pcm: [Float],
                                 mode: TranscriptionMode,
                                 chunk: Int = 16_000) throws -> String {
        switch mode {
        case .batch:
            return try engine.run(pcm)
        case .streaming:
            try engine.beginStream()
            var i = 0
            let step = max(1, chunk)
            while i < pcm.count {
                let end = Swift.min(i + step, pcm.count)
                try engine.feed(Array(pcm[i..<end]))
                i = end
            }
            return try engine.finalizeStream()
        }
    }

    public func startStreaming() throws {
        try engine.beginStream()
    }

    public func feed(_ pcm: [Float]) throws -> (committed: String, tentative: String) {
        try engine.feed(pcm)
        return engine.snapshot()
    }

    public func finishStreaming() throws -> String {
        try engine.finalizeStream()
    }

    public func cancel() {
        engine.cancel()
    }
}
