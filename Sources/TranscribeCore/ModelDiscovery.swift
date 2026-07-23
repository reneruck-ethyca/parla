import Foundation

/// Result of looking for a usable `.gguf` on disk.
public enum ModelResolution: Equatable {
    /// A model file was found. `source` is a short human label of where.
    case found(path: String, source: String)
    /// Nothing found; `searched` lists the directories that were checked.
    case notFound(searched: [String])

    public var path: String? {
        if case let .found(path, _) = self { return path }
        return nil
    }
}

/// Finds a transcribe.cpp model in the standard places so the app/CLI can run
/// the real engine without the user hand-wiring a path. Pure Foundation →
/// testable on any platform.
///
/// Priority:
///   1. `TRANSCRIBE_MODEL` env var (explicit file)
///   2. an explicit override (Settings `modelPathOverride` / CLI `--model`)
///   3. the selected model+quant's conventional file in the Models dir
///   4. any `.gguf` in the Models dir, then Downloads, then extra dirs
///      (a file whose name matches the selected model id wins)
public enum ModelDiscovery {
    public static let envKey = "TRANSCRIBE_MODEL"

    /// Directories scanned for loose `.gguf` files, in order.
    public static func searchDirectories(extra: [URL] = [],
                                         fileManager: FileManager = .default) -> [URL] {
        var dirs = [ModelStore.modelsDirectory(fileManager: fileManager)]
        if let downloads = fileManager.urls(for: .downloadsDirectory, in: .userDomainMask).first {
            dirs.append(downloads)
        }
        dirs.append(contentsOf: extra)
        // De-dup while preserving order.
        var seen = Set<String>()
        return dirs.filter { seen.insert($0.standardizedFileURL.path).inserted }
    }

    public static func discover(preferredModel: ModelInfo? = nil,
                                preferredQuant: Quant? = nil,
                                override: String? = nil,
                                environment: [String: String] = ProcessInfo.processInfo.environment,
                                extraDirectories: [URL] = [],
                                directoriesOverride: [URL]? = nil,
                                fileManager: FileManager = .default) -> ModelResolution {
        // 1. explicit env var
        if let p = environment[envKey], !p.isEmpty, fileManager.fileExists(atPath: p) {
            return .found(path: p, source: envKey)
        }
        // 2. explicit override
        if let o = override, !o.isEmpty, fileManager.fileExists(atPath: o) {
            return .found(path: o, source: "configured path")
        }
        // `directoriesOverride` replaces the default set entirely (used by tests).
        let dirs = directoriesOverride
            ?? searchDirectories(extra: extraDirectories, fileManager: fileManager)
        // 3. selected model+quant's conventional filename, in any search dir.
        //    Searching `dirs` (not just modelsDirectory) means directoriesOverride
        //    fully controls discovery; in production the real Models dir is dirs[0],
        //    so an installed model is still found exactly as before.
        if let m = preferredModel, let q = preferredQuant {
            let fileName = ModelStore.expectedURL(for: m, quant: q, fileManager: fileManager).lastPathComponent
            for dir in dirs {
                let url = dir.appendingPathComponent(fileName)
                if fileManager.fileExists(atPath: url.path) {
                    return .found(path: url.path, source: "selected model")
                }
            }
        }
        // 4. any .gguf, preferring a name that matches the selected model id
        var candidates: [String] = []
        for dir in dirs { candidates.append(contentsOf: ggufFiles(in: dir, fileManager: fileManager)) }
        if let m = preferredModel,
           let match = candidates.first(where: {
               URL(fileURLWithPath: $0).lastPathComponent.hasPrefix(m.id)
           }) {
            return .found(path: match, source: "models folder")
        }
        if let first = candidates.first {
            return .found(path: first, source: "models folder")
        }
        return .notFound(searched: dirs.map { $0.path })
    }

    static func ggufFiles(in dir: URL, fileManager: FileManager) -> [String] {
        guard let items = try? fileManager.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: nil) else { return [] }
        return items
            .filter { $0.pathExtension.lowercased() == "gguf" }
            .map { $0.path }
            .sorted()
    }

    /// The recommended one-line download command.
    public static func downloadCommand(model: ModelInfo = ModelCatalog.defaultModel,
                                       quant: Quant = .q5_k_m) -> String {
        "scripts/download-model.sh \(model.id) \(quant.rawValue)"
    }

    /// Shared, human-readable guidance for the "no model" case — printed by the
    /// CLI and shown in the app's setup screen.
    public static func guidance(searched: [String],
                                model: ModelInfo = ModelCatalog.defaultModel,
                                quant: Quant = .q5_k_m,
                                fileManager: FileManager = .default) -> String {
        var lines = ["No transcribe.cpp model (.gguf) found."]
        if !searched.isEmpty {
            lines.append("Searched:")
            for s in searched { lines.append("  • \(s)") }
        }
        lines.append("")
        lines.append("Get the recommended model (~541 MB):")
        lines.append("  \(downloadCommand(model: model, quant: quant))")
        lines.append("")
        lines.append("Or drop any GGUF from https://huggingface.co/handy-computer into:")
        lines.append("  \(ModelStore.modelsDirectory(fileManager: fileManager).path)")
        return lines.joined(separator: "\n")
    }
}
