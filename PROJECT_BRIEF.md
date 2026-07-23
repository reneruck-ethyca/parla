# Project Brief — TranscribeMac (context handoff)

This file exists so a **Claude Cowork** session picks up with full context
instead of a blank slate. It captures the decisions made in the chat that
produced this scaffold. Keep it in the project folder; edit as things change.

## Goal

A local, offline speech-to-text app for **macOS (Apple Silicon)**, in **Swift**,
using **transcribe.cpp** for inference. No cloud, no audio leaving the device.

## Decisions already made

- **Engine:** transcribe.cpp (ggml, Metal backend). Chosen for local GPU
  inference + wide model support; drop-in-ish whisper.cpp replacement.
- **Boundary:** transcribe.cpp is inference-only. It does NOT record, decode
  containers, or resample. The app owns capture + conversion + UI.
- **Capture stack:** native AVFoundation — `AVAudioEngine` input tap +
  `AVAudioConverter` to produce the required 16 kHz / mono / float32 PCM in a
  single step (handles both resample and downmix).
- **Concurrency:** a serializing `actor` (`Transcriber`) — transcribe.cpp 0.x
  allows only one in-flight run per model, and inference must stay off the main
  thread.
- **Binding seam:** all engine calls go through a `TranscribeEngine` protocol.
  `MockEngine` ships so the project builds/runs/tests without a model;
  `TranscribeCppEngine` (guarded by `#if canImport(Transcribe)`) is the real one.
- **App target:** built in Xcode (needs an .app bundle for mic Info.plist +
  entitlements). SwiftPM covers the core library + tests + CI.

## Decisions made in the Cowork session (2026-07-21)

1. **Streaming vs batch UX** — DECIDED: support *both*, switchable in Settings
   via `TranscriptionMode`. Batch is the default (record → transcribe on stop);
   streaming shows committed + tentative text live. The `Transcriber` actor's
   `transcribeBuffer(_:mode:)` and the view model handle both.
2. **Model choice + quant** — DECIDED: `ModelCatalog` ships three curated
   `handy-computer` models with a default of `parakeet-tdt-0.6b-v2` (English,
   batch, `Q5_K_M`). Models resolve from
   `~/Library/Application Support/TranscribeMac/Models/<id>.gguf`, an explicit
   settings override, or a bundled `model.gguf`. Nothing is committed to the repo.
3. **Binding path** — DECIDED + IMPLEMENTED: Option B (wrap the C header). There
   is no Swift binding upstream; the public interface is `include/transcribe.h`.
   `TranscribeCppEngine.swift` now implements the real engine (batch + streaming)
   against that C ABI via the opt-in `CTranscribe` C-interop module, guarded by
   `#if canImport(CTranscribe)`. Enable it by setting `TRANSCRIBE_CPP` /
   `TRANSCRIBE_LIB` (see docs/integration.md).
4. **Distribution** — still open (static link vs embedded `.xcframework`;
   signing/notarizing). Not needed until a real model is wired.
5. **Runtime default** — DECIDED: the real engine is the default, not the mock.
   `ModelDiscovery` scans standard locations (env `TRANSCRIBE_MODEL`, Settings
   override, `~/Library/Application Support/TranscribeMac/Models`, `~/Downloads`,
   cwd). No model / no native backend → the CLI prints guidance and exits(1); the
   app shows a `NoModelView` setup screen (download command, Reveal folder,
   Re-scan) with recording disabled. The mock is tests-only + explicit
   `--mock` (CLI) / `TRANSCRIBE_MOCK=1` (app).

## Still needs a Mac / the native library

- Building `libtranscribe` (Metal) and confirming the Swift binding symbols.
- Bundling/downloading a real `.gguf` and flipping off the mock.
- Running the SwiftUI app on device (mic permission prompt, capture → UI loop).
- Distribution / notarization.

## What this session delivered

- Core made cross-platform; `swift build` / `swift test` cover the library, the
  new feature logic, and a `transcribe-cli` executable (all green on `MockEngine`,
  Linux CI included).
- Step-5 features implemented: streaming/batch toggle, push-to-talk hotkey,
  transcript export (`.txt`/`.md` + auto-save), model picker in Settings.
- `transcribe-cli` + `WavFile` loader + `samples/tone-16k-mono.wav` give a
  runnable, no-mic, no-model end-to-end check.
- `project.yml` (XcodeGen) makes the macOS `.app` target reproducible.

## Next steps on the Mac

1. `swift build && swift test`, then `swift run transcribe-cli samples/tone-16k-mono.wav`.
2. `brew install xcodegen && xcodegen generate && open TranscribeMac.xcodeproj`;
   Run and confirm the capture → UI loop with the mock.
3. Build `libtranscribe` (Metal), set `TRANSCRIBE_CPP`/`TRANSCRIBE_LIB`, download
   a `.gguf` (`scripts/download-model.sh`), and run the real engine via the CLI.
4. Decide distribution (static vs `.xcframework`) and sign/notarize.

## How to use this in Cowork

Open Claude Desktop ▸ Cowork ▸ create a Project pointed at this folder, paste the
goal above as the project instructions, and start a session with step 1. Cowork
can build, run shell/cmake, and edit these files directly.
