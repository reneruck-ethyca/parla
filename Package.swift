// swift-tools-version: 5.9
import PackageDescription
import Foundation

// TranscribeCore holds the engine-agnostic logic: the TranscribeEngine seam, the
// serializing Transcriber actor, a MockEngine, plus the pure-Foundation feature
// logic (settings, model catalog, transcript export, WAV loading). It builds and
// its tests pass WITHOUT the native library, a model, or even a Mac — the only
// Apple-only file (AudioCapture, AVFoundation) is compiled behind a
// `#if canImport(AVFoundation)` guard, so `swift build`/`swift test` are green on
// Linux CI too.
//
// `transcribe-cli` is a small, dependency-free executable that runs a 16 kHz mono
// WAV through an engine (MockEngine by default).
//
// ── Real engine (opt-in) ───────────────────────────────────────────────────
// The real transcribe.cpp backend is wired via a C-interop module (CTranscribe)
// over include/transcribe.h. It is added ONLY when both env vars are set, so the
// default build never depends on the native library:
//
//   export TRANSCRIBE_CPP=/abs/path/to/transcribe.cpp        # repo root (has include/)
//   export TRANSCRIBE_LIB=/abs/path/to/transcribe.cpp/build  # dir with libtranscribe.{dylib,a}
//   swift run transcribe-cli input.wav --model model.gguf
//
// When set, TranscribeCppEngine (guarded by `#if canImport(CTranscribe)`) lights
// up automatically. See docs/integration.md.
// Native backend location. Env vars override (for a lib built elsewhere);
// otherwise fall back to the vendored submodule at vendor/transcribe.cpp. Using
// the on-disk submodule as the default means the Xcode app picks up the real
// engine too — Xcode.app (Finder launch) can't see shell env vars, so an
// env-var-only gate would leave the app stuck on the mock. Anchored to this
// file so it resolves the same whoever evaluates the manifest.
let env = ProcessInfo.processInfo.environment
let packageRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().path
let nativeRoot  = env["TRANSCRIBE_CPP"] ?? "\(packageRoot)/vendor/transcribe.cpp"
let nativeBuild = env["TRANSCRIBE_LIB"] ?? "\(nativeRoot)/build"

// Enabled only when the submodule is actually built: header present AND the
// static lib exists. On Linux CI the submodule isn't checked out, so this is
// false and the build stays pure-Swift mock (green, no native dependency).
// ponytail: detects the static build layout we produce (build/src/libtranscribe.a);
// a custom shared/dylib layout would need the env vars + adjusted flags below.
let fm = FileManager.default
let nativeEnabled = fm.fileExists(atPath: "\(nativeRoot)/include/transcribe.h")
    && fm.fileExists(atPath: "\(nativeBuild)/src/libtranscribe.a")

var coreDependencies: [Target.Dependency] = []
var coreSwiftSettings: [SwiftSetting] = []
var coreLinkerSettings: [LinkerSetting] = []
var extraTargets: [Target] = []

if nativeEnabled {
    extraTargets.append(.systemLibrary(name: "CTranscribe", path: "native/CTranscribe"))
    coreDependencies.append("CTranscribe")
    // Let the Clang importer find <transcribe.h> when it parses the CTranscribe module.
    coreSwiftSettings.append(.unsafeFlags(["-Xcc", "-I\(nativeRoot)/include"]))
    // Static link recipe from build/transcribe-link.json: transcribe + all ggml
    // backends (base/cpu/metal), libc++/libm, and the Metal/Accelerate frameworks.
    // Metal shaders are embedded (metal_embed=true), so nothing extra at runtime.
    coreLinkerSettings.append(.unsafeFlags([
        "-L\(nativeBuild)/src",
        "-L\(nativeBuild)/ggml/src",
        "-L\(nativeBuild)/ggml/src/ggml-metal",
        "-ltranscribe", "-lggml", "-lggml-base", "-lggml-cpu", "-lggml-metal",
        "-lc++", "-lm",
        "-framework", "Accelerate", "-framework", "Foundation",
        "-framework", "Metal", "-framework", "MetalKit",
    ]))
}

let package = Package(
    name: "TranscribeMac",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "TranscribeCore", targets: ["TranscribeCore"]),
        .executable(name: "transcribe-cli", targets: ["TranscribeCLI"]),
    ],
    targets: [
        .target(
            name: "TranscribeCore",
            dependencies: coreDependencies,
            swiftSettings: coreSwiftSettings,
            linkerSettings: coreLinkerSettings
        ),
        .executableTarget(
            name: "TranscribeCLI",
            dependencies: ["TranscribeCore"],
            // Same native flags: any target that triggers a CTranscribe module
            // build needs the header include path (and link recipe). Empty when
            // native is off (Linux CI), so the pure-Swift build stays clean.
            swiftSettings: coreSwiftSettings,
            linkerSettings: coreLinkerSettings
        ),
        .testTarget(
            name: "TranscribeCoreTests",
            dependencies: ["TranscribeCore"],
            swiftSettings: coreSwiftSettings,
            linkerSettings: coreLinkerSettings
        ),
    ] + extraTargets
)
