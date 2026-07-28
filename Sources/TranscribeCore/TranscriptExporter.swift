import Foundation

/// Output format for a saved transcript.
public enum TranscriptFormat: String, CaseIterable, Codable, Sendable, Identifiable {
    case plainText
    case markdown

    public var id: String { rawValue }
    public var fileExtension: String { self == .markdown ? "md" : "txt" }
    public var title: String { self == .markdown ? "Markdown (.md)" : "Plain text (.txt)" }
}

/// Turns a transcript into file content and writes it to disk. Pure Foundation,
/// so it is fully unit-testable on any platform (this is where the brief's
/// "transcript-to-file export" feature actually lives; the SwiftUI layer only
/// supplies a save-panel URL).
public struct TranscriptExporter {
    public init() {}

    /// Render the transcript to a string in the requested format.
    /// - Parameters:
    ///   - transcript: the text to export.
    ///   - date: header timestamp (defaults to now; injectable for tests).
    ///   - model: optional model label to record in the header.
    public func render(_ transcript: String,
                       format: TranscriptFormat,
                       date: Date = Date(),
                       model: String? = nil) -> String {
        let body = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        let stamp = Self.timestamp(date)
        switch format {
        case .plainText:
            var lines = ["TranscribeMac transcript", "Recorded: \(stamp)"]
            if let model { lines.append("Model: \(model)") }
            lines.append(String(repeating: "-", count: 32))
            lines.append(body)
            return lines.joined(separator: "\n") + "\n"
        case .markdown:
            var lines = ["# TranscribeMac transcript", "", "*Recorded: \(stamp)*"]
            if let model { lines.append("*Model: \(model)*") }
            lines.append("")
            lines.append(body)
            return lines.joined(separator: "\n") + "\n"
        }
    }

    /// Render and write atomically to `url`. Returns the bytes written.
    @discardableResult
    public func write(_ transcript: String,
                      to url: URL,
                      format: TranscriptFormat,
                      date: Date = Date(),
                      model: String? = nil) throws -> Data {
        let text = render(transcript, format: format, date: date, model: model)
        let data = Data(text.utf8)
        try data.write(to: url, options: .atomic)
        return data
    }

    /// A default, filesystem-safe filename such as
    /// `transcript-2026-07-21-140355.txt`. `prefix` names the file family
    /// (`transcript` for interactive saves, `recording` for auto-saves).
    public func suggestedFileName(prefix: String = "transcript",
                                  format: TranscriptFormat,
                                  date: Date = Date()) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone.current
        f.dateFormat = "yyyy-MM-dd-HHmmss"
        return "\(prefix)-\(f.string(from: date)).\(format.fileExtension)"
    }

    private static func timestamp(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone.current
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f.string(from: date)
    }
}
