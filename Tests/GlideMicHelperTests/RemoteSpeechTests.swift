import XCTest
@testable import GlideMicHelper

final class RemoteSpeechTests: XCTestCase {
    private var parser = RemoteSpeech()
    private var payload: [UInt8] {
        var data = [UInt8](repeating: 0, count: 70)
        data[0] = 0x32
        data[45] = 0x0b
        return data
    }

    private func voice(_ mask: UInt8 = 16) -> [UInt8] {
        [85, 0, 4, 0, 0x1b, 0x23, 0, 0x10, mask] + payload + [70, 0] + Array(repeating: 0, count: 8)
    }

    private let opusPayload = Data([0xB8, 0xFF, 0xFE])

    private func opus(_ sequence: UInt16, mask: UInt8 = 0x10) -> [UInt8] {
        var bytes: [UInt8] = [104, 0, 4, 0, 0x1b, 0x23, 0, 0x10, mask, 0x12, 0x34,
                              UInt8(truncatingIfNeeded: sequence), UInt8(sequence >> 8), UInt8(opusPayload.count)]
        bytes.append(contentsOf: opusPayload)
        return bytes + Array(repeating: 0, count: 108 - bytes.count)
    }

    private func line(_ data: [UInt8], handle: UInt8 = 1, type: UInt8 = 0x20,
                      direction: String = "RECV", aclLength: UInt8? = nil, padding: String = "") -> Data {
        let bytes: [UInt8] = [handle, type, aclLength ?? UInt8(data.count), 0] + data
        let hex = bytes.map { String(format: "%02X", $0) }.joined(separator: " ")
        return Data("12:10:00.000  Apple TV Remote  0x01  \(direction)  \(hex)\(padding)\r\n".utf8)
    }

    private func events(_ block: Data) -> [RemoteSpeech.Event] {
        var result = [RemoteSpeech.Event]()
        parser.consume(block) { result.append($0) }
        return result
    }

    func testFrameAndRelease() {
        XCTAssertEqual(events(line(voice(0))), [])
        let first = line(voice(0x11))
        XCTAssertEqual(events(first.prefix(56)), [])
        XCTAssertEqual(events(first.dropFirst(56) + line(voice(0))), [.speech(Data(payload)), .released])
    }

    func testPacketLoggerPaddedColumnsAndReassembledLength() {
        // Offline 'packetlogger convert -i ... -s -f nhdr' emits both forms.
        // The second line contains a full report but retains the length from
        // the first of the 27 + 27 + 27 + 8 byte fragments.
        let full = line(voice(), padding: "  ")
        let joined = line(voice(), aclLength: 27, padding: "  ")
        let up = line(voice(0), aclLength: 27, padding: "  ")
        let frame = RemoteSpeech.Event.speech(Data(payload))
        XCTAssertEqual(events(full + joined + up + full), [frame, frame, .released])
        XCTAssertEqual(events(joined), [])
        XCTAssertEqual(parser.stats.lines, 3)
        XCTAssertEqual(parser.stats.received, 3)
        XCTAssertEqual(parser.stats.voiceReports, 3)
        XCTAssertEqual(parser.stats.frames, 2)
    }

    func testReassembledLengthExceptionOnlyAppliesToCompleteA1513StartPackets() {
        let packet = voice()
        XCTAssertEqual(events(line(packet, aclLength: 26)), [])
        XCTAssertEqual(events(line(packet, type: 0x10, aclLength: 27)), [])
        XCTAssertEqual(events(line(Array(packet.dropLast()), aclLength: 27)), [])
        XCTAssertEqual(events(line([0], type: 0x10)), [])
        var other = packet
        other[5] = 0x24
        XCTAssertEqual(events(line(other, aclLength: 27)), [])
        XCTAssertEqual(parser.stats.voiceReports, 0)
        XCTAssertEqual(events(line(packet, type: 0x00, aclLength: 27)), [.speech(Data(payload))])
    }

    func testA1962AcceptsFragmentedAndJoinedOpusAndMutesOnRelease() {
        parser = RemoteSpeech(product: 0x026D)
        XCTAssertEqual(events(line(opus(0, mask: 0))), [])
        let value = opus(0xFFFF, mask: 0x11)
        for offset in stride(from: 0, to: value.count, by: 27) {
            let block = line(Array(value[offset..<(offset + 27)]), type: offset == 0 ? 0x20 : 0x10)
            XCTAssertEqual(events(block.prefix(31)), [])
            XCTAssertEqual(events(block.dropFirst(31)), offset == 81 ? [.speech(opusPayload)] : [])
        }
        XCTAssertEqual(events(line(opus(0), aclLength: 27)), [.speech(opusPayload)])
        XCTAssertEqual(events(line(opus(0)) + line(opus(0xFFFF))), [])
        XCTAssertEqual(events(line(opus(1))), [.speech(opusPayload)])
        var tail = opus(2, mask: 0)
        tail[14] = 0
        XCTAssertEqual(events(line(tail, aclLength: 27) + line(opus(3))), [.released])
        XCTAssertEqual(parser.stats.frames, 3)
    }

    func testA1962PinsFirstValidFormatAndLinkForAudioAndRelease() {
        let end: [UInt8] = [5, 0, 4, 0, 0x1b, 0x23, 0, 0x10, 0]
        for useOpus in [true, false] {
            parser = RemoteSpeech(product: 0x026D)
            let selected = useOpus ? opus(4) : voice()
            let other = useOpus ? voice() : opus(4)
            let otherTail = useOpus ? voice(0) : opus(5, mask: 0)
            let audio = useOpus ? opusPayload : Data(payload)
            var invalid = other
            invalid[useOpus ? 9 : 14] = 0
            XCTAssertEqual(events(line(invalid, handle: 2) + line(end)), [])
            XCTAssertEqual(events(line(selected)), [.speech(audio)])
            XCTAssertEqual(events(line(other) + line(otherTail)), [])
            XCTAssertEqual(events(line(useOpus ? opus(5) : voice(), handle: 2) + line(end, handle: 2)), [])
            XCTAssertEqual(events(line(useOpus ? opus(5) : voice())), [.speech(audio)])
            XCTAssertEqual(events(line(end)), [.released])
            XCTAssertEqual(events(line(selected)), [])
        }
    }

