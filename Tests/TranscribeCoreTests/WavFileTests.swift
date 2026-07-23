import XCTest
@testable import TranscribeCore

final class WavFileTests: XCTestCase {

    func testMonoPCM16RoundTrip() throws {
        // A short ramp so quantization is the only expected difference.
        let n = 800
        let input = (0..<n).map { Float($0) / Float(n) * 2 - 1 } // -1 ... ~1
        let data = WavFile.encodePCM16(samples: input, sampleRate: 16_000)

        let wav = try WavFile(data: data)
        XCTAssertEqual(wav.sampleRate, 16_000)
        XCTAssertEqual(wav.channelCount, 1)
        XCTAssertEqual(wav.frameCount, n)
        XCTAssertTrue(wav.isSixteenKMono)

        // Values survive within one 16-bit quantization step.
        for (a, b) in zip(input, wav.samples) {
            XCTAssertEqual(a, b, accuracy: 1.0 / 32_000.0)
        }
        XCTAssertEqual(wav.duration, Double(n) / 16_000.0, accuracy: 1e-9)
    }

    func testStereoIsDownmixedToMono() throws {
        // Hand-build a 2-frame stereo PCM16 WAV: L=+1.0, R=-1.0 → mono ≈ 0.
        var pcm = [UInt8]()
        func s16(_ v: Int16) { let u = UInt16(bitPattern: v); pcm += [UInt8(u & 0xFF), UInt8(u >> 8)] }
        for _ in 0..<2 { s16(32767); s16(-32768) } // interleaved L,R per frame
        let data = makeWav(pcm: pcm, channels: 2, sampleRate: 16_000, bits: 16, audioFormat: 1)

        let wav = try WavFile(data: data)
        XCTAssertEqual(wav.channelCount, 2)
        XCTAssertEqual(wav.frameCount, 2)
        for v in wav.samples { XCTAssertEqual(v, 0, accuracy: 0.001) }
    }

    func testRejectsUnsupportedEncoding() {
        // 24-bit PCM is not supported.
        let data = makeWav(pcm: [0, 0, 0, 0, 0, 0], channels: 1,
                           sampleRate: 16_000, bits: 24, audioFormat: 1)
        XCTAssertThrowsError(try WavFile(data: data)) { error in
            guard case WavFile.WavError.unsupportedFormat = error else {
                return XCTFail("expected unsupportedFormat, got \(error)")
            }
        }
    }

    func testRejectsNonWav() {
        XCTAssertThrowsError(try WavFile(data: Data(repeating: 0, count: 8)))
    }

    // MARK: - helper

    private func makeWav(pcm: [UInt8], channels: Int, sampleRate: Int,
                         bits: Int, audioFormat: Int) -> Data {
        func le16(_ v: Int) -> [UInt8] { [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF)] }
        func le32(_ v: Int) -> [UInt8] {
            [UInt8(v & 0xFF), UInt8((v >> 8) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 24) & 0xFF)]
        }
        let blockAlign = channels * bits / 8
        let byteRate = sampleRate * blockAlign
        var out = [UInt8]()
        out += Array("RIFF".utf8) + le32(36 + pcm.count) + Array("WAVE".utf8)
        out += Array("fmt ".utf8) + le32(16) + le16(audioFormat) + le16(channels)
             + le32(sampleRate) + le32(byteRate) + le16(blockAlign) + le16(bits)
        out += Array("data".utf8) + le32(pcm.count) + pcm
        return Data(out)
    }
}
