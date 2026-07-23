import SwiftUI
import Foundation
import TranscribeCore

/// Downloads model GGUFs from Hugging Face into the app's Models directory and
/// tracks per-file progress. Uses `URLSession.shared` (no custom delegate, so no
/// delegate retain cycle) and observes each task's `Progress` for the bar.
@MainActor
final class ModelDownloadManager: ObservableObject {
    /// Bytes received / expected, keyed by file name, for in-flight downloads.
    @Published private(set) var progress: [String: (received: Int64, total: Int64)] = [:]
    /// Last error per file name; cleared when its download restarts.
    @Published private(set) var errors: [String: String] = [:]
    /// Bumped whenever on-disk state changes so rows re-read presence/size.
    @Published private(set) var diskVersion = 0

    private var tasks: [String: URLSessionDownloadTask] = [:]
    private var observers: [String: NSKeyValueObservation] = [:]

    func isDownloading(_ fileName: String) -> Bool { progress[fileName] != nil }

    func isDownloaded(_ model: ModelInfo, _ quant: Quant) -> Bool {
        FileManager.default.fileExists(atPath: ModelStore.expectedURL(for: model, quant: quant).path)
    }

    func fileSize(_ model: ModelInfo, _ quant: Quant) -> Int64? {
        let path = ModelStore.expectedURL(for: model, quant: quant).path
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let size = attrs[.size] as? Int64 else { return nil }
        return size
    }

    func download(_ model: ModelInfo, _ quant: Quant) {
        let file = model.fileName(quant)
        guard tasks[file] == nil else { return }
        errors[file] = nil
        progress[file] = (0, 0)

        let task = URLSession.shared.downloadTask(with: model.downloadURL(quant)) { [weak self] tempURL, _, error in
            // Runs on a background queue. Move synchronously — `tempURL` is deleted
            // when this handler returns. Only a completed download reaches dest.
            var failure: String?
            if let tempURL {
                let dest = ModelStore.expectedURL(for: model, quant: quant)
                do {
                    let fm = FileManager.default
                    try fm.createDirectory(at: dest.deletingLastPathComponent(),
                                           withIntermediateDirectories: true)
                    if fm.fileExists(atPath: dest.path) { try fm.removeItem(at: dest) }
                    try fm.moveItem(at: tempURL, to: dest)
                } catch {
                    failure = error.localizedDescription
                }
            } else {
                let ns = error as NSError?
                if ns?.code != NSURLErrorCancelled {
                    failure = error?.localizedDescription ?? "Download failed"
                }
            }
            Task { @MainActor [weak self] in
                self?.finish(file, error: failure)
            }
        }
        // totalUnitCount is bytes for a download task; -1/0 until the response lands.
        observers[file] = task.progress.observe(\.fractionCompleted) { [weak self] prog, _ in
            let received = prog.completedUnitCount
            let total = prog.totalUnitCount
            Task { @MainActor [weak self] in
                guard let self, self.progress[file] != nil else { return }
                self.progress[file] = (received, total)
            }
        }
        tasks[file] = task
        task.resume()
    }

    func cancel(_ fileName: String) {
        tasks[fileName]?.cancel()
        finish(fileName, error: nil)
    }

    func delete(_ model: ModelInfo, _ quant: Quant) {
        try? FileManager.default.removeItem(at: ModelStore.expectedURL(for: model, quant: quant))
        diskVersion += 1
    }

    private func finish(_ file: String, error: String?) {
        observers[file]?.invalidate()
        observers[file] = nil
        tasks[file] = nil
        progress[file] = nil
        if let error { errors[file] = error }
        diskVersion += 1
    }
}

/// Settings ▸ Models tab: list, download, select, and delete catalog models.
struct ModelManagerView: View {
    @ObservedObject var store: SettingsStore
    @StateObject private var downloader = ModelDownloadManager()
    @State private var pendingDelete: PendingDelete?

