import AudioToolbox
import GlideCore
import MicBuffer
import XCTest
@testable import Glide
@testable import GlideMicHelper

/// Exercise the production render callback against synthetic PCM. The test
/// endpoint never opens an audio device or changes a system setting.
final class GlideAudioOutputTests: XCTestCase {
    private final class Endpoint: GlideAudioEndpoint {
        var starts = true
        var opens = true
        var calls: [String] = []
        var buffer: OpaquePointer?

        func start(_ buffer: OpaquePointer) -> Bool {
            calls.append("start")
            self.buffer = buffer
            return starts
        }

        func setGate(open: Bool) -> Bool {
            calls.append(open ? "open" : "closed")
            return !open || opens
        }

        func stop() {
            calls.append("stop")
            buffer = nil
        }
    }

    private let endpoint = Endpoint()

    func testWhiteRingRemoteDecodesOpusAndSpeexOnSeparateHolds() throws {
        let opus = try XCTUnwrap(Data(base64Encoded:
            "uH9cROMHHTId7f3G4pz9eNltBDM8k+oXgERkQF+T/hXtlI54EDBbJw4dIDk9hEb1lDUABiXAT0ngwXc9"))
        let speex = try tonePackets()
        for useOpus in [true, false] {
            let stream = try XCTUnwrap(RemoteVoiceStream(.virtualInput, remote: .a1962) {
                GlideAudioOutput(endpoint: endpoint)
            })
            var parser = RemoteSpeech(product: RemoteModel.a1962.rawValue)
            var frames = 0
            var releases = 0
            for index in 0...speex.count {
                let mask: UInt8 = index == speex.count ? 0 : 0x10
                var body: [UInt8] = [useOpus ? 104 : 85, 0, 4, 0, 0x1B, 0x23, 0, 0x10, mask]
                if useOpus {
                    body += [0, 0, UInt8(index), 0, UInt8(opus.count)]
                    body += opus
                    body += Array(repeating: 0, count: 94 - opus.count)
                } else {
                    body += speex[index % speex.count]
                    body += [70, 0] + Array(repeating: 0, count: 8)
                }
                let acl: [UInt8] = [1, 0x20, 27, 0] + body
                let hex = acl.map { String(format: "%02X", $0) }.joined(separator: " ")
                parser.consume(Data("12:10:00.000  0x0001  RECV  \(hex)\r\n".utf8)) { event in
                    switch event {
                    case .speech(let audio):
                        guard case .level = stream.process(audio) else { return XCTFail("Missing A1962 audio") }
                        frames += 1
                    case .released:
                        stream.mute()
                        releases += 1
                    }
                }
                if mask != 0 {
                    XCTAssertTrue(try render(960).contains { abs($0) > 0.01 })
                    XCTAssertNil(stream.process(useOpus ? speex[0] : opus))
                }
            }
            XCTAssertEqual(frames, speex.count)
            XCTAssertEqual(releases, 1)
            XCTAssertEqual(try render(960, silent: true), Array(repeating: 0, count: 960))
            stream.stop()
        }
    }

    func testOpusToneReachesVirtualInputAndReleaseSilencesQueuedAudio() throws {
        for model in [RemoteModel.a2540, .a2854, .a3592] {
            endpoint.calls = []
            try verifyOpusInput(model)
        }
    }

