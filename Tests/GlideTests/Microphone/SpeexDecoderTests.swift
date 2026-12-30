import Foundation
import Security
import XCTest
import speex
@testable import Glide
@testable import GlideMicHelper
import GlideMicIPC

/// Synthetic 400 Hz, 16 kHz mono. Each 20 ms packet contains eight cycles.
func tonePackets(count: Int = 6) throws -> [Data] {
    let tone = (0..<320).map { Int16(12000 * sin(2 * Double.pi * Double($0) / 40)) }
    return try speexPackets(Array(repeating: tone, count: count))
}

func speexPackets(_ frames: [[Int16]]) throws -> [Data] {
    let mode = try XCTUnwrap(speex_lib_get_mode(SPEEX_MODEID_WB))
    let encoder = try XCTUnwrap(speex_encoder_init(mode))
    defer { speex_encoder_destroy(encoder) }
    var quality: Int32 = 8
    XCTAssertEqual(speex_encoder_ctl(encoder, SPEEX_SET_QUALITY, &quality), 0)
    var bits = SpeexBits()
    speex_bits_init(&bits)
    defer { speex_bits_destroy(&bits) }

    return frames.map { frame in
        precondition(frame.count == 320)
        var input = frame
        speex_bits_reset(&bits)
        XCTAssertEqual(speex_encode_int(encoder, &input, &bits), 1)
        let length = speex_bits_nbytes(&bits)
        XCTAssertEqual(length, 70)
        var packet = [CChar](repeating: 0, count: Int(length))
        XCTAssertEqual(speex_bits_write(&bits, &packet, length), length)
        return packet.withUnsafeBytes { Data($0) }
    }
}

