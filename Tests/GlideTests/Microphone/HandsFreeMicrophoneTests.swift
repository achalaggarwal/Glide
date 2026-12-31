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

final class HandsFreeMicrophoneTests: XCTestCase {
    private let hold = DictationHold()
    private let phrases = PhraseStream()
    private var now: TimeInterval = 10
    private var focused = true
    private var text: [String] = []
    private var batch: [[Int16]] = []
    private let model = RemoteModel.a2540

    private func makeMic(_ remote: RemoteModel = .a2540) -> SiriMicrophone {
        let target = DictationTarget(isCurrent: { self.focused }, insert: {
            self.text.append($0)
            return true
        })
        let engine = DictationEngine(available: { true }, capture: { target }, makeStream: { _ in self.phrases }) {
            samples, _, complete in
            self.batch.append(samples)
            complete(.success("Held."))
        }
        let mic = SiriMicrophone(recognizer: engine, uptime: { self.now }) { _ in self.hold }
        mic.remoteChanged(RemoteIdentity(product: remote.rawValue, identifier: "fixture"))
        return mic
    }

    private func edge(_ mic: SiriMicrophone, _ down: Bool, _ route: MicrophoneDestination = .dictation) {
        mic.edge(down: down, destination: route, product: model.rawValue, tapThreshold: 0.4)
    }

    private func tap(_ mic: SiriMicrophone, _ route: MicrophoneDestination = .dictation) {
        edge(mic, true, route)
        now += 0.15
        edge(mic, false, route)
    }

    func testSecondPressStopsVirtualMicDuringStartupAndCannotReopenOnUp() {
        let mic = makeMic()
        tap(mic, .virtualInput)
        XCTAssertTrue(mic.handsFree)
        XCTAssertEqual(mic.status, .starting)
        XCTAssertEqual(hold.stops, 0)
        edge(mic, true, .virtualInput)
        XCTAssertFalse(mic.handsFree)
        XCTAssertEqual(hold.stops, 1)
        hold.emit(.requested)
        hold.emit(.level(0.9))
        hold.emit(.cleanup(true))
        edge(mic, false, .virtualInput)
        XCTAssertEqual(hold.starts, [.virtualInput])
        XCTAssertEqual(mic.status, .idle)
        XCTAssertEqual(mic.level, 0)
    }

    func testVirtualMicKeepsReceivingAfterUpAndStopsAtOriginalDeadline() {
        let mic = makeMic()
        tap(mic, .virtualInput)
        hold.emit(.level(0.9))
        XCTAssertEqual(mic.status, .live)
        XCTAssertEqual(mic.level, 0.9)
        now = 64.9
        mic.checkHandsFree()
        XCTAssertTrue(mic.handsFree)
        now = 65
        mic.checkHandsFree()
        XCTAssertFalse(mic.handsFree)
        XCTAssertEqual(hold.stops, 1)
        XCTAssertEqual(mic.level, 0)
        hold.emit(.cleanup(true))
        XCTAssertEqual(hold.starts, [.virtualInput])
        XCTAssertFalse(hold.reload)
    }

    func testLongPressStillUsesOneShotDictation() {
        let mic = makeMic()
        edge(mic, true)
        hold.emit(.dictationFrame([1, 2], level: 0.2))
        now += 0.5
        edge(mic, false)
        XCTAssertFalse(mic.handsFree)
        XCTAssertTrue(phrases.packets.isEmpty)
        XCTAssertEqual(batch, [[1, 2]])
        XCTAssertTrue(text.isEmpty)
        hold.emit(.cleanup(true))
        XCTAssertEqual(text, ["Held."])
    }

    func testVisibleHoldPreviewsPausesButPastesOnlyAtRelease() {
        let mic = makeMic()
        mic.previewEnabled = true
        var history: [String] = []
        mic.onTranscription = { history.append($0) }
        edge(mic, true)
        now += 1
        let packet = Array(repeating: Int16(7), count: 1600)
        hold.emit(.dictationFrame(packet, level: 0.5))
        phrases.preview?("Uncertain")
        phrases.preview?("Hello")
        XCTAssertEqual(mic.liveTranscript, "Hello")
        phrases.preview?("")
        phrases.callbacks[0](.success("Hello."))
        phrases.preview?("A draft")
        XCTAssertEqual(mic.liveTranscript, "Hello. A draft")
        XCTAssertTrue(text.isEmpty)
        XCTAssertTrue(history.isEmpty)
        edge(mic, false)
        phrases.callbacks[1](.success("All done."))
        XCTAssertTrue(text.isEmpty)
        hold.emit(.cleanup(true))
        XCTAssertEqual(text, ["Hello. All done."])
        XCTAssertEqual(history, text)
        phrases.preview?("Stale")
        XCTAssertEqual(mic.liveTranscript, "")
        XCTAssertTrue(batch.isEmpty)
    }

    func testAppSwitchStopsLivePasteAndSavesRecognizedWords() {
        let mic = makeMic()
        var history: [String] = []
        mic.onTranscription = { history.append($0) }
        tap(mic)
        hold.emit(.dictationFrame(Array(repeating: 1, count: 1600), level: 0.5))
        phrases.callbacks[0](.success("First."))
        mic.cancelDictation()
        XCTAssertFalse(mic.handsFree)
        phrases.callbacks[1](.success("Last."))
        hold.emit(.cleanup(true))
        XCTAssertEqual(history, ["First. Last."])
        XCTAssertEqual(text, ["First."])
    }

