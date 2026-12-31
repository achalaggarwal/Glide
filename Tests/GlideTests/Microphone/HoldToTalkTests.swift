import Combine
import XCTest
import GlideCore
@testable import Glide

private final class PhraseStream: DictationStreaming {
    var preview: ((String) -> Void)?
    var packets: [[Int16]] = []
    var finishes: [Bool] = []
    var callbacks: [(Result<String, Error>) -> Void] = []

    func submit(_ samples: [Int16], final: Bool, completion: @escaping (Result<String, Error>) -> Void) {
        packets.append(samples)
        finishes.append(final)
        callbacks.append(completion)
    }
}

final class HoldToTalkTests: XCTestCase {
    private let hold = DictationHold()
    private let phrases = PhraseStream()
    private let packet = [Int16](repeating: 7, count: 1_600)
    private let model = RemoteModel.a2540
    private var text: [String] = []
    private var history: [String] = []
    private var contexts: [String] = []

    private func makeMic(_ remote: RemoteModel = .a2540) -> SiriMicrophone {
        let target = DictationTarget(isCurrent: { true }) {
            self.text.append($0)
            return true
        }
        let engine = DictationEngine(available: { true }, capture: { target }, makeStream: {
            self.contexts.append($0)
            return self.phrases
        }) { _, _, _ in XCTFail("A streaming hold never falls back to a second recognition pass") }
        let mic = SiriMicrophone(recognizer: engine) { _ in self.hold }
        mic.onTranscription = { self.history.append($0) }
        mic.remoteChanged(RemoteIdentity(product: remote.rawValue, identifier: "fixture"))
        return mic
    }

    private func edge(_ mic: SiriMicrophone, _ down: Bool, _ route: MicrophoneDestination = .dictation) {
        mic.edge(down: down, destination: route, product: model.rawValue)
    }

    func testImmediateReleaseStopsEveryRouteOnEveryRemote() {
        for remote in RemoteModel.allCases {
            for route in [MicrophoneDestination.meter, .virtualInput, .dictation] {
                let mic = makeMic(remote)
                let stops = hold.stops
                mic.edge(down: true, destination: route, product: remote.rawValue)
                XCTAssertEqual(mic.isDictating, route == .dictation)
                mic.edge(down: false, destination: route, product: remote.rawValue)
                hold.emit(.requested)
                hold.emit(.level(0.8))
                hold.emit(.released)
                hold.emit(.cleanup(true))
                XCTAssertEqual(hold.stops, stops + 1)
                XCTAssertFalse(mic.isDictating)
                XCTAssertEqual(mic.level, 0)
                XCTAssertEqual(mic.status, route == .dictation ? .failed("No audio received") : .idle)
            }
        }
        XCTAssertTrue(phrases.packets.isEmpty)
        XCTAssertTrue(text.isEmpty)
        XCTAssertTrue(history.isEmpty)
    }

    func testReleasedVirtualInputCannotReopenWhenCleanupArrives() {
        let mic = makeMic()
        mic.setReloadOnHold(true)
        edge(mic, true, .virtualInput)
        hold.emit(.level(0.9))
        edge(mic, false, .virtualInput)
        XCTAssertEqual(mic.level, 0)
        edge(mic, true, .virtualInput)
        edge(mic, false, .virtualInput)
        hold.emit(.cleanup(true))
        hold.emit(.level(1))
        XCTAssertEqual(hold.starts, [.virtualInput])
        XCTAssertEqual(mic.level, 0)
        XCTAssertEqual(mic.status, .idle)
        XCTAssertFalse(mic.isDictating)
    }

