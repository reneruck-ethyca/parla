// AudioCapture is the only Apple-only file in the core. AVFoundation exists only
// on Apple platforms, so the whole file is guarded — the rest of TranscribeCore
// (engine seam, actor, settings, export, WAV, catalog) stays cross-platform and
// builds/tests on Linux CI.
#if canImport(AVFoundation)
import AVFoundation

/// Captures microphone audio and converts it to the exact format transcribe.cpp
/// requires: 16 kHz, mono, 32-bit float PCM in [-1, 1].
///
/// transcribe.cpp does NOT resample or downmix, so a single AVAudioConverter
/// does both jobs here (hardware 48 kHz stereo -> 16 kHz mono) before any audio
/// reaches the engine. On macOS there is no AVAudioSession to configure;
/// AVAudioEngine's input node works directly.
public final class AudioCapture {

    /// The transcribe.cpp input contract.
    public static let targetFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: 16_000,
        channels: 1,
        interleaved: false
    )!

    private let engine = AVAudioEngine()
    private var converter: AVAudioConverter?
    private let onChunk: ([Float]) -> Void

    /// - Parameter onChunk: called on the audio render thread with each
    ///   converted 16 kHz mono buffer. Keep it light — hand the samples to your
    ///   transcriber and return immediately.
    public init(onChunk: @escaping ([Float]) -> Void) {
        self.onChunk = onChunk
    }

    /// Request microphone access. Call before `start()`. Requires
    /// NSMicrophoneUsageDescription in Info.plist and, for a sandboxed app, the
    /// com.apple.security.device.audio-input entitlement.
    public static func requestPermission() async -> Bool {
        await AVCaptureDevice.requestAccess(for: .audio)
    }

    public func start() throws {
        let input = engine.inputNode
        let hwFormat = input.outputFormat(forBus: 0)   // e.g. 48 kHz, 2 ch

        // One converter handles BOTH resample and downmix.
        converter = AVAudioConverter(from: hwFormat, to: Self.targetFormat)

        input.installTap(onBus: 0, bufferSize: 4096, format: hwFormat) { [weak self] buffer, _ in
            self?.handle(buffer)
        }

        engine.prepare()
        try engine.start()
    }

    public func stop() {
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        converter?.reset()
    }

    private func handle(_ input: AVAudioPCMBuffer) {
        guard let converter else { return }

        // Output capacity scales with the sample-rate ratio (16k / 48k = 1/3).
        let ratio = Self.targetFormat.sampleRate / input.format.sampleRate
        let capacity = AVAudioFrameCount((Double(input.frameLength) * ratio).rounded(.up)) + 1
        guard let output = AVAudioPCMBuffer(pcmFormat: Self.targetFormat,
                                            frameCapacity: capacity) else { return }

        // Feed this one tapped buffer, then report "no data now" so the converter
        // flushes what it has while keeping resampler state for the next call.
        var fed = false
        let inputBlock: AVAudioConverterInputBlock = { _, status in
            if fed { status.pointee = .noDataNow; return nil }
            fed = true
            status.pointee = .haveData
            return input
        }

        var error: NSError?
        converter.convert(to: output, error: &error, withInputFrom: inputBlock)
        guard error == nil,
              output.frameLength > 0,
              let channel = output.floatChannelData?[0] else { return }

        let samples = Array(UnsafeBufferPointer(start: channel, count: Int(output.frameLength)))
        onChunk(samples)
    }
}
#endif

