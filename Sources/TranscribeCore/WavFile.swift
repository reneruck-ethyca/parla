import Foundation

/// Minimal, dependency-free WAV reader/writer for the transcribe.cpp contract:
/// 16 kHz, mono, float32 PCM in [-1, 1]. It decodes the two encodings you
/// actually meet — 16-bit integer PCM (`audioFormat == 1`) and 32-bit float
/// (`audioFormat == 3`) — downmixes to mono, and reports the sample rate so the
/// caller can insist on 16 kHz. It does NOT resample (that is AVAudioConverter's
/// job in the live app); a file already at 16 kHz needs none.
///
/// This exists so `transcribe-cli` can run a `.wav` through the engine on any
/// platform, giving the brief's "confirm the core works" check something to bite
/// on without a microphone. Pure Foundation → unit-testable on Linux.
public struct WavFile: Sendable {
    public let sampleRate: Int
    public let channelCount: Int
    /// Interleaved-then-downmixed to a single mono channel, float32 in [-1, 1].
    public let samples: [Float]

    public var frameCount: Int { samples.count }
    public var duration: Double { sampleRate > 0 ? Double(samples.count) / Double(sampleRate) : 0 }
    public var isSixteenKMono: Bool { sampleRate == 16_000 }

    public enum WavError: Error, CustomStringConvertible, Equatable {
        case tooShort
        case notRIFF
        case notWAVE
        case missingFmt
        case missingData
        case unsupportedFormat(audioFormat: Int, bitsPerSample: Int)

        public var description: String {
            switch self {
            case .tooShort: return "File is too short to be a WAV."
            case .notRIFF: return "Missing RIFF header."
            case .notWAVE: return "Not a WAVE file."
            case .missingFmt: return "No 'fmt ' chunk."
            case .missingData: return "No 'data' chunk."
            case .unsupportedFormat(let f, let b):
                return "Unsupported WAV encoding (audioFormat=\(f), bits=\(b)). "
                     + "Use 16-bit PCM or 32-bit float."
            }
        }
    }

    public init(contentsOf url: URL) throws {
        try self.init(data: try Data(contentsOf: url))
    }

    public init(data: Data) throws {
        let b = [UInt8](data)
        guard b.count >= 44 else { throw WavError.tooShort }
        guard b[0] == 0x52, b[1] == 0x49, b[2] == 0x46, b[3] == 0x46 else { throw WavError.notRIFF } // "RIFF"
        guard b[8] == 0x57, b[9] == 0x41, b[10] == 0x56, b[11] == 0x45 else { throw WavError.notWAVE } // "WAVE"

        var offset = 12
        var audioFormat = 0
        var channels = 0
        var rate = 0
        var bits = 0
        var dataStart = -1
        var dataSize = 0

        while offset + 8 <= b.count {
            let id = String(bytes: b[offset..<offset + 4], encoding: .ascii) ?? ""
            let size = Int(Self.u32(b, offset + 4))
            let body = offset + 8
            if id == "fmt " && body + 16 <= b.count {
                audioFormat = Int(Self.u16(b, body))
                channels = Int(Self.u16(b, body + 2))
                rate = Int(Self.u32(b, body + 4))
                bits = Int(Self.u16(b, body + 14))
            } else if id == "data" {
                dataStart = body
                // Guard against a size that runs past EOF (some encoders lie).
                dataSize = min(size, b.count - body)
            }
            // Chunks are word-aligned: an odd size is followed by a pad byte.
            offset = body + size + (size & 1)
        }

        guard channels > 0, rate > 0 else { throw WavError.missingFmt }
        guard dataStart >= 0 else { throw WavError.missingData }

        let mono: [Float]
        switch (audioFormat, bits) {
        case (1, 16):
            mono = Self.decodePCM16(b, start: dataStart, size: dataSize, channels: channels)
        case (3, 32):
            mono = Self.decodeFloat32(b, start: dataStart, size: dataSize, channels: channels)
        default:
            throw WavError.unsupportedFormat(audioFormat: audioFormat, bitsPerSample: bits)
        }

        self.sampleRate = rate
        self.channelCount = channels
        self.samples = mono
    }

