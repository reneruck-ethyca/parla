# Integrating transcribe.cpp

Verified against the live repo (transcribe.cpp v0.1.x, July 2026). The real
engine is **implemented** — `Sources/TranscribeCore/TranscribeCppEngine.swift`
wraps transcribe.cpp's public C ABI (`include/transcribe.h`) through the
`CTranscribe` C-interop module. It is opt-in: the package only builds it when you
point it at a built copy of the library, so the default `swift build` / `swift
test` stay pure-Swift and green.

## 1. Build libtranscribe (Metal, Apple Silicon)

```sh
# from the repo root
git submodule add https://github.com/handy-computer/transcribe.cpp vendor/transcribe.cpp
cd vendor/transcribe.cpp
cmake -B build && cmake --build build      # Metal is auto-enabled on Apple Silicon
cd ../..
```

This produces `libtranscribe` under `vendor/transcribe.cpp/build` and the
reference `build/bin/transcribe-cli`. Smoke-test the native side directly (the
repo ships `samples/jfk.wav`):

```sh
vendor/transcribe.cpp/build/bin/transcribe-cli -m /path/to/model.gguf vendor/transcribe.cpp/samples/jfk.wav
```

## 2. Turn on the real engine (SwiftPM)

Export two env vars, then build/run/test as usual. When both are set,
`Package.swift` adds the `CTranscribe` target, passes `-Xcc -I$TRANSCRIBE_CPP/include`
to the Clang importer, and links `-L$TRANSCRIBE_LIB -ltranscribe`. That flips
`#if canImport(CTranscribe)` on and `TranscribeCppEngine` compiles in.

```sh
export TRANSCRIBE_CPP="$PWD/vendor/transcribe.cpp"          # repo root (has include/)
export TRANSCRIBE_LIB="$PWD/vendor/transcribe.cpp/build"    # dir with libtranscribe.{dylib,a}

swift run transcribe-cli samples/tone-16k-mono.wav --model ~/Library/Application\ Support/TranscribeMac/Models/parakeet-unified-en-0.6b-Q5_K_M.gguf
```

At runtime you may also need the loader to find a `.dylib`:
`export DYLD_LIBRARY_PATH="$TRANSCRIBE_LIB"` (or build/link statically).

Unset the two vars to return to the pure-Swift mock build.

## 3. Turn it on in the Xcode app

Xcode evaluates `Package.swift` in its own context, so instead of the env vars,
add to the `TranscribeMac` target (or in `project.yml` under `settings`):

- **Header Search Paths:** `$(SRCROOT)/vendor/transcribe.cpp/include`
- **Library Search Paths:** `$(SRCROOT)/vendor/transcribe.cpp/build`
- **Other Linker Flags:** `-ltranscribe`
- add the `native/CTranscribe` module map (Import Paths / `-Xcc -fmodule-map-file=`),
  or vendor the library as an `.xcframework` and link it directly.

`App/TranscribeApp.makeEngine` already prefers `TranscribeCppEngine` when
`canImport(CTranscribe)` and the selected model resolves to a file; otherwise it
falls back to the mock.

## What the binding does (already written)

`TranscribeCppEngine` mirrors the C ABI 1:1:

| TranscribeEngine | transcribe.cpp C call |
| --- | --- |
| `init(modelPath:)` | `transcribe_open(path, NULL, NULL, &session)` |
| `run(_:)` | `transcribe_run` → `transcribe_full_text` |
| `beginStream()` | capability gate (`supports_streaming`) → `transcribe_stream_begin` |
| `feed(_:)` | `transcribe_stream_feed` |
| `snapshot()` | `transcribe_stream_get_text` (committed / tentative) |
| `finalizeStream()` | `transcribe_stream_finalize` → `transcribe_full_text` |
| `deinit` | `transcribe_close` |

C text pointers are valid only until the next call, so each is copied into a
Swift `String` immediately.

## Models — verified (handy-computer on Hugging Face)

All ship six quants (`F32 F16 Q8_0 Q6_K Q5_K_M Q4_K_M`), named
`<id>-<QUANT>.gguf`. `Q5_K_M` is the best size/quality balance.

| Model | Languages | Streaming? | Notes |
| --- | --- | --- | --- |
| `parakeet-unified-en-0.6b` | English | offline-only in this port | **Default.** WER ~1.58 @ Q5_K_M, 163× realtime (Metal). |
| `parakeet-tdt-0.6b-v2` | English | no | Fast batch model, 175× realtime. |
| `nemotron-3.5-asr-streaming-0.6b` | 25+ langs | **yes** | Multilingual + language detect; use for live mode. |
| `whisper-small` | 99 langs | no | Multilingual, translate-to-English. |

> **Streaming is gated per model.** `beginStream()` checks
> `caps.supports_streaming` and throws for models that don't advertise it (the
> default parakeet-unified port is offline-only). For real live dictation, choose
> a streaming-capable model such as `nemotron-3.5-asr-streaming-0.6b`. In batch
> mode every model works.

### Download a model

```sh
scripts/download-model.sh                                   # parakeet-unified-en, Q5_K_M
scripts/download-model.sh nemotron-3.5-asr-streaming-0.6b   # streaming-capable, multilingual
scripts/download-model.sh whisper-small Q8_0
```

Resolution order (see `ModelCatalog` / `ModelStore`):

1. explicit path — Settings `modelPathOverride` or `transcribe-cli --model`,
2. `~/Library/Application Support/TranscribeMac/Models/<id>-<QUANT>.gguf`,
3. a `model.gguf` bundled in the `.app`.

## Things that will bite you

- **Format is strict:** 16 kHz, mono, float32. `AudioCapture` and `WavFile`
  already guarantee this; convert other audio first
  (`ffmpeg -i in.mp3 -ar 16000 -ac 1 out.wav`). The C API does **not** resample.
- **One run per model** in 0.x — the `Transcriber` actor serializes for you.
- **Keep inference off the main thread** — the actor handles this; don't call
  the engine directly from the audio tap.
- **Confirm the ABI** against the `include/transcribe.h` you build; the binding
  targets the v0.1.x C ABI and is the one file to adjust if symbols move.