    private func verifyOpusInput(_ model: RemoteModel) throws {
        let stream = try XCTUnwrap(RemoteVoiceStream(.virtualInput, remote: model) {
            GlideAudioOutput(endpoint: endpoint)
        })
        // Synthetic 400 Hz tone, 20 ms of 16 kHz mono Opus in a 60-byte test packet.
        let packet = try XCTUnwrap(Data(base64Encoded:
            "uH9cROMHHTId7f3G4pz9eNltBDM8k+oXgERkQF+T/hXtlI54EDBbJw4dIDk9hEb1lDUABiXAT0ngwXc9"))
        var parser = try XCTUnwrap(ClickpadHelperStream(address: "02:AA:BB:CC:DD:01",
                                                       product: model.rawValue, soleRemote: true))
        var accepted = 0
        for sequence: UInt8 in 0..<4 {
            var notification: [UInt8] = [0x42, 0x20, 106, 0, 102, 0, 4, 0, 0x1B, 0x35, 0, 0, 0, sequence, 0, 60]
            notification += packet
            notification += Array(repeating: 0, count: 34)
            let hex = notification.map { String(format: "%02X", $0) }.joined(separator: " ")
            let row = "Oct 09 08:53:21.000  00:00:00:00:00:00  0x0042  RECV  \(hex)\r\n"
            parser.consume(Data(row.utf8)) { frame in
                guard case .level = stream.process(frame.opus) else { return XCTFail("Missing \(model.modelNumber) level") }
                accepted += 1
            }
        }
        XCTAssertEqual(accepted, 2)
        let frame = try render(960)
        XCTAssertTrue(frame.contains { abs($0) > 0.01 })
        stream.mute()
        XCTAssertEqual(try render(960, silent: true), [Float](repeating: 0, count: 960))
        stream.stop()
        XCTAssertEqual(endpoint.calls, ["start", "open", "closed", "stop"])
    }

    func testDecodedVoiceFeedsVirtualInputAndWaveformAndMutesOnRelease() throws {
        let stream = try XCTUnwrap(RemoteVoiceStream(.virtualInput) { GlideAudioOutput(endpoint: endpoint) })
        var peak = 0.0
        for packet in try tonePackets(count: 50) {
            guard case let .level(value) = stream.process(packet) else {
                return XCTFail("Missing level from accepted packet")
            }
            peak = max(peak, value)
            let samples = try render(960)
            XCTAssertTrue(samples.contains { abs($0) > 0.01 })
        }
        XCTAssertGreaterThan(peak, 0.5)
        stream.mute()
        XCTAssertEqual(try render(960, silent: true), Array(repeating: 0, count: 960))
        stream.stop()
        XCTAssertEqual(endpoint.calls, ["start", "open", "closed", "stop"])
    }

    private func render(_ frames: Int, silent: Bool = false) throws -> [Float] {
        let context = try XCTUnwrap(endpoint.buffer)
        var samples = [Float](repeating: .nan, count: frames)
        var flags: AudioUnitRenderActionFlags = []
        var time = AudioTimeStamp()
        samples.withUnsafeMutableBytes { bytes in
            let mono = AudioBuffer(mNumberChannels: 1, mDataByteSize: UInt32(bytes.count),
                                   mData: bytes.baseAddress)
            var output = AudioBufferList(mNumberBuffers: 1, mBuffers: mono)
            XCTAssertEqual(GlideMicRender(UnsafeMutableRawPointer(context), &flags, &time,
                                          0, UInt32(frames), &output), noErr)
        }
        XCTAssertEqual(flags.contains(.unitRenderAction_OutputIsSilence), silent)
        return samples
    }

    func testGateEncapsulatesOnlyRunningAudioAndStopsOnce() throws {
        let output = try XCTUnwrap(GlideAudioOutput(endpoint: endpoint))
        XCTAssertEqual(endpoint.calls, ["start", "open"])
        output.stop()
        output.write([123])
        output.stop()
        XCTAssertEqual(endpoint.calls, ["start", "open", "closed", "stop"])
    }

    func testStartOrGateFailureClosesAndDisposes() {
        endpoint.starts = false
        XCTAssertNil(GlideAudioOutput(endpoint: endpoint))
        XCTAssertEqual(endpoint.calls, ["start", "closed", "stop"])
        endpoint.calls = []
        endpoint.starts = true
        endpoint.opens = false
        XCTAssertNil(GlideAudioOutput(endpoint: endpoint))
        XCTAssertEqual(endpoint.calls, ["start", "open", "closed", "stop"])
    }