    /// Direct init for tests / synthetic audio.
    public init(sampleRate: Int, channelCount: Int, samples: [Float]) {
        self.sampleRate = sampleRate
        self.channelCount = channelCount
        self.samples = samples
    }

    // MARK: - Decoding

    private static func decodePCM16(_ b: [UInt8], start: Int, size: Int, channels: Int) -> [Float] {
        let frameBytes = 2 * channels
        guard frameBytes > 0 else { return [] }
        let frames = size / frameBytes
        var out = [Float](); out.reserveCapacity(frames)
        var p = start
        for _ in 0..<frames {
            var acc: Float = 0
            for _ in 0..<channels {
                let raw = Int16(bitPattern: UInt16(b[p]) | (UInt16(b[p + 1]) << 8))
                acc += Float(raw) / 32768.0
                p += 2
            }
            out.append(acc / Float(channels))
        }
        return out
    }

    private static func decodeFloat32(_ b: [UInt8], start: Int, size: Int, channels: Int) -> [Float] {
        let frameBytes = 4 * channels
        guard frameBytes > 0 else { return [] }
        let frames = size / frameBytes
        var out = [Float](); out.reserveCapacity(frames)
        var p = start
        for _ in 0..<frames {
            var acc: Float = 0
            for _ in 0..<channels {
                let bits = UInt32(b[p]) | (UInt32(b[p + 1]) << 8)
                         | (UInt32(b[p + 2]) << 16) | (UInt32(b[p + 3]) << 24)
                acc += Float(bitPattern: bits)
                p += 4
            }
            out.append(acc / Float(channels))
        }
        return out
    }

    // MARK: - Encoding (used by tests + tooling)

    /// Serialize mono float samples as 16 kHz 16-bit PCM WAV bytes.
    public static func encodePCM16(samples: [Float], sampleRate: Int = 16_000) -> Data {
        var pcm = [UInt8](); pcm.reserveCapacity(samples.count * 2)
        for s in samples {
            let clamped = max(-1.0, min(1.0, s))
            // decodePCM16 divides by 32768, so encode must scale by 32768 too, or
            // the round-trip is systematically lossy. Clamp because +1.0 * 32768
            // == 32768 overflows Int16's +32767 max.
            let scaled = (clamped * 32768.0).rounded()
            let v = Int16(max(-32768.0, min(32767.0, scaled)))
            let u = UInt16(bitPattern: v)
            pcm.append(UInt8(u & 0xFF))
            pcm.append(UInt8((u >> 8) & 0xFF))
        }
        let dataSize = pcm.count
        let byteRate = sampleRate * 2
        var out = [UInt8]()
        out.append(contentsOf: Array("RIFF".utf8))
        out.append(contentsOf: le32(UInt32(36 + dataSize)))
        out.append(contentsOf: Array("WAVE".utf8))
        out.append(contentsOf: Array("fmt ".utf8))
        out.append(contentsOf: le32(16))          // fmt chunk size
        out.append(contentsOf: le16(1))            // PCM
        out.append(contentsOf: le16(1))            // mono
        out.append(contentsOf: le32(UInt32(sampleRate)))
        out.append(contentsOf: le32(UInt32(byteRate)))
        out.append(contentsOf: le16(2))            // block align
        out.append(contentsOf: le16(16))           // bits
        out.append(contentsOf: Array("data".utf8))
        out.append(contentsOf: le32(UInt32(dataSize)))
        out.append(contentsOf: pcm)
        return Data(out)
    }

    // MARK: - Little-endian helpers

    private static func u16(_ b: [UInt8], _ i: Int) -> UInt16 {
        UInt16(b[i]) | (UInt16(b[i + 1]) << 8)
    }
    private static func u32(_ b: [UInt8], _ i: Int) -> UInt32 {
        UInt32(b[i]) | (UInt32(b[i + 1]) << 8) | (UInt32(b[i + 2]) << 16) | (UInt32(b[i + 3]) << 24)
    }
    private static func le16(_ v: UInt16) -> [UInt8] { [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)] }
    private static func le32(_ v: UInt32) -> [UInt8] {
        [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)]
    }
}