    func testStyleMatchesPreviewHistoryAndPastesWithOneSeparator() {
        let mic = makeMic()
        mic.updateDictationSettings(.init(capitalization: .uppercase, punctuation: .none, trailingSpace: true))
        var history: [String] = []
        mic.onTranscription = { history.append($0) }
        tap(mic)
        hold.emit(.dictationFrame(Array(repeating: 3, count: 1600), level: 0.1))
        phrases.preview?("Hello!")
        XCTAssertEqual(mic.liveTranscript, "HELLO")
        phrases.preview?("")
        phrases.callbacks[0](.success("Hello."))
        mic.stopHandsFree()
        phrases.callbacks[1](.success("World."))
        hold.emit(.cleanup(true))
        XCTAssertEqual(text, ["HELLO ", "WORLD "])
        XCTAssertEqual(history, ["HELLO WORLD"])
    }

    func testLongShortcutDelayCannotTurnAOneSecondHoldIntoAToggle() {
        let mic = makeMic()
        mic.edge(down: true, destination: .virtualInput, product: model.rawValue, tapThreshold: 1.5)
        now += 1
        mic.edge(down: false, destination: .virtualInput, product: model.rawValue, tapThreshold: 1.5)
        XCTAssertFalse(mic.handsFree)
        XCTAssertEqual(hold.stops, 1)
    }

    func testDeadlineFlushesTheLastPhraseOnlyAfterCleanup() {
        let mic = makeMic()
        tap(mic)
        hold.emit(.dictationFrame([1, 2], level: 0.5))
        now = 65
        mic.checkHandsFree()
        XCTAssertFalse(mic.handsFree)
        XCTAssertEqual(phrases.finishes, [true])
        phrases.callbacks.first?(.success("Last words."))
        XCTAssertTrue(text.isEmpty)
        hold.emit(.cleanup(true))
        XCTAssertEqual(text, ["Last words."])
        XCTAssertEqual(mic.status, .idle)
    }

    func testFinalPhrasesWaitForCleanupAndNeverRepeatLiveText() {
        let mic = makeMic()
        var history: [String] = []
        mic.onTranscription = { history.append($0) }
        edge(mic, true)
        hold.emit(.dictationFrame([1], level: 0.4))
        edge(mic, false)
        let chunk = [Int16](repeating: 3, count: 1_600)
        hold.emit(.dictationFrame(chunk, level: 0.1))
        XCTAssertEqual(phrases.packets, [[1] + chunk])
        phrases.callbacks[0](.success("First."))
        XCTAssertEqual(text, ["First."])
        hold.emit(.dictationFrame(chunk, level: 0.3))
        hold.emit(.dictationFrame([4], level: 0.4))
        mic.stopHandsFree()
        XCTAssertEqual(phrases.finishes, [false, false, true])
        XCTAssertEqual(phrases.packets.last, [4])
        phrases.callbacks[1](.success("Second."))
        phrases.callbacks[2](.success("Third."))
        XCTAssertEqual(text, ["First."])
        XCTAssertTrue(history.isEmpty)
        hold.emit(.cleanup(true))
        XCTAssertEqual(text, ["First.", " Second. Third."])
        XCTAssertEqual(history, ["First. Second. Third."])
        XCTAssertEqual(mic.status, .idle)
    }

    func testCancelOrFocusChangeDropsQueuedSpeech() {
        for reason in ["pause", "disconnect", "focus", "stream", "cleanup", "recognizer"] {
            let mic = makeMic()
            tap(mic)
            hold.emit(.dictationFrame(Array(repeating: 7, count: 1_600), level: 0.1))
            let queued = phrases.callbacks.last
            switch reason {
            case "pause": mic.stop()
            case "disconnect": mic.remoteChanged(nil)
            case "focus": focused = false; mic.checkHandsFree()
            case "stream": hold.emit(.failed("Stream stopped"))
            case "cleanup": mic.stopHandsFree(); hold.emit(.cleanup(false))
            default: queued?(.failure(CocoaError(.fileReadCorruptFile)))
            }
            XCTAssertFalse(mic.handsFree)
            focused = true
            queued?(.success("Stale."))
            hold.emit(.cleanup(true))
            XCTAssertTrue(text.isEmpty, reason)
        }
    }

    func testNoAutomaticRearmWhenAnotherTapOccursDuringCleanup() {
        let mic = makeMic()
        mic.setReloadOnHold(true)
        tap(mic, .virtualInput)
        mic.stopHandsFree()
        edge(mic, true, .virtualInput)
        hold.emit(.cleanup(true))
        edge(mic, false, .virtualInput)
        XCTAssertEqual(hold.starts, [.virtualInput])
        XCTAssertFalse(mic.handsFree)
    }

    func testMeterFirstGenerationAndDefaultModeNeverLatch() {
        for remote in RemoteModel.allCases {
            for destination in [MicrophoneDestination.meter, .virtualInput] {
                let mic = makeMic(remote)
                for down in [true, false] {
                    mic.edge(down: down, destination: destination, product: remote.rawValue,
                             tapThreshold: destination == .meter || !remote.hasClickpad ? 0.4 : nil)
                }
                XCTAssertFalse(mic.handsFree)
                XCTAssertEqual(mic.status, .idle)
            }
        }
        XCTAssertFalse(RemoteMode.normal.sendsMapping(for: .siri, remote: model, handsFree: true))
        XCTAssertTrue(RemoteMode.normal.sendsMapping(for: .menu, remote: model, handsFree: true))
        XCTAssertTrue(RemoteMode.normal.sendsMapping(for: .siri, remote: model))
    }
}
