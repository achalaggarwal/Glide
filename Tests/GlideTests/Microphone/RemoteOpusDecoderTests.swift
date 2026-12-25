import AVFAudio
import XCTest
@testable import Glide

final class RemoteOpusDecoderTests: XCTestCase {
    // Encode 400 Hz at 48 kHz so that the decoder must produce the same
    // frequency at 16 kHz before resampling to the virtual input’s 48 kHz.
    static func tonePackets() throws -> [Data] {
        let pcm = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1))
        var stream = AudioStreamBasicDescription()
        stream.mFormatID = kAudioFormatOpus
        stream.mSampleRate = 48_000
        stream.mChannelsPerFrame = 1
        stream.mFramesPerPacket = 960
        let opus = try XCTUnwrap(AVAudioFormat(streamDescription: &stream))
        let encoder = try XCTUnwrap(AVAudioConverter(from: pcm, to: opus))
        let tone = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: 960))
        tone.frameLength = 960
        let samples = try XCTUnwrap(tone.floatChannelData)
        for i in 0..<960 { samples[0][i] = 0.4 * sin(2 * Float.pi * Float(i) / 120) }
        let output = AVAudioCompressedBuffer(format: opus, packetCapacity: 1,
                                             maximumPacketSize: encoder.maximumOutputPacketSize)
        return try (0..<6).map { _ in
            var error: NSError?
            let result = encoder.convert(to: output, error: &error) { _, status in
                status.pointee = .haveData
                return tone
            }
            if let error { throw error }
            XCTAssertEqual(result, .haveData)
            XCTAssertEqual(output.packetCount, 1)
            return Data(bytes: output.data, count: Int(output.byteLength))
        }
    }

    func testNativeOpusRoundTripAt16kHz() throws {
        let decoder = try XCTUnwrap(RemoteOpusDecoder())
        var samples = [Int16]()
        for packet in try Self.tonePackets() {
            let frame = try XCTUnwrap(decoder.decode(packet))
            XCTAssertEqual(frame.count, 320)
            samples += frame
        }
        var real = 0.0, imaginary = 0.0
        for (index, sample) in samples.suffix(640).enumerated() {
            let phase = 2 * Double.pi * Double(index) / 40
            real += Double(sample) * cos(phase)
            imaginary += Double(sample) * sin(phase)
        }
        XCTAssertGreaterThan(hypot(real, imaginary) / 320, 3000)
    }

    func testWidebandCELTSilenceUsesOneFramePerPacket() throws {
        let decoder = try XCTUnwrap(RemoteOpusDecoder())
        let silence = Data([0xB8, 0xFF, 0xFE])
        for _ in 0..<3 {
            let frame = try XCTUnwrap(decoder.decode(silence))
            XCTAssertEqual(frame.count, 320)
            XCTAssertTrue(frame.allSatisfy { abs(Int($0)) <= 1 })
        }
    }

    func testRejectsWrongDurationStereoAndMalformedPacketsBeforeDecoding() throws {
        let decoder = try XCTUnwrap(RemoteOpusDecoder())
        XCTAssertNil(decoder.decode(Data()))
        XCTAssertNil(decoder.decode(Data([0xF8])))
        XCTAssertNil(decoder.decode(Data([0xF8]) + Data(repeating: 0, count: 1276)))
        for toc: UInt8 in [0x00, 0x10, 0x18, 0xE0, 0xE8, 0xF0, 0xFC, 0xF9, 0xFA, 0xFB] {
            XCTAssertNil(decoder.decode(Data([toc, 0xFF, 0xFE])))
        }
        let packet = try XCTUnwrap(Self.tonePackets().first)
        let wrapped = Data([0xFF]) + packet
        XCTAssertEqual(decoder.decode(wrapped.dropFirst())?.count, 320)
    }
}