final class SpeexDecoderTests: XCTestCase {
    private func verifiedAppleCode(_ path: String, directory: Bool, identifier: String) -> Bool {
        let url = URL(fileURLWithPath: path, isDirectory: directory)
        guard url.resolvingSymlinksInPath().path == path else { return false }
        var code: SecStaticCode?
        var requirement: SecRequirement?
        let rule = "identifier \"\(identifier)\" and anchor apple"
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess,
              let requirement else { return false }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate)
        return SecStaticCodeCheckValidity(code, flags.union(.noNetworkAccess), requirement) == errSecSuccess
    }

    /// Produce a synthetic PacketLogger file, never a live Bluetooth trace.
    /// Keep this integration test optional for machines without Apple’s tools.
    func testApplePacketLoggerToRemoteMeter() throws {
        let roots = MicrophoneIPC.toolLocations + [MicrophoneIPC.directory + "/Apple"]
        let present = roots.filter { FileManager.default.isExecutableFile(atPath: $0 + "/Resources/packetlogger") }
        guard !present.isEmpty else { throw XCTSkip("No local PacketLogger runtime for the offline test") }
        guard let root = present.first(where: {
            verifiedAppleCode($0 + "/Resources/packetlogger", directory: false, identifier: "com.apple.packetlogger")
                && verifiedAppleCode($0 + "/Frameworks/PacketDecoder.framework", directory: true,
                                     identifier: "com.apple.PacketDecoder")
        }) else {
            return XCTFail("No local PacketLogger runtime passed Apple signature and path verification")
        }
        let command = root + "/Resources/packetlogger"
        let packets = try tonePackets(count: 52)
        var fixture = Data()
        for (index, packet) in packets.enumerated() {
            // Include a release then a trailing frame that must never pass.
            let mask: UInt8 = index == 50 ? 0 : 16
            var body = Data([85, 0, 4, 0, 0x1b, 0x23, 0, 0x10, mask])
            body += packet
            body += Data([70, 0]) + Data(repeating: 0, count: 8)
            let size = index.isMultiple(of: 2) ? 27 : body.count
            for offset in stride(from: 0, to: body.count, by: size) {
                let chunk = body.dropFirst(offset).prefix(size)
                // Big-endian .pklg length and timestamp, type 3 = inbound ACL.
                for word in [13 + chunk.count, 1_760_000_000 + index / 50, index % 50 * 20_000 + offset] {
                    withUnsafeBytes(of: UInt32(word).bigEndian) { fixture.append(contentsOf: $0) }
                }
                fixture += Data([3, 1, offset == 0 ? 0x20 : 0x10, UInt8(chunk.count), 0])
                fixture += chunk
            }
        }
        let file = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pklg")
        try fixture.write(to: file, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: file) }
        let task = Process()
        task.executableURL = URL(fileURLWithPath: command)
        task.arguments = PacketLoggerTerminal.arguments + ["-i", file.path]
        task.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        task.standardOutput = pipe
        try task.run()
        let stream = try XCTUnwrap(RemoteVoiceStream(.meter))
        var parser = RemoteSpeech()
        var count = 0, releases = 0
        var peak = 0.0
        while let block = try pipe.fileHandleForReading.read(upToCount: 197), !block.isEmpty {
            parser.consume(block) { event in
                switch event {
                case .speech(let data):
                    XCTAssertEqual(data, packets[count])
                    guard case let .level(level) = stream.process(data) else {
                        XCTFail("Speex decoding failed")
                        return
                    }
                    peak = max(peak, level)
                    count += 1
                case .released: releases += 1
                }
            }
        }
        task.waitUntilExit()
        XCTAssertEqual(task.terminationStatus, 0)
        XCTAssertEqual(count, 50)
        XCTAssertGreaterThan(peak, 0.5)
        XCTAssertEqual(releases, 1)
    }

    func testMeterDecodesSpeechWithoutOpeningAnAudioDevice() throws {
        let stream = try XCTUnwrap(RemoteVoiceStream(.meter) {
            XCTFail("A local test must never open the virtual input")
            return nil
        })
        XCTAssertNil(stream.process(Data(repeating: 0, count: 70)))
        var peak = 0.0
        for packet in try tonePackets() {
            guard case let .level(level) = stream.process(packet) else {
                return XCTFail("Missing meter reading")
            }
            peak = max(peak, level)
        }
        XCTAssertGreaterThan(peak, 0.5)
        XCTAssertNil(RemoteVoiceStream(.virtualInput) { nil })
    }

    func testSyntheticWidebandRoundTripPreservesToneAcrossFrames() throws {
        let decoder = try XCTUnwrap(SpeexDecoder())
        let packets = try tonePackets()
        var pcm: [Int16] = []
        for packet in packets {
            let frame = try XCTUnwrap(decoder.decode(packet))
            XCTAssertEqual(frame.count, 320)
            pcm += frame
        }
        // Allow codec startup delay. Measure tone energy independently of phase.
        var real = 0.0, imaginary = 0.0
        for (i, sample) in pcm.suffix(640).enumerated() {
            let phase = 2 * Double.pi * Double(i) / 40
            real += Double(sample) * cos(phase)
            imaginary += Double(sample) * sin(phase)
        }
        XCTAssertGreaterThan(hypot(real, imaginary) / 320, 3000)
    }

    func testInvalidFramesDoNotPoisonDecoderState() throws {
        let decoder = try XCTUnwrap(SpeexDecoder())
        let reference = try XCTUnwrap(SpeexDecoder())
        let packets = try tonePackets()
        XCTAssertEqual(decoder.decode(packets[0]), reference.decode(packets[0]))
        let valid = packets[1]
        var wrongBand = valid
        wrongBand[45] &= 0xf0
        XCTAssertNil(decoder.decode(Data()))
        XCTAssertNil(decoder.decode(valid.dropLast()))
        XCTAssertNil(decoder.decode(valid + Data([0])))
        XCTAssertNil(decoder.decode(Data(repeating: 0, count: 70)))
        XCTAssertNil(decoder.decode(wrongBand))
        let wrapped = Data([0x10, 0x10]) + valid + Data(repeating: 0, count: 10)
        XCTAssertNil(decoder.decode(wrapped))
        let frame = try XCTUnwrap(decoder.decode(wrapped[2..<72]))
        XCTAssertEqual(frame, reference.decode(valid))
    }
}
