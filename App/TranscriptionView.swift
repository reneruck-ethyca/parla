import SwiftUI
import AppKit
import UniformTypeIdentifiers
import TranscribeCore

@MainActor
final class TranscriptionViewModel: ObservableObject {
    @Published var transcript = ""
    @Published private(set) var phase: Phase = .idle
    /// Transient one-line detail for the status bar (save path, export error).
    @Published var detail = ""

    /// The lifecycle the UI reflects. `loadingModel` is the gap the user sees
    /// between hitting Record and audio actually being captured — the engine
    /// reads the model into memory (and spins up Metal) there.
    enum Phase: Equatable {
        case idle, loadingModel, recording, finalizing, done
        case failed(String)
    }

    /// True only while capturing — drives the Stop button, push-to-talk, export.
    var isRecording: Bool { phase == .recording }
    /// Busy = mid-transition; starting/toggling is a no-op until it settles.
    var isBusy: Bool {
        switch phase {
        case .loadingModel, .recording, .finalizing: return true
        case .idle, .done, .failed: return false
        }
    }
    var canExport: Bool { !transcript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// Short status-bar label derived from the phase.
    var phaseText: String {
        switch phase {
        case .idle: return "Idle"
        case .loadingModel: return "Loading model…"
        case .recording: return activeMode == .streaming ? "Listening (live)" : "Recording"
        case .finalizing: return "Transcribing…"
        case .done: return "Done"
        case .failed(let message): return message
        }
    }

    private let store: SettingsStore
    private let makeEngine: @Sendable () throws -> TranscribeEngine
    private let exporter = TranscriptExporter()

    // Rebuilt per session so a settings change (mode/model) takes effect on the
    // next recording without an app relaunch.
    private var transcriber: Transcriber?
    private var capture: AudioCapture?
    private var activeMode: TranscriptionMode = .batch
    private var batchBuffer: [Float] = []
    // Ordered hand-off from the audio tap to the actor (see start()).
    private var chunkSink: AsyncStream<[Float]>.Continuation?
    private var consumeTask: Task<Void, Never>?

    init(store: SettingsStore,
         makeEngine: @escaping @Sendable () throws -> TranscribeEngine) {
        self.store = store
        self.makeEngine = makeEngine
    }

    func toggle() {
        if phase == .recording { stop() }
        else if !isBusy { start() }
    }

    func start() {
        guard !isBusy else { return }
        activeMode = store.settings.mode
        batchBuffer.removeAll(keepingCapacity: true)
        transcript = ""
        detail = ""
        phase = .loadingModel   // instant feedback; the model load below is the lag

        Task { [self] in
            guard await AudioCapture.requestPermission() else {
                phase = .failed("Microphone permission denied")
                return
            }
            do {
                // Loading the model (transcribe_open: ~500 MB + Metal init) is the
                // slow step. Run it off the main thread so the "Loading…" UI stays
                // responsive, then hand the engine to the serializing actor.
                let make = makeEngine
                let engine = try await Task.detached(priority: .userInitiated) {
                    try make()
                }.value
                let transcriber = Transcriber(engine: engine)
                self.transcriber = transcriber
                if activeMode == .streaming {
                    try await transcriber.startStreaming()
                }

                // The tap fires on the audio thread in order, but a per-chunk
                // `Task {}` would NOT preserve that order (unstructured tasks run
                // in arbitrary order), scrambling the samples. Funnel chunks
                // through one AsyncStream and drain them from a single task so the
                // actor sees them in capture order, off the main thread.
                var sink: AsyncStream<[Float]>.Continuation!
                let chunks = AsyncStream<[Float]> { sink = $0 }
                self.chunkSink = sink
                let capture = AudioCapture { chunk in sink.yield(chunk) }
                self.consumeTask = Task { [weak self] in
                    for await chunk in chunks { await self?.consume(chunk) }
                }
                try capture.start()

                self.capture = capture
                phase = .recording
            } catch {
                self.transcriber = nil
                phase = .failed("Couldn’t start: \(error.localizedDescription)")
            }
        }
    }

    private func consume(_ chunk: [Float]) async {
        switch activeMode {
        case .streaming:
            guard let transcriber,
                  let result = try? await transcriber.feed(chunk) else { return }
            transcript = result.committed + result.tentative
        case .batch:
            batchBuffer.append(contentsOf: chunk)
        }
    }

    func stop() {
        guard phase == .recording else { return }
        capture?.stop()
        capture = nil
        chunkSink?.finish()   // no more chunks; let the drain task finish
        chunkSink = nil
        phase = .finalizing

        Task { [self] in
            await consumeTask?.value   // wait until every captured chunk is consumed
            consumeTask = nil
            let final: String
            if let transcriber {
                switch activeMode {
                case .streaming:
                    final = (try? await transcriber.finishStreaming()) ?? transcript
                case .batch:
                    final = (try? await transcriber.transcribeBuffer(batchBuffer, mode: .batch)) ?? ""
                }
            } else {
                final = transcript
            }
            transcript = final
            transcriber = nil
            phase = .done
            if store.settings.autoExport, canExport { autoExport() }
        }
    }

    // MARK: - Export

    /// Interactive export via a save panel (toolbar button).
    func exportInteractive() {
        guard canExport else { return }
        let format = store.settings.exportFormat
        let panel = NSSavePanel()
        panel.nameFieldStringValue = exporter.suggestedFileName(format: format)
        panel.allowedContentTypes = [format == .markdown
                                     ? (UTType(filenameExtension: "md") ?? .plainText)
                                     : .plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        write(to: url, format: format)
    }

    /// Auto-export into the sandbox-writable Documents directory on stop.
    private func autoExport() {
        let format = store.settings.exportFormat
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let url = dir.appendingPathComponent(exporter.suggestedFileName(format: format))
        write(to: url, format: format)
    }

    private func write(to url: URL, format: TranscriptFormat) {
        do {
            try exporter.write(transcript, to: url, format: format,
                               model: store.settings.selectedModel.displayName)
            detail = "Saved \(url.lastPathComponent)"
        } catch {
            detail = "Export failed: \(error.localizedDescription)"
        }
    }
}

struct ContentView: View {
    @ObservedObject var store: SettingsStore
    @StateObject private var vm: TranscriptionViewModel
    @State private var keyMonitor: Any?
    private let engineLabel: String

    init(store: SettingsStore,
         engineLabel: String,
         makeEngine: @escaping @Sendable () throws -> TranscribeEngine) {
        self.store = store
        self.engineLabel = engineLabel
        _vm = StateObject(wrappedValue: TranscriptionViewModel(store: store,
                                                               makeEngine: makeEngine))
    }

    var body: some View {
        VStack(spacing: 12) {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            statusBar
        }
        .padding()
        .frame(minWidth: 520, minHeight: 360)
        .toolbar {
            ToolbarItemGroup {
                Button {
                    vm.exportInteractive()
                } label: {
                    Label("Export", systemImage: "square.and.arrow.up")
                }
                .disabled(!vm.canExport || vm.isBusy)
                .help("Save the transcript to a file")

                Button {
                    vm.toggle()
                } label: {
                    Label(vm.isRecording ? "Stop" : "Record",
                          systemImage: vm.isRecording ? "stop.fill" : "mic.fill")
                }
                .keyboardShortcut(.space, modifiers: [])
                .buttonStyle(.borderedProminent)
                .disabled(vm.phase == .loadingModel || vm.phase == .finalizing)
            }
        }
        .onAppear(perform: installHotkey)
        .onDisappear(perform: removeHotkey)
    }

    // MARK: - Center content per phase

    @ViewBuilder private var content: some View {
        switch vm.phase {
        case .loadingModel:
            centerMessage {
                ProgressView().controlSize(.large)
                Text("Loading model…").font(.title.weight(.semibold))
                Text("Reading the model into memory — happens on the first recording.")
                    .font(.callout).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        case .finalizing:
            centerMessage {
                ProgressView().controlSize(.large)
                Text("Transcribing…").font(.title.weight(.semibold))
            }
        case .recording:
            recordingView
        case .idle, .done, .failed:
            transcriptScroll
        }
    }

    private var recordingView: some View {
        VStack(spacing: 20) {
            RecordingDot()
            Text("Recording")
                .font(.system(size: 44, weight: .bold, design: .rounded))
            Text(store.settings.mode == .streaming
                 ? "Listening live — speak now."
                 : "Speak now. Press Space or Stop when you’re done.")
                .font(.title3).foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            // In streaming mode the transcript grows live; show it under the banner.
            if store.settings.mode == .streaming, !vm.transcript.isEmpty {
                transcriptScroll.frame(maxHeight: 160)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var transcriptScroll: some View {
        ScrollView {
            Text(vm.transcript.isEmpty ? "Transcript will appear here…" : vm.transcript)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)
                .font(.body.monospaced())
                .foregroundStyle(vm.transcript.isEmpty ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                .padding(4)
        }
    }

    private var statusBar: some View {
        HStack {
            Text(vm.detail.isEmpty ? vm.phaseText : vm.detail)
                .foregroundStyle(.secondary)
            Spacer()
            Text("\(modeLabel) · \(engineLabel)")
                .font(.caption).foregroundStyle(.secondary)
                .lineLimit(1).truncationMode(.middle)
        }
    }

    @ViewBuilder private func centerMessage<C: View>(@ViewBuilder _ inner: () -> C) -> some View {
        VStack(spacing: 14) { inner() }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var modeLabel: String {
        let s = store.settings
        let hk = s.holdToTalk ? "hold Space" : "Space toggles"
        return "\(s.mode == .streaming ? "Streaming" : "Batch") · \(hk)"
    }

    // MARK: - Push-to-talk

    private func installHotkey() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { event in
            // Space = keyCode 49. Only intercept in push-to-talk mode; otherwise
            // let the Record button's keyboardShortcut handle the toggle.
            guard store.settings.holdToTalk, event.keyCode == 49 else { return event }
            switch event.type {
            case .keyDown where !event.isARepeat:
                if !vm.isBusy { vm.start() }
            case .keyUp:
                if vm.phase == .recording { vm.stop() }
            default:
                break
            }
            return nil // consume so the toggle shortcut doesn't also fire
        }
    }

    private func removeHotkey() {
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
    }
}

/// A pulsing red dot for the recording banner. Manual animation because
/// `.symbolEffect(.pulse)` needs macOS 14 and the app targets 13.
private struct RecordingDot: View {
    @State private var pulse = false
    var body: some View {
        Circle()
            .fill(.red)
            .frame(width: 24, height: 24)
            .scaleEffect(pulse ? 1.15 : 0.75)
            .opacity(pulse ? 1.0 : 0.5)
            .shadow(color: .red.opacity(0.6), radius: pulse ? 12 : 2)
            .animation(.easeInOut(duration: 0.85).repeatForever(autoreverses: true), value: pulse)
            .onAppear { pulse = true }
            .accessibilityLabel("Recording")
    }
}
