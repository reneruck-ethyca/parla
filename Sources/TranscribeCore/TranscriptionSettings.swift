import Foundation

/// Plain, cross-platform settings value. The SwiftUI layer wraps this in an
/// `@AppStorage`-backed observable; the core stays free of Combine/SwiftUI so it
/// compiles and tests on Linux. Codable so the app can persist it as JSON.
public struct TranscriptionSettings: Codable, Equatable, Sendable {
    public var mode: TranscriptionMode
    public var modelID: String
    public var quant: Quant
    /// Optional explicit path to a `.gguf`, overriding the on-disk convention.
    public var modelPathOverride: String?
    /// Hold the hotkey to talk (push-to-talk) vs. press once to toggle.
    public var holdToTalk: Bool
    /// Automatically write the transcript to disk when a session finishes.
    public var autoExport: Bool
    /// Export format for saved transcripts.
    public var exportFormat: TranscriptFormat
    /// Base directory for auto-saved recordings. `nil` → `~/Documents/parla`.
    /// Tilde-prefixed paths are expanded by the caller.
    public var exportDirectory: String?

    public init(mode: TranscriptionMode = .batch,
                modelID: String = ModelCatalog.defaultModel.id,
                quant: Quant = .q5_k_m,
                modelPathOverride: String? = nil,
                holdToTalk: Bool = false,
                autoExport: Bool = true,
                exportFormat: TranscriptFormat = .plainText,
                exportDirectory: String? = nil) {
        self.mode = mode
        self.modelID = modelID
        self.quant = quant
        self.modelPathOverride = modelPathOverride
        self.holdToTalk = holdToTalk
        self.autoExport = autoExport
        self.exportFormat = exportFormat
        self.exportDirectory = exportDirectory
    }

    /// The catalog entry for the selected id, falling back to the default.
    public var selectedModel: ModelInfo {
        ModelCatalog.model(withID: modelID) ?? ModelCatalog.defaultModel
    }

    /// Resolve the model to an on-disk path, or nil if it isn't downloaded.
    public func resolvedModelPath(fileManager: FileManager = .default) -> String? {
        ModelStore.resolve(model: selectedModel,
                           quant: quant,
                           override: modelPathOverride,
                           fileManager: fileManager)
    }

    // JSON round-trip helpers for the app's persistence layer.
    public func encoded() throws -> Data {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try enc.encode(self)
    }

    public static func decoded(from data: Data) throws -> TranscriptionSettings {
        try JSONDecoder().decode(TranscriptionSettings.self, from: data)
    }
}
