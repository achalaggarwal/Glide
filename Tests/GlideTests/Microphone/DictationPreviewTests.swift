import XCTest
@testable import Glide
#if GLIDE_TINYASR
import AVFAudio
#endif

final class DictationPreviewTests: XCTestCase {
    func testReplacementDraftsStaySeparateFromCommits() throws {
        let events = Data("""
        [
            {"type":"partial","open":[],"tail":[{"text":"May"}]},
            {"type":"partial","open":[{"text":"Maybe"}],"tail":[{"text":"!" ,"join":true}]},
            {"type":"eou","at":1.2,"p":0.9},
            {"type":"commit","words":[{"text":"Maybe."}]},
            {"type":"partial","open":[{"text":"Next"}],"tail":[{"text":"phrase"}]}
        ]
        """.utf8)
        var drafts: [String] = []
        let committed = try TinyASR.Transcript.committed(events) { drafts.append($0) }
        XCTAssertEqual(committed, "Maybe.")
        XCTAssertEqual(drafts, ["May", "Maybe!", "", "Next phrase"])
    }

    func testPauseLeavesDraftAloneAndEmptyPartialClearsIt() throws {
        var drafts: [String] = []
        for batch in [
            #"[{"type":"partial","open":[{"text":"Still..."}],"tail":[]}]"#,
            #"[{"type":"eou","at":1.2,"p":0.1}]"#,
            "[]",
            #"[{"type":"partial","open":[],"tail":[]}]"#
        ] {
            let committed = try TinyASR.Transcript.committed(Data(batch.utf8)) { drafts.append($0) }
            XCTAssertEqual(committed, "")
        }
        XCTAssertEqual(drafts, ["Still...", ""])
    }

    func testMalformedBatchPublishesNothing() {
        let events = Data("""
        [
            {"type":"partial","open":[{"text":"Ignore"}],"tail":[]},
            {"type":"partial","tail":[]}
        ]
        """.utf8)
        XCTAssertThrowsError(try TinyASR.Transcript.committed(events) { _ in XCTFail("Invalid batch") })
    }

    #if GLIDE_TINYASR
    @MainActor
    func testNativePreviewChangesOnMainThenClearsWithoutInsertingDrafts() throws {
        let assets = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".build/tinyasr")
        let model = TinyASR(directory: assets.appendingPathComponent("models"))
        let stream = try XCTUnwrap(DictationEngine.local(model: model).makeStream?(""))
        let audio = try AVAudioFile(forReading: assets.appendingPathComponent("test.wav"),
                                    commonFormat: .pcmFormatInt16, interleaved: false)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: 1600))
        let finished = expectation(description: "Native speech fixture flushed")
        var drafts: [String] = []
        var commits: [String] = []
        stream.preview = { text in
            XCTAssertTrue(Thread.isMainThread)
            XCTAssertNotEqual(drafts.last, text)
            drafts.append(text)
        }
        func receive(_ result: Result<String, Error>) {
            XCTAssertTrue(Thread.isMainThread)
            guard case .success(let text) = result else { return XCTFail("Speech fixture failed") }
            if !text.isEmpty { commits.append(text) }
        }
        while audio.framePosition < audio.length {
            try audio.read(into: buffer, frameCount: 1600)
            guard buffer.frameLength > 0 else { break }
            let channel = try XCTUnwrap(buffer.int16ChannelData)[0]
            let samples = Array(UnsafeBufferPointer(start: channel, count: Int(buffer.frameLength)))
            stream.submit(samples, final: false, completion: receive)
        }
        stream.submit([], final: true) { result in
            receive(result)
            XCTAssertEqual(drafts.last, "")
            finished.fulfill()
        }
        withExtendedLifetime(stream) { wait(for: [finished], timeout: 10) }
        XCTAssertTrue(drafts.contains { !$0.isEmpty })
        let text = commits.joined(separator: " ").lowercased()
        XCTAssertEqual(text.components(separatedBy: "quick brown fox").count, 2)
        XCTAssertEqual(text.components(separatedBy: "lazy dog").count, 2)
    }
    #endif
}
