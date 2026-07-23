// The real engine, backed by transcribe.cpp through its public C ABI
// (include/transcribe.h). Compiled only when the CTranscribe C-interop module is
// present — i.e. when the package was configured with the native library (see
// Package.swift / docs/integration.md). Without it, this file is inert and the
// app/CLI use MockEngine, so the default build needs no native dependency.
//
// The C happy path (from examples/hello.c) is five calls:
//   transcribe_open → transcribe_run → transcribe_full_text → transcribe_close
// Streaming (examples/hello_stream.c) is gated per-model by supports_streaming:
//   stream_begin → stream_feed* → stream_get_text → stream_finalize
//
// Threading: every method here runs inside the `Transcriber` actor, which
// serializes access — transcribe.cpp allows only one in-flight run per model.
//
// Text-pointer lifetime: pointers returned by transcribe_full_text /
// transcribe_stream_get_text are valid only until the next run/feed/finalize/
// close. We copy them into Swift `String`s immediately (String(cString:) copies).
#if canImport(CTranscribe)
import CTranscribe
import Foundation

public final class TranscribeCppEngine: TranscribeEngine {
    private var session: OpaquePointer?

    /// Loads the model and opens a session. `.auto` backend resolves to Metal on
    /// Apple Silicon (NULL params == library defaults, the version-proof choice).
    public init(modelPath: String) throws {
        var handle: OpaquePointer?
        let status = transcribe_open(modelPath, nil, nil, &handle)
        guard status == TRANSCRIBE_OK, let handle else {
            throw TranscribeCppError(status: status, context: "transcribe_open(\(modelPath))")
        }
        session = handle
    }

    deinit {
        if let session { transcribe_close(session) }
    }

    // MARK: - Batch

    public func run(_ pcm: [Float]) throws -> String {
        guard let session else { throw TranscribeCppError.closed }
        guard !pcm.isEmpty else { return "" }
        let status = pcm.withUnsafeBufferPointer { buffer in
            transcribe_run(session, buffer.baseAddress, Int32(buffer.count), nil)
        }
        guard status == TRANSCRIBE_OK else {
            throw TranscribeCppError(status: status, context: "transcribe_run")
        }
        return Self.copy(transcribe_full_text(session))
    }

    // MARK: - Streaming

    public func beginStream() throws {
        guard let session else { throw TranscribeCppError.closed }
        // Streaming is opt-in per model; pre-check so the failure is a clear
        // message rather than NOT_IMPLEMENTED from transcribe_stream_begin.
        var caps = transcribe_capabilities()
        transcribe_capabilities_init(&caps)
        let capStatus = transcribe_model_get_capabilities(transcribe_get_model(session), &caps)
        guard capStatus == TRANSCRIBE_OK, caps.supports_streaming else {
            throw TranscribeCppError.streamingUnsupported
        }
        let status = transcribe_stream_begin(session, nil, nil)
        guard status == TRANSCRIBE_OK else {
            throw TranscribeCppError(status: status, context: "transcribe_stream_begin")
        }
    }

    public func feed(_ pcm: [Float]) throws {
        guard let session else { throw TranscribeCppError.closed }
        guard !pcm.isEmpty else { return }
        var update = transcribe_stream_update()
        transcribe_stream_update_init(&update)
        let status = pcm.withUnsafeBufferPointer { buffer in
            transcribe_stream_feed(session, buffer.baseAddress, Int32(buffer.count), &update)
        }
        guard status == TRANSCRIBE_OK else {
            throw TranscribeCppError(status: status, context: "transcribe_stream_feed")
        }
    }

    public func snapshot() -> (committed: String, tentative: String) {
        guard let session else { return ("", "") }
        var text = transcribe_stream_text()
        transcribe_stream_text_init(&text)
        guard transcribe_stream_get_text(session, &text) == TRANSCRIBE_OK else { return ("", "") }
        return (Self.copy(text.committed_text), Self.copy(text.tentative_text))
    }

    public func finalizeStream() throws -> String {
        guard let session else { throw TranscribeCppError.closed }
        var update = transcribe_stream_update()
        transcribe_stream_update_init(&update)
        let status = transcribe_stream_finalize(session, &update)
        guard status == TRANSCRIBE_OK else {
            throw TranscribeCppError(status: status, context: "transcribe_stream_finalize")
        }
        return Self.copy(transcribe_full_text(session))
    }

    public func cancel() {
        // transcribe.cpp v0.1 exposes no synchronous cancel (only a per-run abort
        // callback). The Transcriber actor simply stops issuing calls; the next
        // run/stream_begin resets state.
    }

    // MARK: - Helpers

    /// Copy a C string into a Swift String (nil-safe). Copying matters: the
    /// library owns the buffer and may free/replace it on the next call.
    private static func copy(_ cString: UnsafePointer<CChar>?) -> String {
        guard let cString else { return "" }
        return String(cString: cString)
    }
}

/// Wraps a transcribe.cpp status code with a human-readable message from
/// `transcribe_status_string`.
public struct TranscribeCppError: Error, CustomStringConvertible {
    public let message: String

    init(status: transcribe_status, context: String) {
        let detail: String
        if let cString = transcribe_status_string(numericCast(status.rawValue)) {
            detail = String(cString: cString)
        } else {
            detail = "status \(status.rawValue)"
        }
        message = "\(context): \(detail)"
    }

    private init(_ message: String) { self.message = message }

    static let closed = TranscribeCppError("engine session is closed")
    static let streamingUnsupported =
        TranscribeCppError("this model does not support streaming; use batch mode or a streaming-capable model")

    public var description: String { message }
}
#endif