    struct PendingDelete: Identifiable {
        let model: ModelInfo
        let quant: Quant
        var id: String { model.fileName(quant) }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(ModelCatalog.all) { model in
                    ModelCard(model: model, store: store, downloader: downloader) { m, q in
                        pendingDelete = PendingDelete(model: m, quant: q)
                    }
                }
                Text("Models are stored in \(ModelStore.modelsDirectory().path)")
                    .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    .padding(.top, 4)
            }
            .padding()
        }
        .confirmationDialog("Delete this model?", isPresented: deletePresented,
                            presenting: pendingDelete) { item in
            Button("Delete \(item.quant.title)", role: .destructive) {
                downloader.delete(item.model, item.quant)
            }
            Button("Cancel", role: .cancel) {}
        } message: { item in
            Text("\(item.model.fileName(item.quant)) will be removed from disk.")
        }
    }

    private var deletePresented: Binding<Bool> {
        Binding(get: { pendingDelete != nil },
                set: { if !$0 { pendingDelete = nil } })
    }
}

private struct ModelCard: View {
    let model: ModelInfo
    @ObservedObject var store: SettingsStore
    @ObservedObject var downloader: ModelDownloadManager
    let requestDelete: (ModelInfo, Quant) -> Void

    @State private var showAllQuants = false

    private var isActiveModel: Bool { store.settings.modelID == model.id }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Circle().fill(isActiveModel ? Color.green : Color.secondary.opacity(0.3))
                    .frame(width: 8, height: 8)
                Text(model.displayName).font(.headline)
                if !model.modelSupportsStreaming {
                    Text("batch only").font(.caption2).foregroundStyle(.secondary)
                }
                Spacer()
                if isActiveModel {
                    Text("Active").font(.caption.weight(.semibold)).foregroundStyle(.green)
                }
            }
            Text("\(model.languages) · \(model.note)")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            QuantRow(model: model, quant: model.defaultQuant, store: store,
                     downloader: downloader, recommended: true, requestDelete: requestDelete)

            let others = model.availableQuants.filter { $0 != model.defaultQuant }
            if !others.isEmpty {
                DisclosureGroup(isExpanded: $showAllQuants) {
                    ForEach(others) { q in
                        QuantRow(model: model, quant: q, store: store,
                                 downloader: downloader, recommended: false, requestDelete: requestDelete)
                    }
                } label: {
                    Text("Advanced — all quantizations").font(.caption)
                }
                .padding(.top, 2)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
    }
}

private struct QuantRow: View {
    let model: ModelInfo
    let quant: Quant
    @ObservedObject var store: SettingsStore
    @ObservedObject var downloader: ModelDownloadManager
    let recommended: Bool
    let requestDelete: (ModelInfo, Quant) -> Void

    private var file: String { model.fileName(quant) }
    private var isActive: Bool {
        store.settings.modelID == model.id && store.settings.quant == quant
    }

    var body: some View {
        HStack(spacing: 8) {
            Text(quant.title)
                .font(.callout.monospaced())
                .frame(width: 72, alignment: .leading)
            Text(recommended ? "recommended · \(quant.blurb)" : quant.blurb)
                .font(.caption).foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 8)
            trailing
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder private var trailing: some View {
        if let p = downloader.progress[file] {
            HStack(spacing: 8) {
                if p.total > 0 {
                    ProgressView(value: Double(p.received), total: Double(p.total))
                        .frame(width: 110)
                    Text("\(byte(p.received)) / \(byte(p.total))")
                        .font(.caption2).monospacedDigit().foregroundStyle(.secondary)
                } else {
                    ProgressView().controlSize(.small)
                    Text("starting…").font(.caption2).foregroundStyle(.secondary)
                }
                Button("Cancel") { downloader.cancel(file) }
                    .controlSize(.small)
            }
        } else if downloader.isDownloaded(model, quant) {
            HStack(spacing: 10) {
                if let size = downloader.fileSize(model, quant) {
                    Text(byte(size)).font(.caption).foregroundStyle(.secondary)
                }
                if isActive {
                    Label("Selected", systemImage: "checkmark.circle.fill")
                        .font(.caption.weight(.semibold)).foregroundStyle(.green)
                } else {
                    Button("Select") {
                        store.settings.modelID = model.id
                        store.settings.quant = quant
                    }
                    .controlSize(.small)
                }
                Button(role: .destructive) { requestDelete(model, quant) } label: {
                    Image(systemName: "trash")
                }
                .controlSize(.small)
                .help("Delete this file")
            }
        } else {
            HStack(spacing: 8) {
                if let err = downloader.errors[file] {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange).help(err)
                }
                Button("Download") { downloader.download(model, quant) }
                    .controlSize(.small)
            }
        }
    }

    private func byte(_ n: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: n, countStyle: .file)
    }
}
