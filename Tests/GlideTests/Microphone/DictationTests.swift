import XCTest
import GlideCore
@testable import Glide

final class DictationHold: MicrophoneHold {
    private(set) var starts: [MicrophoneDestination] = []
    private(set) var stops = 0
    private(set) var reload = false
    var emit: (MicrophoneEvent) -> Void = { _ in }

    func start(_ destination: MicrophoneDestination, reloadBluetooth: Bool,
               event: @escaping (MicrophoneEvent) -> Void) {
        starts.append(destination)
        reload = reloadBluetooth
        emit = event
    }

    func stop() { stops += 1 }
}

final class DictationTests: XCTestCase {
    private let device = RemoteIdentity(product: RemoteModel.a2540.rawValue, identifier: "fixture")
    private let hold = DictationHold()
    private var focused = true
    private var available = true
    private var recognized: [[Int16]] = []
    private var complete: ((Result<String, Error>) -> Void)?
    private var inserted: [String] = []

    private func microphone() -> SiriMicrophone {
        let target = DictationTarget(isCurrent: { self.focused }, insert: {
            self.inserted.append($0)
            return true
        })
        let engine = DictationEngine(available: { self.available }, capture: { self.focused ? target : nil }) {
            samples, _, complete in
            self.recognized.append(samples)
            self.complete = complete
        }
        let mic = SiriMicrophone(recognizer: engine) { _ in self.hold }
        mic.remoteChanged(device)
        return mic
    }

    private func start(_ mic: SiriMicrophone) {
        mic.edge(down: true, destination: .dictation, product: device.product)
        hold.emit(.requested)
        hold.emit(.dictationFrame([1, -1], level: 0.2))
        hold.emit(.dictationFrame([3, 4], level: 0.8))
    }

    func testPreloadOnlyWarmsAvailableRecognizerWithoutStartingAHold() {
        var preloads = 0
        let engine = DictationEngine(available: { self.available }, capture: {
            XCTFail("Preload must not access the focused field")
            return nil
        }, preload: { preloads += 1 }) { _, _, _ in XCTFail("Unexpected transcription") }
        let mic = SiriMicrophone(recognizer: engine) { _ in
            XCTFail("Preload must not start remote capture")
            return self.hold
        }
        available = false
        mic.preloadDictation()
        XCTAssertEqual(preloads, 0)
        available = true
        mic.preloadDictation()
        XCTAssertEqual(preloads, 1)
        XCTAssertEqual(mic.status, .idle)
        XCTAssertFalse(mic.isDictating)
        XCTAssertTrue(hold.starts.isEmpty)
    }

    func testOnlySiriIsInterceptedAndMeterStillWins() {
        for remote in RemoteModel.allCases {
            for input in Control.buttons {
                XCTAssertEqual(RemoteMode.normal.sendsMapping(for: input, remote: remote, dictate: true), input != .siri)
            }
            for trusted in [true, false] {
                func route(_ mode: RemoteMode) -> MicrophoneDestination? {
                    mode.microphoneDestination(enabled: true, trusted: trusted, remote: remote, dictate: true)
                }
                XCTAssertEqual(route(.normal), trusted ? .dictation : nil)
                XCTAssertEqual(route(.testMicrophone), .meter)
                XCTAssertNil(route(.testButtons))
            }
        }
    }

    func testOptInPersistsPerModelWithoutGivingOlderClientsVirtualInputConsent() throws {
        var config = Configuration()
        let action = Assignment(.key(KeyChord(61)))
        config.assign(action, to: .siri)
        config.setMicrophoneEnabled(true, for: .a2540)
        config.setMicrophoneEnabled(true, for: .a1513)
        XCTAssertFalse(config.dictates(for: .a2540))
        config.enableDictation(for: .a2540)
        let data = try JSONEncoder().encode(config)
        let legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(legacy["a2540AudioOptIn"] as? Bool, false)
        var saved = try JSONDecoder().decode(Configuration.self, from: data)
        XCTAssertEqual(saved.enabledMicrophoneModels, [.a1513, .a2540])
        XCTAssertTrue(saved.dictates(for: .a2540))
        XCTAssertFalse(saved.dictates(for: .a1513))
        saved.setMicrophoneEnabled(true, for: .a2540)
        XCTAssertFalse(saved.dictates(for: .a2540))
        XCTAssertTrue(saved.microphoneEnabled(for: .a2540))
        saved.enableDictation(for: .a2540)
        saved.setMicrophoneEnabled(false, for: .a2540)
        XCTAssertFalse(saved.microphoneEnabled(for: .a2540))
        XCTAssertEqual(saved.assignment(.siri), action)
        saved.enableDictation(for: .a2540)
        MicrophoneLaunch.removal.reconcile(&saved, componentsPresent: false)
        XCTAssertFalse(saved.dictates(for: .a2540))
        XCTAssertTrue(saved.enabledMicrophoneModels.isEmpty)
    }

