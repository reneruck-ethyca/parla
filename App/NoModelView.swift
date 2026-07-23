import SwiftUI
import AppKit
import TranscribeCore

/// Shown at launch when the app can't transcribe for real: either no model was
/// found in the standard locations, or the native transcribe.cpp backend wasn't
/// compiled in. It explains the situation and hands the user the exact command
/// to fix it — no silent fake transcript.
struct NoModelView: View {
    enum Kind {
        case noModel(searched: [String])
        case noBackend
    }

    let kind: Kind
    @ObservedObject var store: SettingsStore
    let onRescan: () -> Void

    @State private var copied = false

    private var command: String {
        switch kind {
        case .noModel:
            return ModelDiscovery.downloadCommand(model: store.settings.selectedModel,
                                                  quant: store.settings.quant)
        case .noBackend:
            return """
            git submodule add https://github.com/handy-computer/transcribe.cpp vendor/transcribe.cpp
            cmake -B vendor/transcribe.cpp/build -S vendor/transcribe.cpp
            cmake --build vendor/transcribe.cpp/build
            export TRANSCRIBE_CPP="$PWD/vendor/transcribe.cpp"
            export TRANSCRIBE_LIB="$PWD/vendor/transcribe.cpp/build"
            """
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label(title, systemImage: icon)
                .font(.title2.weight(.semibold))
                .foregroundStyle(.orange)

            Text(explanation)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if case let .noModel(searched) = kind, !searched.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Searched:").font(.caption.weight(.semibold))
                    ForEach(searched, id: \.self) { dir in
                        Text("• \(dir)").font(.caption.monospaced()).foregroundStyle(.secondary)
                    }
                }
            }

            GroupBox(label: Text(commandLabel).font(.caption.weight(.semibold))) {
                Text(command)
                    .font(.callout.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(6)
            }

            HStack {
                Button {
                    copyCommand()
                } label: {
                    Label(copied ? "Copied" : "Copy command", systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                if case .noModel = kind {
                    Button {
                        openSettings()
                    } label: {
                        Label("Manage Models…", systemImage: "square.and.arrow.down")
                    }
                    Button {
                        revealModelsFolder()
                    } label: {
                        Label("Reveal Models folder", systemImage: "folder")
                    }
                }
                Spacer()
                Button {
                    copied = false
                    onRescan()
                } label: {
                    Label("Re-scan", systemImage: "arrow.clockwise")
                }
                .keyboardShortcut("r")
                .buttonStyle(.borderedProminent)
            }

            Text("Models live under \(ModelStore.modelsDirectory().path). See docs/integration.md.")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .textSelection(.enabled)
        }
        .padding(24)
        .frame(minWidth: 560, minHeight: 380, alignment: .topLeading)
    }

    // MARK: - Copy

    private var title: String {
        switch kind {
        case .noModel: return "No model found"
        case .noBackend: return "Native engine not built in"
        }
    }

    private var icon: String {
        switch kind {
        case .noModel: return "waveform.slash"
        case .noBackend: return "wrench.and.screwdriver"
        }
    }

    private var commandLabel: String {
        switch kind {
        case .noModel: return "Download a model"
        case .noBackend: return "Build the backend, then relaunch"
        }
    }

    private var explanation: String {
        switch kind {
        case .noModel:
            return "TranscribeMac needs a transcribe.cpp GGUF model to run. Download the "
                 + "recommended model (or pick another in Settings ▸ Model), then Re-scan."
        case .noBackend:
            return "This build was compiled without the transcribe.cpp backend, so it can't "
                 + "transcribe. Build libtranscribe, set the two env vars, rebuild, and relaunch. "
                 + "(For a model-free UI demo, launch with TRANSCRIBE_MOCK=1.)"
        }
    }

    private func copyCommand() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(command, forType: .string)
        copied = true
    }

    /// Open the Settings window (Models tab lives there). Selector is
    /// `showSettingsWindow:` on macOS 13+; best-effort, no-op if unavailable.
    private func openSettings() {
        NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
    }

    private func revealModelsFolder() {
        let dir = ModelStore.modelsDirectory()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([dir])
    }
}
