import SwiftUI
import AppKit
import UniformTypeIdentifiers
import UserNotifications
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
        case idle, loadingModel, recording, paused, finalizing, done
        case failed(String)
    }

    /// True only while capturing — drives the Stop button, push-to-talk, export.
    var isRecording: Bool { phase == .recording }
    /// A capture session is live (recording or paused) — End is available.
    var isActive: Bool { phase == .recording || phase == .paused }
    /// Busy = a session is in flight; starting/toggling is a no-op until it settles.
    var isBusy: Bool {
        switch phase {
        case .loadingModel, .recording, .paused, .finalizing: return true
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
        case .paused: return "Paused"
        case .finalizing: return "Transcribing…"
        case .done: return "Done"
        case .failed(let message): return message
        }
    }

    /// SF Symbol for the menu-bar item, reflecting the current phase.
    var menuBarIcon: String {
        switch phase {
        case .idle, .done, .failed: return "waveform.circle"
        case .loadingModel, .finalizing: return "hourglass"
        case .recording: return "record.circle.fill"
        case .paused: return "pause.circle.fill"
        }
    }

    private let store: SettingsStore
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

    init(store: SettingsStore) {
        self.store = store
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

        // Snapshot the bits the detached load needs off the main actor.
        let mock = TranscribeApp.mockForced
        let settings = store.settings

        Task { [self] in
            guard await AudioCapture.requestPermission() else {
                fail("Microphone permission denied")
                return
            }
            // Resolve the model the same way the window's setup screen does, so the
            // menu bar can start a recording with no window open. No silent fallback:
            // if nothing resolves we surface a clear error + notification.
            let modelPath: String
            if mock {
                modelPath = ""   // makeEngine ignores the path when TRANSCRIBE_MOCK=1
            } else {
                let resolution = ModelDiscovery.discover(
                    preferredModel: settings.selectedModel,
                    preferredQuant: settings.quant,
                    override: settings.modelPathOverride)
                guard case let .found(path, _) = resolution else {
                    fail("No model found — open the window to download one")
                    return
                }
                modelPath = path
            }
            do {
                // Loading the model (transcribe_open: ~500 MB + Metal init) is the
                // slow step. Run it off the main thread so the "Loading…" UI stays
                // responsive, then hand the engine to the serializing actor.
                let engine = try await Task.detached(priority: .userInitiated) {
                    try TranscribeApp.makeEngine(modelPath: modelPath)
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
                fail("Couldn’t start: \(error.localizedDescription)")
            }
        }
    }

    /// Pause capture without finalizing: the audio tap stops, but the buffer,
    /// engine, and drain task stay alive so `resume()` picks up where it left off.
    func pause() {
        guard phase == .recording else { return }
        capture?.stop()
        phase = .paused
    }

    func resume() {
        guard phase == .paused, let capture else { return }
        do {
            try capture.start()
            phase = .recording
        } catch {
            fail("Couldn’t resume: \(error.localizedDescription)")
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
        guard isActive else { return }   // recording or paused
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
            if store.settings.autoExport, canExport { autoSave() }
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

    /// Auto-save on finish: write `recording-<timestamp>.<ext>` into the configured
    /// base directory (default `~/Documents/parla`) and post a notification.
    private func autoSave() {
        let format = store.settings.exportFormat
        let dir = recordingsDirectory()
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            detail = "Save failed: \(error.localizedDescription)"
            return
        }
        let name = exporter.suggestedFileName(prefix: "recording", format: format)
        let url = dir.appendingPathComponent(name)
        if write(to: url, format: format) {
            notify(title: "Recording saved", body: url.lastPathComponent)
        }
    }

    /// The base directory for auto-saved recordings: the configured path (tilde
    /// expanded) or `~/Documents/parla`.
    private func recordingsDirectory() -> URL {
        if let custom = store.settings.exportDirectory,
           !custom.trimmingCharacters(in: .whitespaces).isEmpty {
            return URL(fileURLWithPath: (custom as NSString).expandingTildeInPath, isDirectory: true)
        }
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return docs.appendingPathComponent("parla", isDirectory: true)
    }

    @discardableResult
    private func write(to url: URL, format: TranscriptFormat) -> Bool {
        do {
            try exporter.write(transcript, to: url, format: format,
                               model: store.settings.selectedModel.displayName)
            detail = "Saved \(url.lastPathComponent)"
            return true
        } catch {
            detail = "Export failed: \(error.localizedDescription)"
            return false
        }
    }

    // MARK: - Notifications

    /// Move to `.failed` and, since the menu bar may be the only surface, tell the
    /// user with a notification too.
    private func fail(_ message: String) {
        phase = .failed(message)
        notify(title: "Couldn’t record", body: message)
    }

    private func notify(title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let request = UNNotificationRequest(identifier: UUID().uuidString,
                                            content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
    }
}

struct ContentView: View {
    @ObservedObject var store: SettingsStore
    @ObservedObject var vm: TranscriptionViewModel
    @State private var keyMonitor: Any?
    private let engineLabel: String

    init(store: SettingsStore,
         vm: TranscriptionViewModel,
         engineLabel: String) {
        self.store = store
        self.vm = vm
        self.engineLabel = engineLabel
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
        case .recording, .paused:
            recordingView
        case .idle, .done, .failed:
            transcriptScroll
        }
    }

    private var recordingView: some View {
        let paused = vm.phase == .paused
        return VStack(spacing: 20) {
            RecordingDot(active: !paused)
            Text(paused ? "Paused" : "Recording")
                .font(.system(size: 44, weight: .bold, design: .rounded))
            Text(paused
                 ? "Paused — resume or finish from the menu bar."
                 : (store.settings.mode == .streaming
                    ? "Listening live — speak now."
                    : "Speak now. Press Space or Stop when you’re done."))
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
    var active: Bool = true
    @State private var pulse = false
    var body: some View {
        Circle()
            .fill(active ? .red : .secondary)
            .frame(width: 24, height: 24)
            .scaleEffect(active && pulse ? 1.15 : 0.75)
            .opacity(active && pulse ? 1.0 : 0.5)
            .shadow(color: .red.opacity(active ? 0.6 : 0), radius: active && pulse ? 12 : 2)
            .animation(.easeInOut(duration: 0.85).repeatForever(autoreverses: true), value: pulse)
            .onAppear { pulse = true }
            .accessibilityLabel(active ? "Recording" : "Paused")
    }
}
