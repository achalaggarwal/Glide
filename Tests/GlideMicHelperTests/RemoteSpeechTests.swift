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

    func testDiagnosticCountsSeparateFeatureWritesFromIncomingVoice() {
        let write: [UInt8] = [5, 0, 4, 0, 0x12, 0x1d, 0, 0x98, 1]
        var invalid = voice()
        invalid[9] = 0
        XCTAssertEqual(parser.stats.waitingForAudio, "No Bluetooth audio")
        XCTAssertEqual(events(line(write, direction: "SEND", padding: "  ")), [])
        XCTAssertEqual(parser.stats.waitingForAudio, "A1513 sent no audio")
        XCTAssertEqual(events(line(write.dropLast() + [0], direction: "SEND")), [])
        XCTAssertEqual(events(line(write)), [])
        XCTAssertEqual(events(line(invalid)), [])
        XCTAssertEqual(parser.stats.startRequests, 1)
        XCTAssertEqual(parser.stats.received, 2)
        XCTAssertEqual(parser.stats.voiceReports, 1)
        XCTAssertEqual(parser.stats.frames, 0)
        XCTAssertEqual(parser.stats.waitingForAudio, "Unexpected A1513 audio")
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
