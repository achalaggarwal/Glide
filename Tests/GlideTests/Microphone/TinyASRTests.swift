import AVFAudio
import AppKit
import Combine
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

    func testOnlyCommittedWordsAreDeliveredInEventOrder() throws {
        let events = Data("""
        [
            {"type":"partial","open":[{"text":"Uncertain"}],"tail":[]},
            {"type":"eou","at":2.5,"p":0.98},
            {"type":"commit","words":[{"text":"Hello"},{"text":"!","join":true}]},
            {"type":"partial","open":[],"tail":[{"text":"Draft"}]},
            {"type":"commit","words":[{"text":"Next."}]}
        ]
        """.utf8)
        XCTAssertEqual(try TinyASR.Transcript.committed(events), "Hello! Next.")
        XCTAssertEqual(try TinyASR.Transcript.committed(Data("[]".utf8)), "")
        XCTAssertThrowsError(try TinyASR.Transcript.committed(Data(#"[{"type":"commit"}]"#.utf8)))
    }

    func testMissingResourcesFailClosed() {
        let missing = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        XCTAssertThrowsError(try TinyASR(directory: nil).transcribe([1]))
        XCTAssertThrowsError(try TinyASR(directory: missing).transcribe([1]))
        XCTAssertThrowsError(try TinyASR(directory: missing).makeStream())
        #if !GLIDE_TINYASR
        XCTAssertFalse(TinyASR.available)
        #endif
    }

    #if GLIDE_TINYASR
    private let assets = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent(".build/tinyasr")

    func testPreloadedModelIsReusedForFirstStream() throws {
        let link = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: assets.appendingPathComponent("models"))
        let model = TinyASR(directory: link)
        model.preload()
        // Make a second load impossible, leaving the real fixtures untouched.
        try FileManager.default.removeItem(at: link)
        let stream = try model.makeStream()
        let text = try stream.push(speechFrames().flatMap { $0 }) + stream.finish()
        XCTAssertTrue(text.lowercased().contains("quick brown fox"), text)
    }

    func testNativeSilenceAndQuietNoiseProduceNoWords() throws {
        let recognizer = TinyASR(directory: assets.appendingPathComponent("models"))
        XCTAssertEqual(try recognizer.transcribe([]), "")
        XCTAssertEqual(try recognizer.transcribe(Array(repeating: 0, count: 32_000)), "")
        let noise: [Int16] = (0..<32_000).map { $0.isMultiple(of: 2) ? 1 : -1 }
        XCTAssertEqual(try recognizer.transcribe(noise), "")
        let stream = try recognizer.makeStream()
        XCTAssertEqual(try stream.push(Array(repeating: 0, count: 32_000)), "")
        XCTAssertEqual(try stream.finish(), "")
    }

    func testShortSpeechAgainstReleaseBoundaryAndSilence() throws {
        let model = TinyASR(directory: assets.appendingPathComponent("models"))
        let file = try AVAudioFile(forReading: assets.appendingPathComponent("short.wav"),
                                   commonFormat: .pcmFormatInt16, interleaved: false)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                                    frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        let samples = Array(UnsafeBufferPointer(start: try XCTUnwrap(buffer.int16ChannelData)[0],
                                                count: Int(buffer.frameLength)))
        let first = try XCTUnwrap(samples.firstIndex { abs(Int($0)) > 400 })
        let last = try XCTUnwrap(samples.lastIndex { abs(Int($0)) > 400 })
        let clip = Array(samples[max(0, first - 400)...last])
        for input in [clip, Array(repeating: Int16(0), count: 1_600) + clip] {
            let stream = try model.makeStream()
            let live = try stream.push(input) + stream.finish()
            for result in [live, try model.transcribe(input)] {
                let text = result.lowercased()
                XCTAssertEqual(text.components(separatedBy: "test").count, 2, result)
                XCTAssertTrue(text.contains("2") || text.contains("two"), result)
            }
        }
        let silence = try model.makeStream()
        XCTAssertEqual(try silence.push(Array(repeating: 0, count: 12_800)), "")
        XCTAssertEqual(try silence.finish(), "")
    }

    private func speechFrames() throws -> [[Int16]] {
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
        return frames
    }

    func testNativeStreamCommitsDuringPauseThenFlushesOnlyNewSpeech() throws {
        let frames = try speechFrames()
        let stream = try TinyASR(directory: assets.appendingPathComponent("models")).makeStream()
        var phrases: [String] = []
        func receive(_ phrase: String) {
            if !phrase.isEmpty { phrases.append(phrase.lowercased()) }
        }
        func checkOneUtterance() {
            let text = phrases.joined(separator: " ")
            XCTAssertEqual(text.components(separatedBy: "quick brown fox").count, 2, text)
            XCTAssertEqual(text.components(separatedBy: "lazy dog").count, 2, text)
        }

        for frame in frames { receive(try stream.push(frame)) }
        let silence = [Int16](repeating: 0, count: 320)
        for _ in 0..<200 { receive(try stream.push(silence)) }
        checkOneUtterance() // The button is still down.
        phrases.removeAll()
        for frame in frames { receive(try stream.push(frame)) }
        receive(try stream.finish())
        checkOneUtterance()
        XCTAssertThrowsError(try stream.finish())
        XCTAssertThrowsError(try stream.push(silence))
    }

    @MainActor
    func testNativeHoldPreviewsDuringPauseAndDeliversTwoPhrasesInOnePaste() throws {
        let frames = try speechFrames()
        let local = DictationEngine.local(model: TinyASR(directory: assets.appendingPathComponent("models")))
        let live = expectation(description: "First phrase visible while listening")
        let final = expectation(description: "Both phrases delivered after release")
        let editor = NSTextView(frame: .zero)
        var writes: [String] = []
        let field = DictationTarget(isCurrent: { true }, insert: { text in
            editor.setAccessibilitySelectedText(text)
            writes.append(text)
            final.fulfill()
            return true
        })
        let engine = DictationEngine(available: { true }, capture: { field }, preload: local.preload,
                                     makeStream: local.makeStream, transcribe: local.transcribe)
        let hold = DictationHold()
        let mic = SiriMicrophone(recognizer: engine) { _ in hold }
        let preview = mic.$liveTranscript.first { $0.lowercased().contains("lazy dog") }.sink { _ in live.fulfill() }
        defer { preview.cancel() }
        var history: [String] = []
        mic.onTranscription = { history.append($0) }
        let product = RemoteModel.a2540.rawValue
        mic.remoteChanged(RemoteIdentity(product: product, identifier: "fixture"))
        mic.preloadDictation()
        mic.edge(down: true, destination: .dictation, product: product)
        hold.emit(.requested)
        for frame in frames { hold.emit(.dictationFrame(frame, level: 0.5)) }
        let silence = [Int16](repeating: 0, count: 320)
        for _ in 0..<200 { hold.emit(.dictationFrame(silence, level: 0)) }
        wait(for: [live], timeout: 10)
        XCTAssertTrue(mic.isDictating)
        XCTAssertEqual(hold.stops, 0)
        XCTAssertTrue(writes.isEmpty)
        XCTAssertTrue(history.isEmpty)

        for frame in frames { hold.emit(.dictationFrame(frame, level: 0.5)) }
        mic.edge(down: false, destination: .dictation, product: product)
        XCTAssertTrue(mic.isDictating)
        XCTAssertFalse(mic.liveTranscript.isEmpty)
        XCTAssertEqual(hold.stops, 1)
        XCTAssertTrue(writes.isEmpty)
        hold.emit(.cleanup(true))
        wait(for: [final], timeout: 10)
        XCTAssertEqual(mic.status, .idle)
        XCTAssertFalse(mic.isDictating)
        XCTAssertEqual(writes, [editor.string])
        XCTAssertEqual(history, writes)
        let text = editor.string.lowercased()
        XCTAssertEqual(text.components(separatedBy: "quick brown fox").count, 3)
        XCTAssertEqual(text.components(separatedBy: "lazy dog").count, 3)
    }

    @MainActor
    func testNativeEnglishFromRemoteCodecThroughReleaseToField() throws {
        let frames = try speechFrames()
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
