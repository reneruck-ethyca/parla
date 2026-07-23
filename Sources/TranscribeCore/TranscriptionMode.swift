import Foundation

/// Resolves brief open-question #1 (streaming vs batch) by supporting *both*
/// behind one switch.
///
/// - `.streaming`: feed chunks as they arrive; the UI shows committed + tentative
///   text updating live. Pair with a streaming model (e.g. `moonshine-streaming`).
/// - `.batch`: buffer the whole utterance, transcribe once on stop. Lower overhead,
///   often higher quality. Pair with a batch model (e.g. `parakeet-tdt-0.6b-v2`).
public enum TranscriptionMode: String, CaseIterable, Codable, Sendable, Identifiable {
    case streaming
    case batch

    public var id: String { rawValue }

    /// Human-facing label for pickers.
    public var title: String {
        switch self {
        case .streaming: return "Streaming (live)"
        case .batch: return "Batch (record then transcribe)"
        }
    }

    /// One-line description for settings UI.
    public var detail: String {
        switch self {
        case .streaming:
            return "Text appears as you speak. Best with a streaming model."
        case .batch:
            return "Records first, transcribes on stop. Best with a batch model."
        }
    }
}
