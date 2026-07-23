# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

TranscribeMac (repo dir: `parla`) — a local, offline speech-to-text app for macOS
(Apple Silicon). Mic audio is captured/converted with AVFoundation, then transcribed
by [transcribe.cpp](https://github.com/handy-computer/transcribe.cpp) (ggml, Metal).
Nothing leaves the machine.

## Commands

```sh
swift build                                   # TranscribeCore + transcribe-cli
swift test                                    # full suite, green against MockEngine (also on Linux CI)
swift test --filter TranscriberTests          # one test class (XCTest)
swift test --filter TranscriberTests/testBatchRunReturnsText   # one test

# CLI (no mic/Mac needed). Real engine by default; --mock for a fake transcript:
swift run transcribe-cli samples/tone-16k-mono.wav --mock
swift run transcribe-cli samples/tone-16k-mono.wav --mock --mode streaming --out out.md --format md

# macOS app — SwiftPM can't build the .app bundle; generate the Xcode project:
brew install xcodegen && xcodegen generate && open TranscribeMac.xcodeproj
```

The `.xcodeproj` is gitignored — `project.yml` (XcodeGen) is the source of truth.
Re-run `xcodegen generate` after editing it.

## Architecture

Two layers, split on purpose:

- **`Sources/TranscribeCore`** — engine-agnostic, pure-Foundation logic. Builds and
  tests with no native library, no model, no Mac. The only Apple-only file
  (`AudioCapture.swift`, AVFoundation) is behind `#if canImport(AVFoundation)`, so
  `swift build`/`swift test` are green on Linux CI.
- **`App/`** — SwiftUI app (`@main`, views, `SettingsStore`). Xcode-only, since the
  mic needs an `.app` bundle with Info.plist + entitlements.

Key seams:

- **`TranscribeEngine` protocol** (`Transcriber.swift`) is the single boundary to
  the inference backend. Two conformers: `MockEngine` (always built) and
  `TranscribeCppEngine` (the real one, opt-in — see below). App/CLI/tests never
  depend on binding specifics.
- **`Transcriber` actor** serializes inference. transcribe.cpp 0.x allows only one
  in-flight run per model and inference must stay off the main thread — the actor
  gives both. Never call an engine directly from the audio tap.
- **`TranscribeCppEngine.swift` is the one file that changes if the C ABI moves.**
  It mirrors transcribe.cpp's `include/transcribe.h` 1:1 via the `CTranscribe`
  C-interop module.

### The audio contract

transcribe.cpp does **inference only** — it will not resample, downmix, or decode
containers. The app owns conversion and must hand the engine exactly **16 kHz,
mono, float32 PCM in [-1, 1]**. `AudioCapture` (AVAudioEngine tap + AVAudioConverter)
and `WavFile` both guarantee this. The CLI does *not* resample; feed it 16 kHz mono.

### Real engine is opt-in

The default build is pure-Swift (mock). The native backend compiles in only when
**both** env vars point at a built `libtranscribe`, which flips
`#if canImport(CTranscribe)` on:

```sh
export TRANSCRIBE_CPP=/abs/path/to/transcribe.cpp        # repo root (has include/)
export TRANSCRIBE_LIB=/abs/path/to/transcribe.cpp/build  # dir with libtranscribe.{dylib,a}
```

`Package.swift` reads these at evaluation time to add the `CTranscribe` target and
linker flags. Full recipe (including Xcode header/library search paths, since Xcode
ignores the env vars): `docs/integration.md`.

### No silent fallback

The real engine is the runtime default, not the mock. `ModelDiscovery` scans for a
`.gguf` (`TRANSCRIBE_MODEL` env → explicit override → selected model+quant →
loose `.gguf` in Models/Downloads/cwd). If no model or no native backend: the CLI
prints guidance and `exit(1)`; the app shows `NoModelView` with recording disabled.
The mock is reachable only via `--mock` (CLI) or `TRANSCRIBE_MOCK=1` (app). No model
is committed to the repo — download with `scripts/download-model.sh`.

### Streaming is gated per model

Batch works with every model. Streaming requires the model to advertise
`supports_streaming`; `beginStream()` throws otherwise. The default
`parakeet-unified-en-0.6b` is offline-only — use `nemotron-3.5-asr-streaming-0.6b`
for live dictation. `TranscriptionMode` (`.batch` / `.streaming`) is the switch.

## Context

`PROJECT_BRIEF.md` records the design decisions behind this scaffold (engine choice,
capture stack, concurrency model, binding path). `docs/integration.md` is the
authoritative guide for wiring the native backend and picking a model.
