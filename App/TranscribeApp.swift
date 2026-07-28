import SwiftUI
import AppKit
import UserNotifications
import TranscribeCore

@main
struct TranscribeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var store: SettingsStore
    // The recorder lives at app scope, not inside a window, so a recording driven
    // from the menu bar keeps running after the window is closed (this is a
    // menu-bar agent — LSUIElement in Info.plist, no Dock icon).
    @StateObject private var recorder: TranscriptionViewModel

    init() {
        let store = SettingsStore()
        _store = StateObject(wrappedValue: store)
        _recorder = StateObject(wrappedValue: TranscriptionViewModel(store: store))
    }

    var body: some Scene {
        // Quick Start / Pause / Resume / Finish from the menu bar. The icon
        // reflects the current phase.
        MenuBarExtra("Parla", systemImage: recorder.menuBarIcon) {
            MenuBarContent(recorder: recorder)
        }

        // The full window (transcript, setup screen) — opened on demand from the
        // menu, and shown once at launch for first-run setup.
        WindowGroup(id: "main") {
            RootView(store: store, recorder: recorder)
        }
        .windowResizability(.contentSize)

        // ⌘, opens Settings: model manager, mode, recording, export folder.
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

/// Requests notification permission at launch so "Recording saved" banners work.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        UNUserNotificationCenter.current()
            .requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }
}

/// The menu-bar dropdown. Shows the current phase and the controls valid for it.
private struct MenuBarContent: View {
    @ObservedObject var recorder: TranscriptionViewModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Text(recorder.phaseText)

        Divider()

        switch recorder.phase {
        case .recording:
            Button("Pause") { recorder.pause() }
            Button("Finish & Save") { recorder.stop() }
        case .paused:
            Button("Resume") { recorder.resume() }
            Button("Finish & Save") { recorder.stop() }
        case .loadingModel, .finalizing:
            Button(recorder.phaseText) {}.disabled(true)
        case .idle, .done, .failed:
            Button("Start Recording") { recorder.start() }
        }

        Divider()

        Button("Open Window") { openMainWindow() }
        Button("Settings…") { openSettings() }

        Divider()

        Button("Quit Parla") { NSApp.terminate(nil) }
    }

    private func openMainWindow() {
        NSApp.activate(ignoringOtherApps: true)
        openWindow(id: "main")
    }

    // No public API opens Settings from an agent app pre-macOS 14, so fall back
    // through the private selectors AppKit has used across versions.
    private func openSettings() {
        NSApp.activate(ignoringOtherApps: true)
        if !NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil) {
            NSApp.sendAction(Selector(("showPreferencesWindow:")), to: nil, from: nil)
        }
    }
}

/// Decides at launch whether we can transcribe (backend present + a model found)
/// and otherwise shows the setup screen. Recording is only reachable once a model
/// resolves — the app never silently falls back to a fake transcript.
struct RootView: View {
    @ObservedObject var store: SettingsStore
    @ObservedObject var recorder: TranscriptionViewModel
    @State private var resolution: ModelResolution = .notFound(searched: [])
    @State private var didResolve = false

    var body: some View {
        Group {
            if !TranscribeApp.hasNativeBackend && !TranscribeApp.mockForced {
                NoModelView(kind: .noBackend, store: store, onRescan: resolve)
            } else if TranscribeApp.mockForced {
                ContentView(store: store, vm: recorder,
                            engineLabel: "Mock (TRANSCRIBE_MOCK)")
            } else if case let .found(path, source) = resolution {
                ContentView(store: store, vm: recorder,
                            engineLabel: "\(URL(fileURLWithPath: path).lastPathComponent) · \(source)")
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