    func testStatusAndPreviewRemainContinuousThroughFinalizationAndCleanup() {
        let mic = makeMic()
        var active: [Bool] = []
        var statuses: [SiriMicrophone.Status] = []
        var previews: [String] = []
        let observations = [
            mic.$isDictating.sink { active.append($0) },
            mic.$status.sink { statuses.append($0) },
            mic.$liveTranscript.sink { previews.append($0) }
        ]
        defer { observations.forEach { $0.cancel() } }

        edge(mic, true)
        XCTAssertTrue(mic.isDictating)
        hold.emit(.dictationFrame(packet, level: 0.5))
        phrases.preview?("First")
        phrases.preview?("")
        XCTAssertEqual(mic.liveTranscript, "First")
        phrases.callbacks[0](.success("First."))
        phrases.preview?("Next")
        XCTAssertEqual(mic.liveTranscript, "First. Next")
        XCTAssertTrue(text.isEmpty)
        XCTAssertTrue(history.isEmpty)
        edge(mic, false)
        XCTAssertTrue(mic.isDictating)
        XCTAssertEqual(mic.level, 0)
        XCTAssertEqual(mic.liveTranscript, "First. Next")
        phrases.preview?("")
        XCTAssertEqual(mic.liveTranscript, "First. Next")
        phrases.callbacks[1](.success("Next."))
        phrases.preview?("Stale")
        phrases.callbacks[1](.success("Duplicate"))
        XCTAssertTrue(mic.isDictating)
        XCTAssertEqual(mic.liveTranscript, "First. Next.")
        XCTAssertTrue(text.isEmpty)
        XCTAssertTrue(history.isEmpty)
        hold.emit(.cleanup(true))
        XCTAssertEqual(active, [false, true, false])
        XCTAssertEqual(statuses, [.idle, .starting, .live, .transcribing, .idle])
        XCTAssertEqual(previews, ["", "First", "First.", "First. Next", "First. Next.", ""])
        XCTAssertEqual(text, ["First. Next."])
        XCTAssertEqual(history, text)
    }

    func testShortHoldFlushesSmallPacketAndAwaitsFinalWordsAfterCleanup() {
        let mic = makeMic()
        edge(mic, true)
        hold.emit(.dictationFrame([1, 2], level: 0.2))
        XCTAssertTrue(phrases.packets.isEmpty)
        edge(mic, false)
        hold.emit(.cleanup(true))
        XCTAssertEqual(phrases.packets, [[1, 2]])
        XCTAssertEqual(phrases.finishes, [true])
        XCTAssertTrue(mic.isDictating)
        XCTAssertTrue(text.isEmpty)
        phrases.callbacks[0](.success("Short."))
        XCTAssertEqual(text, ["Short."])
        XCTAssertEqual(history, text)
        XCTAssertFalse(mic.isDictating)
    }

    func testApplicationChangePermanentlyDetachesPasteButPreservesHistory() {
        let mic = makeMic()
        edge(mic, true)
        hold.emit(.dictationFrame(packet, level: 0.5))
        phrases.callbacks[0](.success("First."))
        mic.cancelDictation()
        XCTAssertTrue(text.isEmpty)
        edge(mic, false)
        phrases.callbacks[1](.success("Last."))
        hold.emit(.cleanup(true))
        XCTAssertEqual(history, ["First. Last."])
        XCTAssertTrue(text.isEmpty)
        XCTAssertFalse(mic.isDictating)
        XCTAssertEqual(mic.status, .failed("Paste unavailable"))
    }

    func testFormattingAndKeywordsAreFrozenForTheEntireHold() {
        let mic = makeMic()
        mic.updateDictationSettings(.init(capitalization: .uppercase, punctuation: .none, trailingSpace: true,
                                         keywords: "Glide, GLIDE, SwiftUI"))
        edge(mic, true)
        mic.updateDictationSettings(.init())
        hold.emit(.dictationFrame(packet, level: 0.1))
        phrases.preview?("Hello!")
        XCTAssertEqual(mic.liveTranscript, "HELLO")
        phrases.preview?("")
        phrases.callbacks[0](.success("Hello."))
        edge(mic, false)
        phrases.callbacks[1](.success("World."))
        hold.emit(.cleanup(true))
        XCTAssertEqual(contexts, ["Glide\nSwiftUI"])
        XCTAssertEqual(text, ["HELLO WORLD "])
        XCTAssertEqual(history, ["HELLO WORLD"])
    }

    func testOnlyTheFinalPeriodOfTheEntireHoldIsRemoved() {
        let mic = makeMic()
        mic.updateDictationSettings(.init(punctuation: .noFinalPeriod))
        edge(mic, true)
        hold.emit(.dictationFrame(packet, level: 0.1))
        phrases.callbacks[0](.success("First."))
        phrases.preview?("Second.")
        XCTAssertEqual(mic.liveTranscript, "First. Second")
        edge(mic, false)
        phrases.callbacks[1](.success("Second."))
        hold.emit(.cleanup(true))
        XCTAssertEqual(text, ["First. Second"])
        XCTAssertEqual(history, text)
    }

