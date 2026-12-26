import Foundation
import GlideMicIPC
import Security
import XCTest
@testable import GlideMicHelper

final class ClickpadHelperStreamTests: XCTestCase {
    private let address = "02:AA:BB:CC:DD:01"
    private let other = "02:AA:BB:CC:DD:02"
    private let zero = "00:00:00:00:00:00"

    /// The converter reads only a synthetic file. Never attach to a live transport.
    func testOnePacketLoggerTerminalFeedsBothRemoteParsers() throws {
        func signed(_ path: String, identifier: String, directory: Bool = false) -> Bool {
            let url = URL(fileURLWithPath: path, isDirectory: directory)
            var code: SecStaticCode?
            var requirement: SecRequirement?
            let rule = "identifier \"\(identifier)\" and anchor apple"
            guard url.resolvingSymlinksInPath().path == path,
                  SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
                  SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess,
                  let requirement else { return false }
            let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate)
            return SecStaticCodeCheckValidity(code, flags.union(.noNetworkAccess), requirement) == errSecSuccess
        }
        let roots = Array(MicrophoneIPC.toolLocations.reversed()) + [MicrophoneIPC.directory + "/Apple"]
        let present = roots.filter { FileManager.default.isExecutableFile(atPath: $0 + "/Resources/packetlogger") }
        guard !present.isEmpty else { throw XCTSkip("No local PacketLogger runtime for the offline test") }
        guard let root = present.first(where: {
            signed($0 + "/Resources/packetlogger", identifier: "com.apple.packetlogger") &&
            signed($0 + "/Frameworks/PacketDecoder.framework", identifier: "com.apple.PacketDecoder", directory: true)
        }) else { return XCTFail("No Apple-signed PacketLogger runtime at a verified path") }

