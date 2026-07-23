import Foundation
import TranscribeCore
#if canImport(Glibc)
import Glibc   // exit(_:)
#elseif canImport(Darwin)
import Darwin  // exit(_:)
#endif

// A tiny, dependency-free CLI that runs a WAV through the transcription core.
// By default it uses the REAL transcribe.cpp engine: it discovers a model in the
// standard locations (or takes --model) and errors out with guidance if none is
// found or the native backend wasn't built in. Pass --mock for a model-free fake
// transcript (dev/CI/UI checks).
//
// Usage:
//   transcribe-cli <file.wav> [--mode batch|streaming] [--model <path.gguf>]
//                             [--out <file>] [--format txt|md] [--mock] [--quiet]

func stderr(_ s: String) {
    try? FileHandle.standardError.write(contentsOf: Data(s.utf8))
}

func fail(_ message: String) -> Never {
    stderr("error: " + message + "\n")
    terminate(1)
}

/// Flush our own stdio, then hard-exit. transcribe.cpp's ggml-metal backend
/// installs C++ static destructors that free the Metal device at process exit;
/// running them during Swift's async-main teardown aborts (SIGABRT) even though
/// the transcript is already produced. We're terminating anyway, so `_exit`
/// skips them after we've flushed our own output.
/// ponytail: `_exit` skips ALL atexit/global cleanup — fine for a short-lived
/// CLI; if the library ever grows a graceful-shutdown call, invoke it first.
func terminate(_ code: Int32) -> Never {
    fflush(stdout)
    fflush(stderr)
    _exit(code)
}

func printUsage() {
    let usage = """
    transcribe-cli — run a 16 kHz mono WAV through TranscribeCore.

    USAGE:
      transcribe-cli <file.wav> [options]

    OPTIONS:
      --mode <batch|streaming>   Transcription mode (default: batch)
      --model <path.gguf>        Explicit model file (otherwise auto-discovered
                                 in ~/Library/Application Support/TranscribeMac/
                                 Models, ~/Downloads, and the current directory)
      --mock                     Use the fake engine (no model needed; dev/CI)
      --out <file>               Also write the transcript to this file
      --format <txt|md>          Export format when --out is used (default: txt)
      --quiet                    Print only the transcript
      -h, --help                 Show this help

    Without --mock (and without a discoverable model / native backend) the CLI
    prints where to get a model and exits non-zero.
    """
    print(usage)
}

// MARK: - Parse arguments

var args = Array(CommandLine.arguments.dropFirst())
if args.isEmpty || args.contains("-h") || args.contains("--help") {
    printUsage()
    terminate(args.isEmpty ? 1 : 0)
}

var wavPath: String?
var mode: TranscriptionMode = .batch
var modelPath: String?
var outPath: String?
var format: TranscriptFormat = .plainText
var quiet = false
var useMock = false

var it = args.makeIterator()
while let arg = it.next() {
    switch arg {
    case "--mode":
        guard let v = it.next(), let m = TranscriptionMode(rawValue: v) else {
            fail("--mode expects 'batch' or 'streaming'")
        }
        mode = m
    case "--mock":
        useMock = true
    case "--model":
        guard let v = it.next() else { fail("--model expects a path") }
        modelPath = v
    case "--out":
        guard let v = it.next() else { fail("--out expects a path") }
        outPath = v
    case "--format":
        guard let v = it.next() else { fail("--format expects 'txt' or 'md'") }
        format = (v == "md" || v == "markdown") ? .markdown : .plainText
    case "--quiet":
        quiet = true
    default:
        if arg.hasPrefix("-") { fail("unknown option: \(arg)") }
        if wavPath != nil { fail("unexpected extra argument: \(arg)") }
        wavPath = arg
    }
}

guard let wavPath else { fail("no input WAV given") }

func note(_ s: String) { if !quiet { stderr(s + "\n") } }

// MARK: - Load audio

let wav: WavFile
do {
    wav = try WavFile(contentsOf: URL(fileURLWithPath: wavPath))
} catch {
    fail("could not read WAV: \(error)")
}

note("file:     \(wavPath)")
note(String(format: "audio:    %d Hz, %d ch, %.2fs (%d samples)",
            wav.sampleRate, wav.channelCount, wav.duration, wav.frameCount))
if !wav.isSixteenKMono {
    note("warning:  transcribe.cpp expects 16 kHz mono. This file is \(wav.sampleRate) Hz; "
       + "the live app resamples with AVAudioConverter, but this CLI does not.")
}

// MARK: - Build the engine

let engine: TranscribeEngine = resolveEngine(explicitModel: modelPath, useMock: useMock, note: note)
note("mode:     \(mode.rawValue)")

// MARK: - Run

let transcriber = Transcriber(engine: engine)
let transcript: String
do {
    transcript = try await transcriber.transcribeBuffer(wav.samples, mode: mode)
} catch {
    fail("transcription failed: \(error)")
}

if quiet {
    print(transcript)
} else {
    note(String(repeating: "-", count: 40))
    print(transcript)
}

// MARK: - Optional export

if let outPath {
    let exporter = TranscriptExporter()
    do {
        try exporter.write(transcript, to: URL(fileURLWithPath: outPath), format: format)
        note("saved:    \(outPath)")
    } catch {
        fail("could not write --out file: \(error)")
    }
}

// Explicit clean exit (see terminate): the implicit end-of-main exit(0) would
// otherwise abort in ggml-metal's static destructors.
terminate(0)

// MARK: - Engine selection

/// The real engine is the default. `--mock` opts into the fake. Otherwise we
/// require the native backend AND a discoverable model, and exit with guidance
/// if either is missing — there's no silent fallback.
func resolveEngine(explicitModel: String?, useMock: Bool, note: (String) -> Void) -> TranscribeEngine {
    if useMock {
        note("engine:   mock (--mock)")
        return MockEngine()
    }
    #if canImport(CTranscribe)
    let cwd = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    let resolution = ModelDiscovery.discover(
        preferredModel: ModelCatalog.defaultModel,
        preferredQuant: .q5_k_m,
        override: explicitModel,
        extraDirectories: [cwd]
    )
    switch resolution {
    case let .found(path, source):
        do {
            let real = try TranscribeCppEngine(modelPath: path)
            note("engine:   transcribe.cpp — \(path) (\(source))")
            return real
        } catch {
            fail("failed to load model at \(path): \(error)")
        }
    case let .notFound(searched):
        stderr("\n" + ModelDiscovery.guidance(searched: searched) + "\n\n")
        stderr("(For a model-free fake transcript, re-run with --mock.)\n")
        terminate(1)
    }
    #else
    _ = explicitModel
    fail("""
    this build has no native transcribe.cpp backend, so it cannot transcribe.
    Build it and set the env vars (see docs/integration.md):
      export TRANSCRIBE_CPP=/path/to/transcribe.cpp
      export TRANSCRIBE_LIB=/path/to/transcribe.cpp/build
    …then rebuild. Or run a model-free fake transcript with --mock.
    """)
    #endif
}