    func testMultipleCommitsIncludingLateOnesArePastedTogetherExactlyOnce() {
        let mic = makeMic()
        edge(mic, true)
        hold.emit(.dictationFrame([1], level: 0.4))
        hold.emit(.dictationFrame(packet, level: 0.1))
        XCTAssertEqual(phrases.packets, [[1] + packet])
        phrases.callbacks[0](.success("First."))
        XCTAssertTrue(text.isEmpty)
        hold.emit(.dictationFrame(packet, level: 0.3))
        hold.emit(.dictationFrame([4], level: 0.4))
        hold.emit(.released)
        edge(mic, false)
        XCTAssertEqual(phrases.finishes, [false, false, true])
        XCTAssertEqual(phrases.packets.last, [4])
        phrases.callbacks[1](.success("Second."))
        phrases.callbacks[2](.success("Third."))
        XCTAssertTrue(text.isEmpty)
        XCTAssertTrue(history.isEmpty)
        hold.emit(.cleanup(true))
        hold.emit(.cleanup(true))
        phrases.callbacks[2](.success("Stale"))
        XCTAssertEqual(text, ["First. Second. Third."])
        XCTAssertEqual(history, text)
        XCTAssertEqual(mic.status, .idle)
    }

    func testFinalSilenceDoesNotDiscardCommittedWordsOrPasteADraft() {
        let mic = makeMic()
        edge(mic, true)
        hold.emit(.dictationFrame(packet, level: 0.5))
        phrases.callbacks[0](.success("Finished."))
        phrases.preview?("Uncertain")
        edge(mic, false)
        phrases.callbacks[1](.success(""))
        hold.emit(.cleanup(true))
        XCTAssertEqual(text, ["Finished."])
        XCTAssertEqual(history, text)
    }

    func testOnlyADraftDoesNotCountAsSpeech() {
        let mic = makeMic()
        edge(mic, true)
        hold.emit(.dictationFrame(packet, level: 0.5))
        phrases.preview?("Speculative")
        edge(mic, false)
        phrases.callbacks[1](.success(""))
        hold.emit(.cleanup(true))
        XCTAssertEqual(mic.status, .failed("No speech detected"))
        XCTAssertFalse(mic.isDictating)
        XCTAssertTrue(mic.liveTranscript.isEmpty)
        XCTAssertTrue(text.isEmpty)
        XCTAssertTrue(history.isEmpty)
    }

    func testCancellationOrFailureDropsQueuedSpeechAndHidesDictation() {
        for reason in ["pause", "disconnect", "stream", "cleanup", "timeout", "recognizer", "final"] {
            let mic = makeMic()
            edge(mic, true)
            hold.emit(.dictationFrame(packet, level: 0.1))
            let queued = phrases.callbacks.last
            phrases.preview?("Draft")
            switch reason {
            case "pause": mic.stop()
            case "disconnect": mic.remoteChanged(nil)
            case "stream": hold.emit(.failed("Stream stopped"))
            case "cleanup", "timeout":
                edge(mic, false)
                phrases.callbacks.last?(.success("Final."))
                hold.emit(.cleanup(reason == "cleanup" ? false : nil))
            case "final":
                edge(mic, false)
                phrases.callbacks.last?(.failure(CocoaError(.fileReadCorruptFile)))
            default: queued?(.failure(CocoaError(.fileReadCorruptFile)))
            }
            queued?(.success("Stale."))
            phrases.preview?("Stale")
            hold.emit(.cleanup(true))
            XCTAssertFalse(mic.isDictating, reason)
            XCTAssertTrue(mic.liveTranscript.isEmpty, reason)
            XCTAssertTrue(text.isEmpty, reason)
            XCTAssertTrue(history.isEmpty, reason)
        }
    }

    func testPreviousCallbacksCannotContaminateANewHold() {
        let mic = makeMic()
        edge(mic, true)
        hold.emit(.dictationFrame(packet, level: 0.6))
        let stale = phrases.callbacks[0]
        let oldPreview = phrases.preview
        mic.stop()
        hold.emit(.cleanup(true))
        edge(mic, true)
        hold.emit(.dictationFrame([1], level: 0.1))
        stale(.success("Stale."))
        oldPreview?("Also stale.")
        XCTAssertTrue(mic.liveTranscript.isEmpty)
        edge(mic, false)
        hold.emit(.cleanup(true))
        phrases.callbacks[1](.success("Current."))
        XCTAssertEqual(text, ["Current."])
        XCTAssertEqual(history, text)
    }
}
