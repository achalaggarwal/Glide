import XCTest
@testable import Glide
#if GLIDE_TINYASR
import AVFAudio
#endif

final class TinyASRKeywordTests: XCTestCase {
    func testSeparateNamesRemainSeparateAndPreserveCasing() {
        XCTAssertEqual(TinyASR.keywordContext(" ,\n\t; "), "")
        XCTAssertEqual(TinyASR.keywordContext(" TinyASR, Ada Lovelace\r\nCafé\0SwiftUI; "),
                       "TinyASR / Ada Lovelace / Café / SwiftUI")
    }

    #if GLIDE_TINYASR
    func testKeywordsInShortStreamingAndFileDictation() throws {
        let assets = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent(".build/tinyasr")
        let model = TinyASR(directory: assets.appendingPathComponent("models"))
        let keywords = "TinyASR\nAda Lovelace\nTest Two"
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
        let stream = try model.makeStream(keywords: keywords)
        let live = try [stream.push(clip), stream.finish()].joined(separator: " ")
        for words in [live, try model.transcribe(clip, keywords: keywords)] {
            let text = words.lowercased()
            XCTAssertEqual(text.components(separatedBy: "test").count, 2)
            XCTAssertTrue(text.contains("two") || text.contains("2"))
            XCTAssertFalse(text.contains("lovelace"))
        }
        let silence = try model.makeStream(keywords: keywords)
        XCTAssertEqual(try silence.push(Array(repeating: 0, count: 12_800)), "")
        XCTAssertEqual(try silence.finish(), "")
    }
    #endif
}