    func testReleaseInEitherOrderInsertsOnceAfterSuccessfulCleanup() {
        for streamFirst in [false, true] {
            let mic = microphone()
            var history: [String] = []
            mic.onTranscription = { history.append($0) }
            start(mic)
            XCTAssertEqual(hold.starts.last, .dictation)
            XCTAssertFalse(hold.reload)
            XCTAssertEqual(mic.status, .live)
            XCTAssertTrue(recognized.isEmpty)
            if streamFirst { hold.emit(.released) }
            mic.edge(down: false, destination: nil, product: nil)
            hold.emit(.released)
            hold.emit(.dictationFrame([9], level: 0.5))
            XCTAssertEqual(mic.status, .transcribing)
            XCTAssertEqual(recognized, [[1, -1, 3, 4]])
            XCTAssertTrue(mic.levels.isEmpty)
            if streamFirst { hold.emit(.cleanup(true)) }
            else { complete?(.success("One result.")) }
            XCTAssertTrue(inserted.isEmpty)
            if streamFirst { complete?(.success("One result.")) }
            else { hold.emit(.cleanup(true)) }
            complete?(.success("Duplicate"))
            XCTAssertEqual(inserted, ["One result."])
            XCTAssertEqual(history, ["One result."])
            XCTAssertEqual(mic.status, .idle)
            recognized = []
            inserted = []
        }
    }

    func testUnavailableModelStillBlocksButMissingFieldAllowsHistory() {
        let mic = microphone()
        available = false
        start(mic)
        XCTAssertTrue(hold.starts.isEmpty)
        available = true
        focused = false
        var history: [String] = []
        mic.onTranscription = { history.append($0) }
        start(mic)
        hold.emit(.released)
        hold.emit(.cleanup(true))
        complete?(.success("No editor."))
        XCTAssertEqual(hold.starts, [.dictation])
        XCTAssertEqual(history, ["No editor."])
        XCTAssertTrue(inserted.isEmpty)
    }

    func testFormattingAndKeywordChangesApplyOnlyOnTheNextPress() {
        let target = DictationTarget(isCurrent: { true }) {
            self.inserted.append($0)
            return true
        }
        var contexts: [String] = []
        let engine = DictationEngine(available: { true }, capture: { target }) { _, keywords, complete in
            contexts.append(keywords)
            complete(.success("Hello, Glide..."))
        }
        let mic = SiriMicrophone(recognizer: engine) { _ in self.hold }
        mic.remoteChanged(device)
        var history: [String] = []
        mic.onTranscription = { history.append($0) }
        start(mic)
        mic.updateDictationSettings(.init(capitalization: .lowercase, punctuation: .noFinalPeriod,
                                          trailingSpace: true, keywords: "Glide, GLIDE, TinyASR"))
        hold.emit(.released)
        hold.emit(.cleanup(true))
        start(mic)
        hold.emit(.released)
        hold.emit(.cleanup(true))
        XCTAssertEqual(contexts, ["", "Glide\nTinyASR"])
        XCTAssertEqual(inserted, ["Hello, Glide...", "hello, glide "])
        XCTAssertEqual(history, ["Hello, Glide...", "hello, glide"])
    }

    func testCancellationBeforeReleaseDiscardsSpeech() {
        for reason in ["stop", "disconnect", "failed", "overrun"] {
            let mic = microphone()
            start(mic)
            switch reason {
            case "stop": mic.stop()
            case "disconnect": mic.remoteChanged(nil)
            case "failed": hold.emit(.failed("Stream lost"))
            default: hold.emit(.dictationFrame(Array(repeating: 0, count: 960_000), level: 0))
            }
            hold.emit(.released)
            hold.emit(.cleanup(true))
            XCTAssertTrue(recognized.isEmpty)
            XCTAssertTrue(inserted.isEmpty)
            focused = true
        }
    }

    func testNoInsertOnStaleOrFailedResult() {
        for reason in ["stop", "switch", "disconnect", "cleanup", "field", "silence", "error"] {
            let mic = microphone()
            var history: [String] = []
            mic.onTranscription = { history.append($0) }
            start(mic)
            hold.emit(.released)
            switch reason {
            case "stop": mic.stop()
            case "switch": mic.cancelDictation()
            case "disconnect": mic.remoteChanged(nil)
            case "field": focused = false
            default: break
            }
            hold.emit(.cleanup(reason != "cleanup"))
            if reason == "error" { complete?(.failure(CocoaError(.fileReadCorruptFile))) }
            else { complete?(.success(reason == "silence" ? "" : "Discard this.")) }
            XCTAssertTrue(inserted.isEmpty, reason)
            XCTAssertEqual(history, ["switch", "field"].contains(reason) ? ["Discard this."] : [], reason)
            focused = true
        }
    }

    func testDictationNeverFallsThroughToDeferredVirtualInput() {
        let mic = microphone()
        mic.setReloadOnHold(true)
        start(mic)
        hold.emit(.released)
        mic.edge(down: true, destination: .dictation, product: device.product)
        hold.emit(.cleanup(true))
        complete?(.success("First"))
        XCTAssertEqual(hold.starts, [.dictation])
        XCTAssertEqual(hold.stops, 1)
    }

    func testClickpadPCMNeverOpensVirtualOutput() throws {
        for remote in [RemoteModel.a2540, .a2854, .a3592] {
            let stream = try XCTUnwrap(RemoteVoiceStream(.dictation, remote: remote) {
                XCTFail("Unexpected HAL output")
                return nil
            })
            let silence = Data([0xb8, 0xff, 0xfe])
            guard case .dictationFrame(let samples, _) = stream.process(silence) else {
                return XCTFail("Missing Opus samples")
            }
            XCTAssertEqual(samples.count, 320)
        }
    }
}
