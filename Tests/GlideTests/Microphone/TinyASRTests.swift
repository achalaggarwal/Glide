import AVFAudio
import AppKit
import GlideCore
import XCTest
@testable import Glide

final class TinyASRTests: XCTestCase {
    func testAssemblesFinalWordsAcrossChunks() throws {
        var transcript = TinyASR.Transcript()
        try transcript.append(Data(#"[{"text":"Hello,","start":0.1,"end":0.4},{"text":"world"}]"#.utf8))
        try transcript.append(Data("[]".utf8))
        try transcript.append(Data(#"[{"text":"!","join":true},{"text":"Café."}]"#.utf8))
        XCTAssertEqual(transcript.text, "Hello, world! Café.")
    }

    func testRejectsMalformedWordsInsteadOfReturningPartialText() {
        var transcript = TinyASR.Transcript()
        XCTAssertThrowsError(try transcript.append(Data(#"[{"text":"Hello"},{"start":0.4}]"#.utf8)))
        XCTAssertTrue(transcript.text.isEmpty)
    }

    func testMissingResourcesFailClosed() {
        let missing = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        XCTAssertThrowsError(try TinyASR(directory: nil).transcribe([1]))
        XCTAssertThrowsError(try TinyASR(directory: missing).transcribe([1]))
        #if !GLIDE_TINYASR
        XCTAssertFalse(TinyASR.available)
        #endif
    }

    #if GLIDE_TINYASR
    private let assets = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent(".build/tinyasr")

    func testNativeSilenceAndQuietNoiseProduceNoWords() throws {
        let recognizer = TinyASR(directory: assets.appendingPathComponent("models"))
        XCTAssertEqual(try recognizer.transcribe([]), "")
        XCTAssertEqual(try recognizer.transcribe(Array(repeating: 0, count: 32_000)), "")
        let noise: [Int16] = (0..<32_000).map { $0.isMultiple(of: 2) ? 1 : -1 }
        XCTAssertEqual(try recognizer.transcribe(noise), "")
    }

    @MainActor
    func testNativeEnglishFromRemoteCodecThroughReleaseToField() throws {
        let file = try AVAudioFile(forReading: assets.appendingPathComponent("test.wav"),
                                   commonFormat: .pcmFormatInt16, interleaved: false)
        XCTAssertEqual(file.processingFormat.sampleRate, 16_000)
        XCTAssertEqual(file.processingFormat.channelCount, 1)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 320))
        var frames: [[Int16]] = []
        while file.framePosition < file.length {
            try file.read(into: buffer, frameCount: 320)
            guard buffer.frameLength == 320 else { break }
            frames.append(Array(UnsafeBufferPointer(start: try XCTUnwrap(buffer.int16ChannelData)[0], count: 320)))
        }
        XCTAssertGreaterThan(frames.count, 50)
        let model = TinyASR(directory: assets.appendingPathComponent("models"))
        let inserted = expectation(description: "One transcript delivered on the main queue")
        // Use a real AppKit editor without a window or cross-process access.
        let editor = NSTextView(frame: .zero)
        editor.string = "Before [selection] after"
        editor.setSelectedRange(NSRange(location: 7, length: 11))
        let field = DictationTarget(isCurrent: { true }, insert: {
            editor.setAccessibilitySelectedText($0)
            inserted.fulfill()
            return true
        })
        let engine = DictationEngine(available: { true }, capture: { field },
                                     transcribe: DictationEngine.local(model: model).transcribe)
        let hold = DictationHold()
        let mic = SiriMicrophone(recognizer: engine) { _ in hold }
        let product = RemoteModel.a1513.rawValue
        mic.remoteChanged(RemoteIdentity(product: product, identifier: "fixture"))
        mic.edge(down: true, destination: .dictation, product: product)
        let stream = try XCTUnwrap(RemoteVoiceStream(.dictation) {
            XCTFail("Unexpected virtual input")
            return nil
        })
        for packet in try speexPackets(frames) {
            hold.emit(try XCTUnwrap(stream.process(packet)))
        }
        XCTAssertEqual(editor.string, "Before [selection] after")
        hold.emit(.released)
        hold.emit(.cleanup(true))
        wait(for: [inserted], timeout: 10)
        XCTAssertTrue(editor.string.hasPrefix("Before "))
        XCTAssertTrue(editor.string.hasSuffix(" after"))
        XCTAssertFalse(editor.string.contains("[selection]"))
        let text = editor.string.lowercased()
        XCTAssertTrue(text.contains("quick brown fox"), text)
        XCTAssertTrue(text.contains("lazy dog"), text)
        XCTAssertEqual(try model.transcribe(Array(repeating: 1, count: 16_000)), "")
    }
    #endif
}
