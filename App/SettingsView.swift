import SwiftUI
import TranscribeCore

/// Settings pane (⌘,). Resolves the brief's "model picker in settings" plus the
/// streaming/batch switch and hotkey behaviour. All state lives in
/// `TranscriptionSettings`; changing the model/quant here is what the app reads
/// next time it builds an engine.
struct SettingsView: View {
    @ObservedObject var store: SettingsStore

    private var binding: Binding<TranscriptionSettings> { $store.settings }

    var body: some View {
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

            Section("Model") {
                Picker("Model", selection: binding.modelID) {
                    ForEach(ModelCatalog.all) { model in
                        Text(model.displayName).tag(model.id)
                    }
                }
                Text("\(store.settings.selectedModel.languages) · \(store.settings.selectedModel.note)")
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Picker("Quantization", selection: binding.quant) {
                    ForEach(store.settings.selectedModel.availableQuants) { q in
                        Text("\(q.title) — \(q.blurb)").tag(q)
                    }
                }
                modelStatus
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
                Toggle("Auto-save transcript when a session ends", isOn: binding.autoExport)
                Picker("Format", selection: binding.exportFormat) {
                    ForEach(TranscriptFormat.allCases) { f in
                        Text(f.title).tag(f)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 500)
        .onChange(of: store.settings.modelID) { _ in
            // Keep the quant valid for the newly selected model.
            let quants = store.settings.selectedModel.availableQuants
            if !quants.contains(store.settings.quant) {
                store.settings.quant = store.settings.selectedModel.defaultQuant
            }
        }
    }

    @ViewBuilder private var modelStatus: some View {
        if let path = store.settings.resolvedModelPath() {
            Label("Found: \(path)", systemImage: "checkmark.circle")
                .font(.caption)
                .foregroundStyle(.green)
        } else {
            let model = store.settings.selectedModel
            let expected = ModelStore.expectedURL(for: model, quant: store.settings.quant).path
            VStack(alignment: .leading, spacing: 4) {
                Label("Not downloaded — using mock engine until then.",
                      systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                Text("Expected at \(expected)")
                Text("Download: scripts/download-model.sh \(model.id) \(store.settings.quant.rawValue)")
                    .textSelection(.enabled)
            }
            .font(.caption)
        }
    }
}