        let opus = try XCTUnwrap(Data(base64Encoded:
            "uH9cROMHHTId7f3G4pz9eNltBDM8k+oXgERkQF+T/hXtlI54EDBbJw4dIDk9hEb1lDUABiXAT0ngwXc9"))
        XCTAssertEqual(opus.count, 60)
        var fixture = Data()
        for sequence in 0..<8 {
            var body = Data([102, 0, 4, 0, 0x1B, 0x35, 0, 0, 0, UInt8(sequence), 0, 60])
            body += opus
            body += Data(repeating: 0, count: 34)
            let size = sequence.isMultiple(of: 2) ? 27 : body.count
            for offset in stride(from: 0, to: body.count, by: size) {
                let chunk = body.dropFirst(offset).prefix(size)
                // Big-endian record length and timestamp, then inbound ACL on link 0x42.
                for word in [13 + chunk.count, 1_760_000_000, sequence * 20_000 + offset] {
                    withUnsafeBytes(of: UInt32(word).bigEndian) { fixture.append(contentsOf: $0) }
                }
                fixture += Data([3, 0x42, offset == 0 ? 0x20 : 0x10, UInt8(chunk.count), 0])
                fixture += chunk
            }
        }
        // Add an A1513 frame on a different ACL link to the same synthetic
        // stream. Each parser must ignore the other model's notifications.
        var speex = Data(repeating: 0, count: 70)
        speex[0] = 0x32
        speex[45] = 0x0B
        let voice = Data([85, 0, 4, 0, 0x1B, 0x23, 0, 0x10, 16]) + speex
            + Data([70, 0]) + Data(repeating: 0, count: 8)
        for word in [13 + voice.count, 1_760_000_000, 160_000] {
            withUnsafeBytes(of: UInt32(word).bigEndian) { fixture.append(contentsOf: $0) }
        }
        fixture += Data([3, 1, 0x20, UInt8(voice.count), 0]) + voice
        let file = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pklg")
        try fixture.write(to: file, options: .withoutOverwriting)
        defer { try? FileManager.default.removeItem(at: file) }
        var parser = try XCTUnwrap(ClickpadHelperStream(address: address, product: 0x0316, soleRemote: true))
        var sequences: [UInt16] = []
        let task = Process()
        task.executableURL = URL(fileURLWithPath: root + "/Resources/packetlogger")
        task.arguments = PacketLoggerTerminal.arguments + ["-i", file.path]
        task.standardError = FileHandle.nullDevice
        var first = RemoteSpeech()
        var firstEvents: [RemoteSpeech.Event] = []
        let master = try PacketLoggerTerminal.start(task)
        defer {
            close(master)
            if task.isRunning { task.terminate() }
        }
        XCTAssertEqual(isatty(master), 1)
        var bytes = [UInt8](repeating: 0, count: 197)
        var input = pollfd(fd: master, events: Int16(POLLIN), revents: 0)
        while true {
            guard poll(&input, 1, 3000) > 0 else { return XCTFail("Synthetic conversion stalled") }
            let count = Darwin.read(master, &bytes, bytes.count)
            if count == 0 || (count < 0 && errno == EIO) { break }
            guard count > 0 else { return XCTFail("Terminal read failed") }
            let block = Data(bytes.prefix(count))
            first.consume(block) { firstEvents.append($0) }
            parser.consume(block) {
                XCTAssertEqual($0.opus, opus)
                sequences.append($0.sequence)
            }
        }
        task.waitUntilExit()
        parser.end()
        XCTAssertEqual(task.terminationStatus, 0)
        XCTAssertEqual(sequences, Array(UInt16(2)..<8))
        XCTAssertEqual(firstEvents, [.speech(speex)])
    }

    private func notification(_ sequence: UInt16, attribute: UInt16 = 0x0123) -> [UInt8] {
        var body: [UInt8] = [102, 0, 4, 0, 0x1B, UInt8(truncatingIfNeeded: attribute), UInt8(attribute >> 8),
                             0, 0, UInt8(truncatingIfNeeded: sequence), UInt8(sequence >> 8), 3, 0xB8, 0xFF, 0xFE]
        body += Array(repeating: 0, count: 106 - body.count)
        return body
    }

    private func row(_ body: [UInt8], mac: String = "02:AA:BB:CC:DD:01", link: UInt16 = 0x042,
                     boundary: UInt8 = 2, length: UInt8? = nil, direction: String = "RECV") -> Data {
        let acl: [UInt8] = [UInt8(truncatingIfNeeded: link), UInt8(link >> 8) | (boundary << 4),
                   length ?? UInt8(body.count), 0] + body
        let hex = acl.map { String(format: "%02X", $0) }.joined(separator: " ")
        let handle = String(format: "0x%04X", link)
        return Data("Oct 09 08:53:21.000  \(mac)  \(handle) \(direction)  \(hex)   \r\n".utf8)
    }

    private func read(_ input: Data, _ parser: inout ClickpadHelperStream) -> [UInt16] {
        var sequences: [UInt16] = []
        parser.consume(input) {
            sequences.append($0.sequence)
            XCTAssertEqual($0.opus, Data([0xB8, 0xFF, 0xFE]))
        }
        return sequences
    }

    func testOnlyKnownClickpadProductsUseOpus() throws {
        for product in [0x0266, 0x026D, 0x0313, 0x0317, 0, -1, 0x10316] {
            XCTAssertFalse(ClickpadMicrophone.supports(product: product))
            XCTAssertNil(ClickpadHelperStream(address: address, product: product, soleRemote: true))
        }
        for (product, model) in [(0x0314, "A2540"), (0x0315, "A2854"), (0x0316, "A3592")] {
            XCTAssertTrue(ClickpadMicrophone.supports(product: product))
            XCTAssertEqual(ClickpadMicrophone.modelNumber(for: product), model)
            var parser = try XCTUnwrap(ClickpadHelperStream(address: address, product: product))
            let frame = notification(1)
            XCTAssertEqual(read(row(frame, mac: other), &parser), [])
            XCTAssertEqual(parser.waitingForAudio, "No \(model) match")
            var invalid = frame
            invalid[12] = 0
            XCTAssertEqual(read(row(invalid), &parser), [])
            XCTAssertEqual(parser.waitingForAudio, "Unsupported \(model) audio")
            XCTAssertEqual(read(row(frame), &parser), [1])
        }
    }

    func testEveryClickpadModelRequiresSoleRemoteForRedactedAudio() throws {
        for product in [0x0314, 0x0315, 0x0316] {
            let first = row(notification(1), mac: zero) + row(notification(2), mac: zero)
            let third = row(notification(3), mac: zero)
            var multiple = try XCTUnwrap(ClickpadHelperStream(address: address, product: product))
            XCTAssertEqual(read(first + third, &multiple), [])
            var sole = try XCTUnwrap(ClickpadHelperStream(address: address, product: product, soleRemote: true))
            XCTAssertEqual(read(first, &sole), [])
            XCTAssertEqual(read(third, &sole), [3])
            sole.requireAddress()
            XCTAssertEqual(read(row(notification(4), mac: zero), &sole), [])
            XCTAssertEqual(read(row(notification(4)), &sole), [4])
        }
    }

    func testRequiresExplicitIdentityAndValidConnection() throws {
        for invalid in ["", zero, "FFFFFFFFFFFF", "02:AA:BB-CC:DD:01", "02:AA:BB:CC:DD", "02AAggCCDD01"] {
            XCTAssertNil(ClickpadHelperStream(address: invalid, product: 0x0316, soleRemote: true))
        }
        for mac in [address, "02-aa-bb-cc-dd-01", "02aabbccdd01"] {
            var parser = try XCTUnwrap(ClickpadHelperStream(address: mac, product: 0x0316))
            XCTAssertEqual(read(row(notification(1), mac: "02-AA-BB-CC-DD-01", link: 0xEFF), &parser), [1])
        }
    }

    func testFeedStatusDistinguishesEmptyPartialAndUnmatchedInput() throws {
        XCTAssertEqual(PacketLoggerTerminal.arguments, ["convert", "-s", "-f", "ahdr"])
        var parser = try XCTUnwrap(ClickpadHelperStream(address: address, product: 0x0316))
        XCTAssertEqual(read(Data(), &parser), [])
        XCTAssertEqual(parser.waitingForAudio, "No PacketLogger output")
        let frame = notification(1)
        let incoming = row(frame, mac: other)
        XCTAssertEqual(read(row(frame, direction: "SEND") + incoming.dropLast(), &parser), [])
        XCTAssertEqual(parser.waitingForAudio, "No incoming packets")
        XCTAssertEqual(read(incoming.suffix(1), &parser), [])
        XCTAssertEqual(parser.waitingForAudio, "No A3592 match")
        XCTAssertEqual(read(row(Array(frame.prefix(27))), &parser), [])
        XCTAssertEqual(parser.waitingForAudio, "No A3592 audio")
        XCTAssertEqual(read(row(Array(frame.dropFirst(27)), boundary: 1), &parser), [1])
    }

    func testCaptureCanBeVerifiedIndependentlyOfAudio() throws {
        var parser = try XCTUnwrap(ClickpadHelperStream(address: address, product: 0x0316, soleRemote: true))
        let ordinary: [UInt8] = [12, 0, 4, 0, 0x1B, 0x10, 0] + Array(repeating: 0, count: 9)
        XCTAssertEqual(read(row(ordinary, length: 1), &parser), [])
        XCTAssertEqual(parser.waitingForAudio, "No incoming packets")
        XCTAssertEqual(read(row(ordinary, mac: zero), &parser), [])
        XCTAssertEqual(parser.waitingForAudio, "No A3592 match")
        XCTAssertEqual(read(row(ordinary), &parser), [])
        XCTAssertEqual(parser.waitingForAudio, "No A3592 audio")
        XCTAssertEqual(parser.frames, 0)
    }

    func testForeignLinkCannotQualifyByRedactingItsAddress() throws {
        var parser = try XCTUnwrap(ClickpadHelperStream(address: address, product: 0x0316, soleRemote: true))
        func split(_ seq: UInt16) -> Data {
            let frame = notification(seq)
            return row(Array(frame.prefix(27)), mac: zero) + row(Array(frame.dropFirst(27)), mac: zero, boundary: 1)
        }
        XCTAssertEqual(read(split(1) + split(2), &parser), [])
        XCTAssertEqual(parser.waitingForAudio, "Incomplete A3592 audio")
        XCTAssertEqual(read(row(notification(3), mac: other) + split(3) + split(4), &parser), [])
        XCTAssertEqual(read(split(5) + split(6), &parser), [])
        XCTAssertEqual(read(row(notification(7)), &parser), [7])
    }

    func testSecondRemoteRevokesFallbackForEntireHold() throws {
        for count in 0...4 {
            var parser = try XCTUnwrap(ClickpadHelperStream(address: address, product: 0x0316, soleRemote: true))
            for index in 0..<count {
                let sequence = UInt16(index)
                XCTAssertEqual(read(row(notification(sequence), mac: zero), &parser), index < 2 ? [] : [sequence])
            }
            let partial = row(notification(UInt16(count)), mac: zero)
            XCTAssertEqual(read(partial.prefix(80), &parser), [])
            parser.requireAddress()
            XCTAssertEqual(read(partial.dropFirst(80), &parser), [])
            for index: UInt16 in 5...9 {
                XCTAssertEqual(read(row(notification(index), mac: index.isMultiple(of: 2) ? zero : ""), &parser), [])
            }
            XCTAssertEqual(read(row(notification(10), mac: other), &parser), [])
            XCTAssertEqual(read(row(notification(11)), &parser), [11])
            XCTAssertEqual(read(row(notification(12), mac: zero), &parser), [])
        }
    }

    func testAddressCannotChangeBetweenFragmentsOrDisagreeWithACL() throws {
        var parser = try XCTUnwrap(ClickpadHelperStream(address: address, product: 0x0316, soleRemote: true))
        let frame = notification(1)
        let mismatched = String(decoding: row(frame), as: UTF8.self)
            .replacingOccurrences(of: "0x0042", with: "0x0043")
        XCTAssertEqual(read(Data(mismatched.utf8), &parser), [])
        for (first, last) in [(zero, address), (address, zero)] {
            let start = row(Array(frame.prefix(27)), mac: first)
            let tail = row(Array(frame.dropFirst(27)), mac: last, boundary: 1)
            XCTAssertEqual(read(start + tail, &parser), [])
        }
        XCTAssertEqual(read(row(frame), &parser), [1])
    }

    func testAddressAndAttributePinOnlyAfterCompleteValidAudio() throws {
        var parser = try XCTUnwrap(ClickpadHelperStream(address: address, product: 0x0316))
        let frame = notification(1)
        XCTAssertEqual(parser.waitingForAudio, "No PacketLogger output")
        XCTAssertEqual(read(row(frame, direction: "SEND"), &parser), [])
        for mac in [zero, "", other] { XCTAssertEqual(read(row(frame, mac: mac), &parser), []) }
        XCTAssertEqual(parser.waitingForAudio, "No A3592 match")
        var invalid = notification(1, attribute: 0x41)
        invalid[12] = 0
        XCTAssertEqual(read(row(invalid, link: 1), &parser), [])
        XCTAssertEqual(read(row(notification(1, attribute: 0)), &parser), [])
        XCTAssertEqual(parser.waitingForAudio, "Unsupported A3592 audio")
        XCTAssertEqual(read(row(frame, length: 27), &parser), [1])
        let next = notification(2)
        for mac in [zero, "", other] { XCTAssertEqual(read(row(next, mac: mac), &parser), []) }
        XCTAssertEqual(read(row(next, link: 1), &parser), [])
        XCTAssertEqual(read(row(notification(2, attribute: 0x023)), &parser), [])
        XCTAssertEqual(read(row(next), &parser), [2])
        XCTAssertEqual(parser.frames, 2)
    }

    func testUnpaddedVoiceHonorsBothDeclaredLengths() throws {
        var parser = try XCTUnwrap(ClickpadHelperStream(address: address, product: 0x0316))
        var frame = Array(notification(7, attribute: 0x36).prefix(15))
        frame[0] = 11
        frame[11] = 4
        XCTAssertEqual(read(row(frame), &parser), [])
        frame[11] = 3
        XCTAssertEqual(read(row(frame), &parser), [7])
    }

    func testLongEnvelopeAndRedactedAddressValidation() throws {
        var parser = try XCTUnwrap(ClickpadHelperStream(address: address, product: 0x0316, soleRemote: true))
        for mac in [other, "invalid", "02:12:34", "FF:FF:FF:FF:FF:FF", "02-AA-BB-CC-DD-0Z"] {
            for i: UInt16 in 0...3 { XCTAssertEqual(read(row(notification(i), mac: mac), &parser), []) }
        }
        var frame = notification(0) + [UInt8](repeating: 0, count: 109)
        frame[0] = 211
        XCTAssertEqual(read(row(frame), &parser), [0])
    }

    func testRedactedRowsNeedSingleRemoteAndConsecutiveMatchingVoice() throws {
        var parser = try XCTUnwrap(ClickpadHelperStream(address: address, product: 0x0316, soleRemote: true))
        func audio(_ seq: UInt16, _ link: UInt16 = 1, _ attr: UInt16 = 0x35) -> Data {
            row(notification(seq, attribute: attr), mac: zero, link: link)
        }
        XCTAssertEqual(read(audio(0) + audio(1) + audio(3) + audio(4, 2) + audio(5, 2, 0x36), &parser), [])
        XCTAssertEqual(read(audio(6) + audio(7) + audio(8) + audio(9), &parser), [8, 9])
        XCTAssertEqual(read(audio(10, 2) + audio(10, 1, 0x36) + row(notification(10, attribute: 0x35), mac: other, link: 1), &parser), [])
        XCTAssertEqual(read(audio(10) + audio(11) + audio(12), &parser), [])
        XCTAssertEqual(read(row(notification(13, attribute: 0x35), link: 1), &parser), [13])
    }

    func testFragmentationInterleavingAndStaleContinuations() throws {
        var parser = try XCTUnwrap(ClickpadHelperStream(address: address, product: 0x0316))
        let frame = notification(3)
        let start = row(Array(frame.prefix(27)), boundary: 0)
        let tail = row(Array(frame.dropFirst(27)), boundary: 1)
        XCTAssertEqual(read(tail, &parser), [])
        XCTAssertEqual(read(start + row([1], boundary: 1, length: 2) + tail, &parser), [])
        XCTAssertEqual(read(start + row([1]) + tail, &parser), [])
        XCTAssertEqual(read(start + row(frame, boundary: 1) + tail, &parser), [])
        XCTAssertEqual(read(start + Data(repeating: 32, count: 1025) + row(frame) + tail, &parser), [])
        let interleaved = row(frame, mac: other, link: 7) + row(frame, direction: "SEND")
        XCTAssertEqual(read(start.prefix(50), &parser), [])
        XCTAssertEqual(read(start.dropFirst(50) + interleaved + tail, &parser), [3])
        XCTAssertEqual(parser.frames, 1)
    }

    func testRejectsMalformedL2CAPAndInvalidACLLengthExceptions() throws {
        var parser = try XCTUnwrap(ClickpadHelperStream(address: address, product: 0x0316))
        let frame = notification(1)
        for index in [0, 1, 2, 3, 4, 11, 12] {
            var invalid = frame
            invalid[index] = 0xFF
            XCTAssertEqual(read(row(invalid, length: 27), &parser), [])
        }
        XCTAssertEqual(read(row(frame, length: 26), &parser), [])
        XCTAssertEqual(read(row(Array(frame.dropLast()), length: 27), &parser), [])
        XCTAssertEqual(read(row(frame, boundary: 1, length: 27), &parser), [])
        XCTAssertEqual(read(row(frame, boundary: 4), &parser), [])
        XCTAssertEqual(read(row(frame, link: 0xF00), &parser), [])
        XCTAssertEqual(read(row(frame), &parser), [1])
    }

    func testWrapRejectsReplayAndEndPermanentlyDiscardsPartials() throws {
        var parser = try XCTUnwrap(ClickpadHelperStream(address: address, product: 0x0316))
        for sequence: UInt16 in [65535, 0, 2] {
            let frame = row(notification(sequence))
            XCTAssertEqual(read(frame + frame, &parser), [sequence])
        }
        XCTAssertEqual(read(row(notification(65535)), &parser), [])
        let frame = notification(3)
        let tail = row(Array(frame.dropFirst(27)), boundary: 1)
        XCTAssertEqual(read(row(Array(frame.prefix(27))) + tail.prefix(20), &parser), [])
        parser.end()
        parser.end()
        XCTAssertEqual(read(tail.dropFirst(20) + row(frame), &parser), [])
        XCTAssertEqual(parser.frames, 3)
    }
}