    func testMuteDiscardsBacklogAndRejectsFuturePacketsBeforeTeardown() throws {
        let output = try XCTUnwrap(GlideAudioOutput(endpoint: endpoint))
        defer { output.stop() }
        output.write(Array(repeating: 16384, count: 320))
        XCTAssertEqual(try render(1), [0.5])
        output.mute()
        XCTAssertEqual(try render(256, silent: true), [Float](repeating: 0, count: 256))
        let buffer = try XCTUnwrap(endpoint.buffer)
        var sample: Int16 = -16384
        XCTAssertFalse(GlideMicBufferWrite(buffer, &sample, 1))
        output.write([sample])
        output.mute()
        XCTAssertEqual(try render(960, silent: true), [Float](repeating: 0, count: 960))
        XCTAssertEqual(endpoint.calls, ["start", "open"])
    }

    func testMuteWithStalledProducerAndDuringStop() throws {
        let output = try XCTUnwrap(GlideAudioOutput(endpoint: endpoint))
        let stalled = DispatchSemaphore(value: 0)
        let resume = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            output.write([16384])
            stalled.signal()
            resume.wait()
            output.write([-16384])
            output.stop()
            finished.signal()
        }
        XCTAssertEqual(stalled.wait(timeout: .now() + 2), .success)
        output.mute()
        XCTAssertEqual(try render(3, silent: true), [0, 0, 0])
        resume.signal()
        for _ in 0..<100 { output.mute() }
        XCTAssertEqual(finished.wait(timeout: .now() + 2), .success)
        output.mute()
        XCTAssertEqual(endpoint.calls, ["start", "open", "closed", "stop"])
    }

    func testDeinitClosesGateAndNextHoldStartsSilent() throws {
        do {
            let output = try XCTUnwrap(GlideAudioOutput(endpoint: endpoint))
            output.write([32767, -32768])
        }
        XCTAssertEqual(endpoint.calls, ["start", "open", "closed", "stop"])
        let next = try XCTUnwrap(GlideAudioOutput(endpoint: endpoint))
        defer { next.stop() }
        XCTAssertEqual(try render(6, silent: true), [Float](repeating: 0, count: 6))
    }

    func testInterpolatesAcrossPacketsAndSilencesUnderruns() throws {
        let output = try XCTUnwrap(GlideAudioOutput(endpoint: endpoint))
        defer { output.stop() }
        output.write([0, 12288])
        output.write([-12288])
        XCTAssertEqual(try render(4), [0, 0, 0, 0.125])
        XCTAssertEqual(try render(7), [0.25, 0.375, 0.125, -0.125, -0.375, 0, 0])
        XCTAssertEqual(try render(2, silent: true), [0, 0])
    }

    func testEachRemotePacketRenders960FramesEvenAcrossWraparound() throws {
        let output = try XCTUnwrap(GlideAudioOutput(endpoint: endpoint))
        defer { output.stop() }
        for i in 0..<20 {
            let sample: Int16 = i.isMultiple(of: 2) ? .min : .max
            output.write(Array(repeating: sample, count: 320))
            let pcm = try render(256) + render(704)
            XCTAssertEqual(pcm.count, 960)
            XCTAssertTrue(pcm.dropFirst(2).allSatisfy { $0 == Float(sample) / 32768 })
        }
        XCTAssertEqual(try render(1, silent: true), [0])
    }

    func testOverrunDropsWholePacketAndPreservesQueuedSamples() throws {
        let output = try XCTUnwrap(GlideAudioOutput(endpoint: endpoint))
        defer { output.stop() }
        for _ in 0..<8 {
            output.write(Array(repeating: 16384, count: 320))
        }
        output.write(Array(repeating: -16384, count: 320))
        XCTAssertTrue(try render(8 * 960).allSatisfy { $0 == 0.5 })
        XCTAssertEqual(try render(1, silent: true), [0])
    }
}
