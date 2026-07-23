# TranscribeMac

A local, on-device speech-to-text app for macOS. Microphone audio is captured
and converted with native AVFoundation, then transcribed by
[transcribe.cpp](https://github.com/handy-computer/transcribe.cpp) (ggml, Metal).
Nothing leaves the machine.

## Pipeline

```
AVAudioEngine tap ─► AVAudioConverter ─► [Float] 16 kHz mono ─► transcribe.cpp ─► SwiftUI
  (48 kHz stereo)    (resample+downmix)     (the contract)        (Metal)      (@Published)
```

transcribe.cpp does inference only — it will not resample, downmix, or decode
containers. `AudioCapture` delivers exactly what it wants: 16 kHz, mono,
float32 PCM in [-1, 1].

## Layout

| Path | What it is |
| --- | --- |
| `Sources/TranscribeCore/AudioCapture.swift` | AVAudioEngine + AVAudioConverter → 16 kHz mono chunks (guarded `#if canImport(AVFoundation)`) |
| `Sources/TranscribeCore/Transcriber.swift` | `TranscribeEngine` protocol + serializing `actor`, incl. mode-aware `transcribeBuffer` |
| `Sources/TranscribeCore/TranscriptionMode.swift` | `.streaming` / `.batch` switch |
| `Sources/TranscribeCore/TranscriptionSettings.swift` | Codable settings (mode, model, hotkey, export) |
| `Sources/TranscribeCore/ModelCatalog.swift` | Recommended models + on-disk path resolution |
| `Sources/TranscribeCore/TranscriptExporter.swift` | Transcript → `.txt` / `.md` file |
| `Sources/TranscribeCore/WavFile.swift` | Dependency-free 16-bit/float WAV read + write |
| `Sources/TranscribeCore/MockEngine.swift` | Fake engine so everything builds/runs without a model |
| `Sources/TranscribeCore/TranscribeCppEngine.swift` | Real engine, guarded by `#if canImport(Transcribe)` |
| `Sources/TranscribeCLI/main.swift` | `transcribe-cli` — run a WAV through the core, no mic/Mac needed |
| `App/` | SwiftUI views, settings, view model, `@main` app, Info.plist, entitlements |
| `Tests/` | Core + feature tests, running against `MockEngine` |
| `samples/tone-16k-mono.wav` | A canonical 16 kHz mono WAV to feed the CLI |
| `project.yml` | XcodeGen spec for the macOS `.app` target |
| `docs/integration.md` | Wiring the transcribe.cpp binding + choosing a model |

## Build & test the core (no model, no Mac required)

```sh
swift build          # builds TranscribeCore + transcribe-cli
swift test           # core + feature tests, all green against MockEngine
```

Everything except `AudioCapture` (AVFoundation) and the SwiftUI `App/` is
cross-platform, so this is CI-friendly on Linux too — the Apple-only file is
compiled behind `#if canImport(AVFoundation)`.

## Run the CLI

The CLI runs the **real engine by default**: it auto-discovers a model (or takes
`--model`) and, if none is found or the native backend isn't built in, prints
where to get one and exits non-zero — it never silently fakes. Pass `--mock` for
a model-free fake transcript (dev/CI/UI checks):

```sh
# Real engine — needs the native backend built + a model (see "Wire the real engine")
swift run transcribe-cli my-recording.wav
swift run transcribe-cli my-recording.wav --model ~/Library/Application\ Support/TranscribeMac/Models/parakeet-unified-en-0.6b-Q5_K_M.gguf

# Model-free fake, for checking the WAV → engine → text plumbing:
swift run transcribe-cli samples/tone-16k-mono.wav --mock
swift run transcribe-cli samples/tone-16k-mono.wav --mock --mode streaming --out out.md --format md
```

## Run the app

The SwiftUI app needs an `.app` bundle (for the mic-permission Info.plist and
entitlements). Fast path with [XcodeGen](https://github.com/yonaskolb/XcodeGen):

```sh
brew install xcodegen
xcodegen generate            # writes TranscribeMac.xcodeproj from project.yml
open TranscribeMac.xcodeproj # then Run
```

`project.yml` wires `App/*.swift`, the Info.plist, the entitlements, and a local
dependency on the `TranscribeCore` package. Or do it by hand: **File ▸ New ▸
Project ▸ macOS ▸ App** (SwiftUI), add the files from `App/`, add this package as
a local Swift Package dependency, set `NSMicrophoneUsageDescription` and enable
**App Sandbox ▸ Audio Input**.

The app runs the real engine by default. On launch it scans the standard model
locations; if none is found (or the native backend isn't built in) it shows a
setup screen with the download command, a Reveal-Models-folder button, and
Re-scan — recording stays disabled until a model appears. For a model-free UI
demo, launch with `TRANSCRIBE_MOCK=1`.

## Features

- **Streaming and batch**, switchable in Settings (⌘,). Streaming shows
  committed + tentative text live; batch records then transcribes on stop.
- **Push-to-talk or toggle** — hold Space to talk, or press to start/stop.
- **Export** the transcript to `.txt` or `.md`, with optional auto-save on stop.
- **Model picker + quantization** in Settings; resolves a `.gguf` from
  `~/Library/Application Support/TranscribeMac/Models/` (or a bundled `model.gguf`).

## Get a model

Real, WER-validated GGUFs live on Hugging Face under
[`handy-computer`](https://huggingface.co/handy-computer). Download one with:

```sh
scripts/download-model.sh                                   # parakeet-unified-en-0.6b, Q5_K_M
scripts/download-model.sh whisper-small Q8_0                # multilingual + translate
scripts/download-model.sh nemotron-3.5-asr-streaming-0.6b   # 25+ languages
```

| Model | Languages | Notes |
| --- | --- | --- |
| `parakeet-unified-en-0.6b` | English | **Default.** WER ~1.58 @ Q5_K_M, 163× realtime (Metal). |
| `parakeet-tdt-0.6b-v2` | English | Fast batch model, 175× realtime. |
| `nemotron-3.5-asr-streaming-0.6b` | 25+ | Multilingual + language detect. |
| `whisper-small` | 99 | Multilingual, translate-to-English. |

Downloading a model configures where the app/CLI *look*; transcription runs on
the real engine once you build it in (next section), otherwise the mock. Batch
works with every model; **streaming is gated per model** (`supports_streaming`) —
the default parakeet-unified port is offline-only, so pick
`nemotron-3.5-asr-streaming-0.6b` for live dictation.

The generated `.xcodeproj` is not committed (it's in `.gitignore`) — `project.yml`
is the source of truth. Re-run `xcodegen generate` after editing it.

## Continuous integration

`.github/workflows/ci.yml` runs on a macOS runner: `swift build` + `swift test`
+ a `transcribe-cli` smoke test, and separately generates the Xcode project and
`xcodebuild`s the app (signing disabled). Push to GitHub to see it go green.

## Wire the real engine

The real engine is implemented in `TranscribeCppEngine.swift` against
transcribe.cpp's C ABI, via the `CTranscribe` C-interop module. It's opt-in so
the default build needs no native library. Full recipe in `docs/integration.md`;
short version:

```sh
git submodule add https://github.com/handy-computer/transcribe.cpp vendor/transcribe.cpp
cmake -B vendor/transcribe.cpp/build -S vendor/transcribe.cpp && cmake --build vendor/transcribe.cpp/build

export TRANSCRIBE_CPP="$PWD/vendor/transcribe.cpp"
export TRANSCRIBE_LIB="$PWD/vendor/transcribe.cpp/build"
swift run transcribe-cli samples/tone-16k-mono.wav \
  --model ~/Library/Application\ Support/TranscribeMac/Models/parakeet-unified-en-0.6b-Q5_K_M.gguf
```

Setting the two env vars adds the `CTranscribe` target and links `libtranscribe`,
flipping `#if canImport(CTranscribe)` on. Unset them for the pure-Swift mock build.

## Status

Working scaffold with a real engine binding. The core library, CLI, and full test
suite build and pass against `MockEngine` with **no** native dependency (Linux CI
included). The SwiftUI app builds via Xcode/XcodeGen. `TranscribeCppEngine` wraps
the transcribe.cpp v0.1.x C ABI and compiles in when the package is pointed at a
built `libtranscribe` (see above) — the one file that changes if the C ABI moves.
