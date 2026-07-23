import SwiftUI
import TranscribeCore

@main
struct TranscribeApp: App {
    @StateObject private var store = SettingsStore()

    var body: some Scene {
        WindowGroup {
            RootView(store: store)
        }
        .windowResizability(.contentSize)

        // ⌘, opens Settings: pick model, quant, mode, hotkey behaviour, export.
        Settings {
            SettingsView(store: store)
        }
    }

    /// True when the native transcribe.cpp backend was compiled in (see
    /// Package.swift / docs/integration.md). When false the app cannot transcribe
    /// for real and shows the setup screen.
    static var hasNativeBackend: Bool {
        #if canImport(CTranscribe)
        return true
        #else
        return false
        #endif
    }

    /// Hidden dev/CI escape hatch: `TRANSCRIBE_MOCK=1` runs the fake engine so the
    /// UI can be exercised without a model. Never on by default.
    static var mockForced: Bool {
        ProcessInfo.processInfo.environment["TRANSCRIBE_MOCK"] == "1"
    }

    /// Build the engine for a resolved model path. Real by default; mock only
    /// when explicitly forced. Throws if the backend is absent so callers surface
    /// a clear message instead of silently faking.
    static func makeEngine(modelPath: String) throws -> TranscribeEngine {
        if mockForced { return MockEngine() }
        #if canImport(CTranscribe)
        return try TranscribeCppEngine(modelPath: modelPath)
        #else
        throw EngineUnavailable.noNativeBackend
        #endif
    }
}

enum EngineUnavailable: Error { case noNativeBackend }

/// Decides at launch whether we can transcribe (backend present + a model found)
/// and otherwise shows the setup screen. Recording is only reachable once a model
/// resolves — the app never silently falls back to a fake transcript.
struct RootView: View {
    @ObservedObject var store: SettingsStore
    @State private var resolution: ModelResolution = .notFound(searched: [])
    @State private var didResolve = false

    var body: some View {
        Group {
            if !TranscribeApp.hasNativeBackend && !TranscribeApp.mockForced {
                NoModelView(kind: .noBackend, store: store, onRescan: resolve)
            } else if TranscribeApp.mockForced {
                ContentView(store: store,
                            engineLabel: "Mock (TRANSCRIBE_MOCK)",
                            makeEngine: { MockEngine() })
            } else if case let .found(path, source) = resolution {
                ContentView(store: store,
                            engineLabel: "\(URL(fileURLWithPath: path).lastPathComponent) · \(source)",
                            makeEngine: { try TranscribeApp.makeEngine(modelPath: path) })
            } else {
                NoModelView(kind: .noModel(searched: searchedDirs), store: store, onRescan: resolve)
            }
        }
        .onAppear {
            guard !didResolve else { return }
            didResolve = true
            resolve()
        }
    }

    private var searchedDirs: [String] {
        if case let .notFound(searched) = resolution { return searched }
        return []
    }

    private func resolve() {
        resolution = ModelDiscovery.discover(
            preferredModel: store.settings.selectedModel,
            preferredQuant: store.settings.quant,
            override: store.settings.modelPathOverride
        )
    }
}
