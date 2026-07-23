import Foundation

/// A GGUF quantization. transcribe.cpp names files `<slug>-<QUANT>.gguf`, e.g.
/// `parakeet-unified-en-0.6b-Q5_K_M.gguf`. Every `handy-computer` repo ships the
/// same six.
public enum Quant: String, CaseIterable, Codable, Sendable, Identifiable {
    case f32   = "F32"
    case f16   = "F16"
    case q8_0  = "Q8_0"
    case q6_k  = "Q6_K"
    case q5_k_m = "Q5_K_M"
    case q4_k_m = "Q4_K_M"

    public var id: String { rawValue }
    public var title: String { rawValue }

    /// Rough size/quality guidance for pickers.
    public var blurb: String {
        switch self {
        case .f32:   return "reference, largest"
        case .f16:   return "half precision"
        case .q8_0:  return "near-lossless"
        case .q6_k:  return "high quality"
        case .q5_k_m: return "best size/quality balance"
        case .q4_k_m: return "smallest, fastest"
        }
    }
}

/// A transcribe.cpp model hosted on Hugging Face under `handy-computer`. Verified
/// against the live repos (July 2026). Pure Foundation; no model required to build.
public struct ModelInfo: Identifiable, Hashable, Sendable, Codable {
    /// The model slug, also the on-disk file stem, e.g. `parakeet-unified-en-0.6b`.
    public let id: String
    public let displayName: String
    /// Human note about language coverage, e.g. "English" or "25+ languages".
    public let languages: String
    public let note: String
    /// The Hugging Face org owning the GGUF repos.
    public let org: String
    public let availableQuants: [Quant]
    public let defaultQuant: Quant
    /// The model itself can stream, even if transcribe.cpp v0.1 only decodes offline.
    public let modelSupportsStreaming: Bool

    public init(id: String, displayName: String, languages: String, note: String,
                org: String = "handy-computer",
                availableQuants: [Quant] = [.f32, .f16, .q8_0, .q6_k, .q5_k_m, .q4_k_m],
                defaultQuant: Quant = .q5_k_m,
                modelSupportsStreaming: Bool) {
        self.id = id
        self.displayName = displayName
        self.languages = languages
        self.note = note
        self.org = org
        self.availableQuants = availableQuants
        self.defaultQuant = defaultQuant
        self.modelSupportsStreaming = modelSupportsStreaming
    }

    /// The Hugging Face repo, e.g. `handy-computer/parakeet-unified-en-0.6b-gguf`.
    public var repo: String { "\(org)/\(id)-gguf" }

    /// On-disk / HF file name for a quant, e.g. `parakeet-unified-en-0.6b-Q5_K_M.gguf`.
    public func fileName(_ quant: Quant) -> String { "\(id)-\(quant.rawValue).gguf" }

    /// Direct Hugging Face download URL for a quant.
    public func downloadURL(_ quant: Quant) -> URL {
        URL(string: "https://huggingface.co/\(repo)/resolve/main/\(fileName(quant))")!
    }
}

/// Curated, verified defaults. transcribe.cpp v0.1 decodes **offline only** even
/// for streaming-capable models, so batch is the working mode today; the app's
/// streaming mode is a live preview backed by the mock until transcribe.cpp
/// exposes a streaming entry point.
public enum ModelCatalog {
    public static let all: [ModelInfo] = [
        ModelInfo(
            id: "parakeet-unified-en-0.6b",
            displayName: "Parakeet Unified 0.6B (English)",
            languages: "English",
            note: "Best English accuracy (WER ~1.58 @ Q5_K_M), 163× realtime on Metal. Recommended.",
            modelSupportsStreaming: true
        ),
        ModelInfo(
            id: "parakeet-tdt-0.6b-v2",
            displayName: "Parakeet TDT 0.6B v2 (English)",
            languages: "English",
            note: "Fast English batch model (WER ~1.7 @ Q5_K_M), 175× realtime on Metal.",
            modelSupportsStreaming: false
        ),
        ModelInfo(
            id: "nemotron-3.5-asr-streaming-0.6b",
            displayName: "Nemotron 3.5 ASR 0.6B (multilingual)",
            languages: "25+ languages, auto language detection",
            note: "Multilingual (WER ~3.1 @ Q5_K_M on LibriSpeech), 98× realtime on Metal.",
            modelSupportsStreaming: true
        ),
        ModelInfo(
            id: "whisper-small",
            displayName: "Whisper Small (multilingual + translate)",
            languages: "99 languages, translation to English",
            note: "Whisper small (WER ~3.37 @ Q5_K_M), supports translate + language detect.",
            modelSupportsStreaming: false
        ),
    ]

    /// Default: the best English model, offline. Q5_K_M is its best-WER quant.
    public static let defaultModel = all[0]

    public static func model(withID id: String) -> ModelInfo? {
        all.first { $0.id == id }
    }
}

/// Where models live on disk and how a model+quant resolves to a path.
///
/// Resolution order:
///   1. an explicit override path (Settings `modelPathOverride` / CLI `--model`)
///   2. `<Application Support>/TranscribeMac/Models/<id>-<QUANT>.gguf`
///   3. a `model.gguf` bundled in the app (handled by the app layer via Bundle)
public enum ModelStore {
    /// `~/Library/Application Support/TranscribeMac/Models` on macOS; the
    /// platform equivalent elsewhere so this is testable on Linux.
    public static func modelsDirectory(fileManager: FileManager = .default) -> URL {
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
        return base
            .appendingPathComponent("TranscribeMac", isDirectory: true)
            .appendingPathComponent("Models", isDirectory: true)
    }

    /// The conventional on-disk path for a model+quant (may not exist yet).
    public static func expectedURL(for model: ModelInfo, quant: Quant,
                                   fileManager: FileManager = .default) -> URL {
        modelsDirectory(fileManager: fileManager).appendingPathComponent(model.fileName(quant))
    }

    /// The first path that exists, or nil if the model isn't downloaded.
    /// `override` wins when present (used by `--model` and the settings picker).
    public static func resolve(model: ModelInfo, quant: Quant,
                               override: String? = nil,
                               fileManager: FileManager = .default) -> String? {
        if let override, !override.isEmpty {
            return fileManager.fileExists(atPath: override) ? override : nil
        }
        let url = expectedURL(for: model, quant: quant, fileManager: fileManager)
        return fileManager.fileExists(atPath: url.path) ? url.path : nil
    }
}
