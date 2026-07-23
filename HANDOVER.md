# TranscribeMac — Agent Handover

Last updated: 2026-07-23. This document orients the next agent (or human) picking
up the project. Read it top to bottom once; it captures state, the *why* behind
the structure, what is verified vs. not, and exactly what's left.

Companion docs: `PROJECT_BRIEF.md` (original goal + decision log), `README.md`
(user-facing build/run), `docs/integration.md` (wiring the native engine).

---

## 1. What this is

A local, offline speech-to-text app for macOS (Apple Silicon), in Swift, using
[transcribe.cpp](https://github.com/handy-computer/transcribe.cpp) (ggml/Metal)
for on-device inference. No audio leaves the machine. Pipeline:

```
AVAudioEngine tap → AVAudioConverter → [Float] 16 kHz mono → transcribe.cpp → SwiftUI
```

transcribe.cpp is inference-only; the app owns capture, conversion, and UI.

## 2. Current status (one paragraph)

**Update 2026-07-23 (session 2, on a real Mac): the full pipeline runs
end-to-end with the real engine.** libtranscribe is built (vendored submodule +
cmake, Metal, static), `swift build`/`swift test` are green (29 tests), and
`transcribe-cli` produces a real transcript on `jfk.wav` (exit 0). The **Xcode
app compiles, links the native engine, and launches to the recording UI** with
the downloaded model resolved. Live mic → transcript is the one thing not yet
verified (needs a human to speak; the harness can't). Two dev-setup changes were
required and are documented below: (a) `Package.swift` now auto-enables the
native backend when the vendored submodule is present on disk (so Xcode, which
can't see shell env vars, picks it up too); (b) the **dev build runs un-sandboxed**
because ad-hoc signing + app-sandbox aborts at launch — re-add the sandbox with a
real signing identity for App Store distribution (see App/TranscribeMac.entitlements).

Earlier baseline: `TranscribeCore` + `transcribe-cli` + tests build/pass against
the mock with no native dependency; the real engine is the runtime default and
opt-in at build time. When no model/native backend is present, the CLI exits with
guidance and the app shows a setup screen — neither silently fakes. Mock is
tests-only + explicit `--mock` / `TRANSCRIBE_MOCK=1`.

## 3. CRITICAL: how this was built and verified

Every session so far ran in a **Linux sandbox with no Swift toolchain and no
Xcode/AVFoundation** (swift.org and container registries are blocked by the
network allowlist; Swift isn't on apt/pip). Consequences the next agent must know:

- **`swift build` / `swift test` were NOT run here.** They were run by the *user*
  on their Mac for the package + CLI (build artifacts confirmed a clean compile
  and a working `transcribe-cli` binary). The **App/ target has never been
  compiled by anyone yet.**
- Verification method used instead: (a) algorithm logic validated in Python (WAV
  parse/encode, streaming reveal, chunk math), (b) the real C ABI pulled from the
  actual `include/transcribe.h` + `examples/hello*.c` via a `git clone` of the
  repo into the sandbox, (c) two adversarial compile-correctness review passes by
  a subagent over every Swift/Package/modulemap file (both returned 0 blocking
  issues).
- If you are also on Linux: you can edit and reason, and run the Python-level
  checks, but you cannot compile Swift. Ask the user to run `swift test` /
  Xcode, or work in an environment with a Swift toolchain.

**Bottom line: treat `App/` as reviewed-but-unbuilt. First Mac task is to open it
in Xcode and fix any compile errors, then report them back.**

## 4. Architecture

Everything hangs off one seam: the `TranscribeEngine` protocol (in
`Transcriber.swift`). Two conformers — `MockEngine` (fake, no deps) and
`TranscribeCppEngine` (real, C ABI). A serializing `actor Transcriber` wraps
whichever engine and keeps inference off the main thread (transcribe.cpp allows
one in-flight run per model). Capture, UI, export, settings are written once
against the seam.

Cross-platform boundary: all of `TranscribeCore` is plain Foundation and builds on
Linux, EXCEPT `AudioCapture.swift` (guarded `#if canImport(AVFoundation)`) and
`TranscribeCppEngine.swift` (guarded `#if canImport(CTranscribe)`). `App/` is
macOS-only and is NOT a SwiftPM target — it's compiled by Xcode.

### File map

| Path | Role | Builds on Linux? |
| --- | --- | --- |
| `Sources/TranscribeCore/Transcriber.swift` | `TranscribeEngine` protocol + `actor Transcriber` (+ `transcribeBuffer(mode:)`) | yes |
| `Sources/TranscribeCore/MockEngine.swift` | Fake engine (tests + `--mock`) | yes |
| `Sources/TranscribeCore/TranscribeCppEngine.swift` | **Real engine**, C ABI, `#if canImport(CTranscribe)` | inert unless native |
| `Sources/TranscribeCore/AudioCapture.swift` | AVAudioEngine+Converter → 16 kHz mono, `#if canImport(AVFoundation)` | inert on Linux |
| `Sources/TranscribeCore/WavFile.swift` | Dependency-free WAV read/write (16-bit + f32, downmix) | yes |
| `Sources/TranscribeCore/TranscriptionMode.swift` | `.streaming` / `.batch` | yes |
| `Sources/TranscribeCore/TranscriptionSettings.swift` | Codable settings (mode, model, quant, hotkey, export) | yes |
| `Sources/TranscribeCore/ModelCatalog.swift` | `Quant`, `ModelInfo`, `ModelCatalog`, `ModelStore` (verified HF repos) | yes |
| `Sources/TranscribeCore/ModelDiscovery.swift` | Scans standard locations; `.found`/`.notFound` + guidance | yes |
| `Sources/TranscribeCore/TranscriptExporter.swift` | Transcript → .txt/.md | yes |
| `Sources/TranscribeCLI/main.swift` | `transcribe-cli` (real by default, `--mock`, discovery, exit-with-guidance) | yes |
| `App/TranscribeApp.swift` | `@main`, `RootView` gating, engine factory, backend/mock flags | Xcode only |
| `App/NoModelView.swift` | Setup screen (download cmd, Reveal folder, Re-scan) | Xcode only |
| `App/TranscriptionView.swift` | `ContentView` + `@MainActor` view model (streaming/batch, PTT, export) | Xcode only |
| `App/SettingsView.swift` / `SettingsStore.swift` | ⌘, settings pane + persistence | Xcode only |
| `native/CTranscribe/{module.modulemap,shim.h}` | C-interop module over `transcribe.h` (opt-in) | n/a |
| `Package.swift` | Env-gated native target wiring | — |
| `project.yml` | XcodeGen spec for the `.app` target (+ shared scheme) | — |
| `scripts/download-model.sh` | Fetch a GGUF from Hugging Face into the models dir | — |
| `Tests/TranscribeCoreTests/*` | 5 files: Transcriber, WavFile, Exporter, Settings/Catalog, Discovery | yes |
| `samples/tone-16k-mono.wav` | Canonical 16 kHz mono test input | — |

## 5. Key decisions (see PROJECT_BRIEF §"Decisions" for full log)

- **Streaming AND batch**, switchable (`TranscriptionMode`); batch is default.
- **Binding = Option B (C header)**, not a Swift binding (none exists upstream).
  Real engine wraps `include/transcribe.h` via the `CTranscribe` module.
- **Default model** = `parakeet-unified-en-0.6b` @ `Q5_K_M` (best English WER,
  offline-only in this port). Streaming is gated per-model (`supports_streaming`);
  use `nemotron-3.5-asr-streaming-0.6b` for live.
- **Real engine is the runtime default**; mock is opt-in only.

## 6. How to build / test / run

```sh
# Package + CLI + tests (pure Swift, no native lib, no model) — works on Linux CI
swift build
swift test

# CLI, model-free fake (dev/UI/CI):
swift run transcribe-cli samples/tone-16k-mono.wav --mock

# App: generate + open in Xcode (macOS)
brew install xcodegen && xcodegen generate && open TranscribeMac.xcodeproj
#   TRANSCRIBE_MOCK=1 in the scheme's env runs the app on the mock (no model needed)
```

### Turning on the real engine (needs a Mac)

```sh
git submodule add https://github.com/handy-computer/transcribe.cpp vendor/transcribe.cpp
cmake -B vendor/transcribe.cpp/build -S vendor/transcribe.cpp && cmake --build vendor/transcribe.cpp/build
scripts/download-model.sh                        # parakeet-unified-en-0.6b Q5_K_M (~541 MB)

export TRANSCRIBE_CPP="$PWD/vendor/transcribe.cpp"
export TRANSCRIBE_LIB="$PWD/vendor/transcribe.cpp/build"
export DYLD_LIBRARY_PATH="$TRANSCRIBE_LIB"        # if libtranscribe is a .dylib
swift run transcribe-cli vendor/transcribe.cpp/samples/jfk.wav \
  --model ~/Library/Application\ Support/TranscribeMac/Models/parakeet-unified-en-0.6b-Q5_K_M.gguf
```

Setting the two env vars makes `Package.swift` add the `CTranscribe` target,
pass `-Xcc -I$TRANSCRIBE_CPP/include`, and link `-L$TRANSCRIBE_LIB -ltranscribe`,
flipping `#if canImport(CTranscribe)` on. For the Xcode app the equivalent build
settings are listed in `docs/integration.md §3`.

## 7. Real engine ↔ C ABI mapping (already implemented)

`TranscribeCppEngine.swift`, verified against the real `include/transcribe.h`:

| Swift | C |
| --- | --- |
| `init(modelPath:)` | `transcribe_open(path, NULL, NULL, &session)` |
| `run(_:)` | `transcribe_run` → `transcribe_full_text` |
| `beginStream()` | gate on `caps.supports_streaming` → `transcribe_stream_begin` |
| `feed(_:)` / `snapshot()` | `transcribe_stream_feed` / `transcribe_stream_get_text` |
| `finalizeStream()` | `transcribe_stream_finalize` → `transcribe_full_text` |
| `deinit` | `transcribe_close` |

Status enum: `TRANSCRIBE_OK == 0`. **Text-pointer lifetime**: results are valid
only until the next call, so each is copied into a Swift `String` immediately —
preserve that if you touch this file.

## 8. Model discovery + no-model behavior

`ModelDiscovery.discover(...)` priority: `TRANSCRIBE_MODEL` env → settings
override → selected model+quant file → any `.gguf` in `Models/`, `~/Downloads`,
cwd. Returns `.found(path, source)` or `.notFound(searched:)`.

- **CLI**: no model → prints `ModelDiscovery.guidance(...)` and `exit(1)`; no
  native backend → prints build steps and `exit(1)`. `--mock` bypasses.
- **App**: `RootView` shows `NoModelView` (setup screen) when backend or model is
  missing; recording is disabled until Re-scan finds a model.

## 9. Open work / next steps

Priority order for the next Mac-equipped session:

1. ~~**Compile `App/` in Xcode**~~ — DONE (2026-07-23). Builds clean; native
   engine linked (see §6 wiring). Also fixed a real concurrency bug: the audio
   tap's per-chunk `Task {}` didn't preserve order, so samples could be fed/
   appended out of order — now funneled through one ordered `AsyncStream`.
2. ~~**End-to-end real run (CLI)**~~ — DONE. `transcribe-cli jfk.wav` → true
   transcript, exit 0. **Still to do: run the app and speak into the mic** to
   confirm live capture → transcript (needs a human). If a crash dialog appears
   on app *quit* after recording, it's the same ggml-metal exit-teardown issue
   the CLI hit (fixed there with `_exit`); add an equivalent `_exit` on app
   termination if it shows.
3. **Real streaming test** with `nemotron-3.5-asr-streaming-0.6b` (the default
   parakeet-unified is offline-only; `beginStream()` will throw for it).
4. **CLI resampling**: `transcribe-cli` does not resample; it warns on non-16 kHz.
   Consider shelling to `ffmpeg` or documenting the limitation (app path already
   resamples via AVAudioConverter).
5. **Distribution** (still open): static link vs embedded `.xcframework`;
   signing + notarization. Decide before shipping the app.
6. **Optionally bundle a model** as `model.gguf` in the app, or add an in-app
   download button (today it's `scripts/download-model.sh` + Reveal folder).
7. **Push to GitHub / open PR**: blocked in-session — the engineering MCP
   connectors (GitHub, Slack, Jira, etc.) require OAuth authorization the sandbox
   can't perform. A human must authorize them (claude.ai connector settings, or
   `/mcp` in an interactive session). Repo is already `git init`'d with a
   `.gitignore`; CI workflow is ready at `.github/workflows/ci.yml`.

## 10. Gotchas / non-obvious things

- **Sandbox network is allowlisted**: github.com, pypi, npm, ubuntu archive OK;
  swift.org, raw.githubusercontent.com, and container registries are blocked. To
  read repo files, `git clone` from github.com works (used to fetch the header).
- **The `.xcodeproj` is generated** from `project.yml` and git-ignored. Re-run
  `xcodegen generate` after editing `project.yml`; don't hand-edit the project.
- **`.unsafeFlags` in Package.swift** (native path only) means this package can't
  be consumed as a *dependency* of another package. Fine as a root package.
- **parakeet-unified is offline-only** in transcribe.cpp v0.1 despite the model
  supporting streaming — messaging in Settings/README/docs reflects this.
- **Don't reintroduce a silent mock fallback** — that was explicitly removed; the
  product is pointless without a real model, so absence must be loud.
- **CI**: the CLI smoke test uses `--mock` (real default would exit non-zero with
  no model). Keep it that way.
- **Model filenames** follow `<id>-<QUANT>.gguf` (e.g.
  `parakeet-unified-en-0.6b-Q5_K_M.gguf`); `ModelStore`/`download-model.sh` agree.

## 11. Quick verification for a Linux agent (no Swift)

You can still sanity-check pure logic without a compiler, e.g. mirror `WavFile`
or `ModelDiscovery` behavior in Python, or `bash -n scripts/download-model.sh`.
For anything Swift-compiling, hand off to a Mac / ask the user to run `swift test`.