    func testA1962RejectsMalformedOrUnrelatedOpusWithoutClaimingASpeaker() {
        parser = RemoteSpeech(product: 0x026D)
        for offset in [0, 1, 2, 3, 4, 5, 6, 7, 13, 14] {
            var bytes = opus(1)
            bytes[offset] = 0xff
            XCTAssertEqual(events(line(bytes, handle: 2)), [])
        }
        for size: UInt8 in [0, 1, 95] {
            var bytes = opus(1)
            bytes[13] = size
            XCTAssertEqual(events(line(bytes)), [])
        }
        XCTAssertEqual(events(line(opus(1), direction: "SEND")), [])
        XCTAssertEqual(events(line(opus(1), aclLength: 26)), [])
        XCTAssertEqual(events(line(Array(opus(1).dropLast()), aclLength: 27)), [])
        XCTAssertEqual(events(line(opus(1) + [0])), [])
        XCTAssertEqual(events(line(Array(opus(1).prefix(27)))), [])
        XCTAssertEqual(events(line(Array(opus(1).dropFirst(27)), handle: 2, type: 0x10)), [])
        XCTAssertEqual(events(line(opus(1))), [.speech(opusPayload)])
    }

    func testFirstGenerationFormatsAreProductScoped() {
        let fragmented = line(Array(opus(1).prefix(27))) + line(Array(opus(1).dropFirst(27)), type: 0x10)
        for product in [0x0266, 0x0314, 0x0315, 0x0316, 0xFFFF] {
            parser = RemoteSpeech(product: product)
            XCTAssertEqual(events(line(opus(1)) + fragmented), [])
            XCTAssertEqual(events(line(voice())), product == 0x0266 ? [.speech(Data(payload))] : [])
        }
    }

    func testDiagnosticCountsSeparateFeatureWritesFromIncomingVoice() {
        let write: [UInt8] = [5, 0, 4, 0, 0x12, 0x1d, 0, 0x98, 1]
        var invalid = voice()
        invalid[9] = 0
        XCTAssertEqual(parser.stats.waitingForAudio(for: "A1513"), "No Bluetooth audio")
        XCTAssertEqual(events(line(write, direction: "SEND", padding: "  ")), [])
        XCTAssertEqual(parser.stats.waitingForAudio(for: "A1513"), "A1513 sent no audio")
        XCTAssertEqual(events(line(write.dropLast() + [0], direction: "SEND")), [])
        XCTAssertEqual(events(line(write)), [])
        XCTAssertEqual(events(line(invalid)), [])
        XCTAssertEqual(parser.stats.startRequests, 1)
        XCTAssertEqual(parser.stats.received, 2)
        XCTAssertEqual(parser.stats.voiceReports, 1)
        XCTAssertEqual(parser.stats.frames, 0)
        XCTAssertEqual(parser.stats.waitingForAudio(for: "A1513"), "Unexpected A1513 audio")
        XCTAssertEqual(parser.stats.waitingForAudio(for: "A1962"), "Unexpected A1962 audio")
    }

    func testFragmentationAndOtherConnections() {
        let packet = voice()
        XCTAssertEqual(events(line(Array(packet.prefix(27)))), [])
        XCTAssertEqual(events(line([1,2,3], handle: 2, type: 0x10)), [])
        XCTAssertEqual(events(line(Array(packet.dropFirst(27)), type: 0x10)), [.speech(Data(payload))])
        XCTAssertEqual(events(line(voice(), handle: 2)), [])
        XCTAssertEqual(events(line(voice(0), handle: 2)), [])
    }

    func testEndMarkersAreOnlyAcceptedFromActiveSpeaker() {
        for end in [[UInt8](arrayLiteral: 0x10, 16), [0, 0], [0, 4]] {
            parser = RemoteSpeech()
            let bytes: [UInt8] = [5, 0, 4, 0, 0x1b, 0x23, 0] + end
            XCTAssertEqual(events(line(bytes)), [])
            XCTAssertEqual(events(line(voice())), [.speech(Data(payload))])
            XCTAssertEqual(events(line(bytes, handle: 4)), [])
            XCTAssertEqual(events(line(bytes)), [.released])
        }
    }

    func testCorruptAudioCannotMaskRelease() {
        XCTAssertEqual(events(line(voice())), [.speech(Data(payload))])
        var data = voice(0)
        data[9] = 0
        XCTAssertEqual(events(line(data)), [.released])
    }

    func testRejectUnrelatedAndMalformedInput() {
        for offset in [0, 2, 4, 5, 6, 7, 9, 54, 79, 80] {
            var bytes = voice()
            bytes[offset] = 255
            XCTAssertTrue(events(line(bytes)).isEmpty)
        }
        XCTAssertTrue(events(line(voice(), direction: "SEND")).isEmpty)
        XCTAssertTrue(events(line(voice(), type: 0x10)).isEmpty)
        XCTAssertTrue(events(Data(repeating: 32, count: 8000) + line(voice())).isEmpty)
        XCTAssertTrue(events(line([5,0,4,0,0x1b,0x23,0,0,16])).isEmpty)
        XCTAssertEqual(events(line(voice())), [.speech(Data(payload))])
    }
}
