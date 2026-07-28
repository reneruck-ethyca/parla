import SwiftUI
import AppKit
import TranscribeCore

/// Settings pane (⌘,). Two tabs: **General** (mode / recording / export) and
/// **Models** (the model manager — list, download, select, delete). Model and
/// quant selection now live in the Models tab; all state is `TranscriptionSettings`.
struct SettingsView: View {
    @ObservedObject var store: SettingsStore

    private var binding: Binding<TranscriptionSettings> { $store.settings }

    var body: some View {
        TabView {
            generalTab
                .tabItem { Label("General", systemImage: "gearshape") }
            ModelManagerView(store: store)
                .tabItem { Label("Models", systemImage: "square.and.arrow.down") }
        }
        .frame(width: 580, height: 500)
    }

    private var generalTab: some View {
        Form {
            Section("Transcription mode") {
                Picker("Mode", selection: binding.mode) {
                    ForEach(TranscriptionMode.allCases) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.radioGroup)
                Text(store.settings.mode.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if store.settings.mode == .streaming {
                    Text("Streaming needs a streaming-capable model (e.g. "
                       + "nemotron-3.5-asr-streaming). The default parakeet-unified is "
                       + "offline-only — use Batch, or it falls back to the mock preview.")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }

            Section("Active model") {
                let model = store.settings.selectedModel
                LabeledContent("Model", value: model.displayName)
                LabeledContent("Quant", value: store.settings.quant.title)
                if store.settings.resolvedModelPath() == nil {
                    Label("Not downloaded — pick or download it in the Models tab.",
                          systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }

            Section("Recording") {
                Toggle("Hold hotkey to talk (push-to-talk)", isOn: binding.holdToTalk)
                Text(store.settings.holdToTalk
                     ? "Hold Space to record; release to stop."
                     : "Press Space (or the button) to start/stop.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section("Export") {
                Toggle("Auto-save transcript when a recording ends", isOn: binding.autoExport)
                Picker("Format", selection: binding.exportFormat) {
                    ForEach(TranscriptFormat.allCases) { f in
                        Text(f.title).tag(f)
                    }
                }
                LabeledContent("Save to") {
                    HStack(spacing: 8) {
                        Text(exportDirectoryDisplay)
                            .lineLimit(1).truncationMode(.middle)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Choose…") { chooseExportDirectory() }
                        if store.settings.exportDirectory != nil {
                            Button("Reset") { store.settings.exportDirectory = nil }
                        }
                    }
                }
                Text("Recordings are saved as recording-<timestamp>.\(store.settings.exportFormat.fileExtension) here.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    /// The configured base directory, or the `~/Documents/parla` default.
    private var exportDirectoryDisplay: String {
        if let custom = store.settings.exportDirectory,
           !custom.trimmingCharacters(in: .whitespaces).isEmpty {
            return (custom as NSString).abbreviatingWithTildeInPath
        }
        return "~/Documents/parla"
    }

    private func chooseExportDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        if panel.runModal() == .OK, let url = panel.url {
            store.settings.exportDirectory = url.path
        }
    }
}
