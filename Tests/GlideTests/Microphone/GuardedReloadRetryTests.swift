import Combine
import GlideCore
import XCTest
@testable import Glide

final class GuardedReloadRetryTests: XCTestCase {
    private final class Hold: MicrophoneHold {
        var destination: MicrophoneDestination?
        var reload = false
        var stops = 0
        var retryStillValid = true
        var emit: (MicrophoneEvent) -> Void = { _ in }

        func start(_ destination: MicrophoneDestination, reloadBluetooth: Bool,
                   event: @escaping (MicrophoneEvent) -> Void) {
            self.destination = destination
            reload = reloadBluetooth
            emit = event
        }

        func stop() { stops += 1 }
        func stopIfWaitingForAudio() -> Bool {
            guard retryStillValid else { return false }
            stop()
            return true
        }
    }

    private final class Fixture: DictationStreaming {
        var now: TimeInterval = 0
        var jobs: [(deadline: TimeInterval, action: () -> Void)] = []
        var holds: [Hold] = []
        var preview: ((String) -> Void)?
        var captures = 0
        var contexts: [String] = []
        var inserted: [String] = []
        var history: [String] = []
        var samples: [Int16] = []
        let remote: RemoteIdentity

        init(_ model: RemoteModel = .a3592) {
            remote = RemoteIdentity(product: model.rawValue, identifier: "fixture")
        }

        func microphone(reload: Bool = true) -> SiriMicrophone {
            let engine = DictationEngine(available: { true }, capture: {
                self.captures += 1
                return DictationTarget(isCurrent: { true }) { self.inserted.append($0); return true }
            }, makeStream: { self.contexts.append($0); return self }) { _, _, _ in XCTFail() }
            let mic = SiriMicrophone(recognizer: engine, uptime: { self.now }, schedule: { delay, action in
                self.jobs.append((self.now + delay, action))
            }) { device in
                XCTAssertEqual(device, self.remote)
                let hold = Hold()
                self.holds.append(hold)
                return hold
            }
            mic.onRelease = { XCTFail("A retry must not synthesize a release") }
            mic.onStreamLost = { XCTFail("A retry must not cancel a mapping") }
            mic.onTranscription = { self.history.append($0) }
            mic.remoteChanged(remote)
            mic.setReloadOnHold(reload)
            return mic
        }

        func submit(_ samples: [Int16], final: Bool, completion: @escaping (Result<String, Error>) -> Void) {
            self.samples += samples
            if final { completion(.success("One paste.")) }
        }

        func down(_ mic: SiriMicrophone, _ route: MicrophoneDestination = .virtualInput) {
            mic.edge(down: true, destination: route, product: remote.product)
        }

        func up(_ mic: SiriMicrophone) {
            mic.edge(down: false, destination: nil, product: nil)
        }

        func advance(to time: TimeInterval) {
            now = time
            while let index = jobs.firstIndex(where: { $0.deadline <= now }) {
                jobs.remove(at: index).action()
            }
        }
    }

    func testExactlyOneNewTransportAfterMatchingPositiveReceipt() throws {
        for model in [RemoteModel.a2540, .a2854, .a3592] {
            let f = Fixture(model)
            let mic = f.microphone()
            f.down(mic)
            let first = try XCTUnwrap(f.holds.first)
            f.advance(to: 2)
            XCTAssertEqual(first.stops, 0)
            first.emit(.requested)
            first.emit(.requested)
            f.advance(to: 3.49)
            XCTAssertEqual(first.stops, 0)
            f.advance(to: 3.5)
            XCTAssertEqual(first.stops, 1)
            XCTAssertTrue(mic.cleanupPending)
            XCTAssertEqual(f.holds.count, 1)
            first.emit(.cleanup(true))
            XCTAssertEqual(f.holds.count, 2)
            let second = try XCTUnwrap(f.holds.last)
            XCTAssertTrue(second.reload)
            XCTAssertEqual(second.destination, .virtualInput)
            second.emit(.requested)
            first.emit(.cleanup(false))
            first.emit(.level(1))
            f.advance(to: 6)
            XCTAssertEqual(second.stops, 0)
            XCTAssertEqual(mic.level, 0)
            second.emit(.level(0.8))
            XCTAssertEqual(mic.level, 0.8)
            f.up(mic)
            XCTAssertEqual(mic.level, 0)
            XCTAssertEqual(second.stops, 1)
            second.emit(.cleanup(true))
            XCTAssertFalse(mic.cleanupPending)
            XCTAssertFalse(mic.cleanupFailed)
            XCTAssertEqual(f.holds.count, 2)
        }
    }

    func testRetryPreservesThePressAndPastesOnceAfterSecondCleanup() {
        let f = Fixture()
        let mic = f.microphone()
        mic.updateDictationSettings(.init(keywords: "TinyASR"))
        var states: [Bool] = []
        let observation = mic.$isDictating.sink { states.append($0) }
        defer { observation.cancel() }
        f.down(mic, .dictation)
        let original = f.holds[0]
        original.emit(.requested)
        f.advance(to: 1.5)
        mic.updateDictationSettings(.init(keywords: "Changed"))
        XCTAssertTrue(mic.isDictating)
        original.emit(.cleanup(true))
        XCTAssertEqual(f.holds.count, 2)
        XCTAssertEqual(f.captures, 1)
        XCTAssertEqual(f.contexts, ["TinyASR"])
        let retry = f.holds.last!
        XCTAssertEqual(retry.destination, .dictation)
        retry.emit(.requested)
        retry.emit(.dictationFrame([2, 3], level: 0.1))
        f.up(mic)
        XCTAssertTrue(mic.isDictating)
        XCTAssertEqual(mic.status, .transcribing)
        original.emit(.cleanup(true))
        XCTAssertTrue(f.inserted.isEmpty)
        XCTAssertTrue(f.history.isEmpty)
        retry.emit(.cleanup(true))
        retry.emit(.cleanup(true))
        XCTAssertEqual(f.samples, [2, 3])
        XCTAssertEqual(f.inserted, ["One paste."])
        XCTAssertEqual(f.history, f.inserted)
        XCTAssertEqual(states, [false, true, false])
    }

    func testCancellationDuringDetachCannotRestartCapture() {
        for reason in ["release", "pause", "disconnect", "replacement", "consent", "focus", "new press",
                       "failure", "frame", "transport veto", "late receipt"] {
            let f = Fixture()
            let mic = f.microphone()
            f.down(mic, .dictation)
            let first = f.holds[0]
            first.emit(.requested)
            f.advance(to: 1.5)
            switch reason {
            case "release": f.up(mic)
            case "pause": mic.stop()
            case "disconnect": mic.remoteChanged(nil)
            case "replacement": mic.remoteChanged(.init(product: f.remote.product, identifier: "new"))
            case "consent": mic.setReloadOnHold(false)
            case "focus": mic.cancelDictation()
            case "new press": f.down(mic, .dictation)
            case "failure": first.emit(.failed("Microphone helper interrupted"))
            case "frame": first.emit(.dictationFrame([0], level: 0))
            case "transport veto": first.retryStillValid = false
            default: f.advance(to: 5)
            }
            first.emit(.cleanup(true))
            XCTAssertEqual(f.holds.count, 1, reason)
            XCTAssertEqual(first.stops, 1, reason)
            XCTAssertFalse(mic.isDictating, reason)
            XCTAssertTrue(f.inserted.isEmpty, reason)
            XCTAssertTrue(f.history.isEmpty, reason)
        }
    }

    func testNewHeldVirtualInputDuringDetachUsesNormalDeferral() {
        for released in [true, false] {
            let f = Fixture()
            let mic = f.microphone()
            f.down(mic)
            f.holds[0].emit(.requested)
            f.advance(to: 1.5)
            f.up(mic)
            f.down(mic)
            if released { f.up(mic) }
            f.holds[0].emit(.cleanup(true))
            XCTAssertEqual(f.holds.count, released ? 1 : 2)
            if !released {
                // A genuinely new hold gets its own retry allowance.
                f.holds.last?.emit(.requested)
                f.advance(to: 3)
                XCTAssertEqual(f.holds.last?.stops, 1)
            }
        }
    }

    func testNegativeOrMissingReceiptCannotBeOverriddenByLateSuccess() {
        for receipt: Bool? in [false, nil] {
            let f = Fixture()
            let mic = f.microphone()
            f.down(mic)
            f.holds[0].emit(.requested)
            f.advance(to: 1.5)
            f.holds[0].emit(.cleanup(receipt))
            f.holds[0].emit(.cleanup(true))
            f.up(mic)
            f.down(mic)
            XCTAssertTrue(mic.cleanupFailed)
            XCTAssertFalse(mic.reloadOnHold)
            XCTAssertEqual(f.holds.count, 1)
        }
    }

    func testOriginalDeadlineIncludesSetupAndCleanupGap() {
        let f = Fixture()
        let mic = f.microphone()
        f.down(mic)
        f.advance(to: 2)
        f.holds[0].emit(.requested)
        f.advance(to: 3.5)
        f.advance(to: 4)
        f.holds[0].emit(.cleanup(true))
        let retry = f.holds.last!
        retry.emit(.requested)
        retry.emit(.level(0.5))
        f.advance(to: 59.99)
        XCTAssertEqual(retry.stops, 0)
        f.advance(to: 60)
        XCTAssertEqual(retry.stops, 1)
        XCTAssertEqual(mic.status, .failed("One-minute hold limit reached"))
        XCTAssertEqual(mic.level, 0)
        retry.emit(.cleanup(true))
        XCTAssertFalse(mic.cleanupPending)
    }

    func testOldWatchdogAndDeadlineCannotAffectANewerPress() {
        let f = Fixture()
        let mic = f.microphone()
        f.down(mic)
        f.holds[0].emit(.requested)
        f.up(mic)
        f.holds[0].emit(.cleanup(true))
        f.advance(to: 1)
        f.down(mic)
        f.holds[1].emit(.requested)
        f.advance(to: 1.5)
        XCTAssertEqual(f.holds[1].stops, 0)
        f.advance(to: 2.5)
        f.holds[1].emit(.cleanup(true))
        XCTAssertEqual(f.holds.count, 3)
        f.up(mic)
        f.holds.last?.emit(.cleanup(true))
        f.down(mic)
        let newHold = f.holds.last!
        newHold.emit(.requested)
        newHold.emit(.level(0))
        f.advance(to: 61)
        XCTAssertEqual(newHold.stops, 0)
    }

    func testOnlyReloadEnabledClickpadHoldsMayRetry() {
        for model in RemoteModel.allCases {
            for route in [MicrophoneDestination.meter, .virtualInput, .dictation] {
                for reload in [false, true] where !model.hasClickpad || !reload || route == .meter {
                    let f = Fixture(model)
                    let mic = f.microphone(reload: reload)
                    if route == .meter && reload { mic.armReloadTest() }
                    f.down(mic, route)
                    f.holds[0].emit(.requested)
                    f.advance(to: 1.5)
                    XCTAssertEqual(f.holds[0].stops, 0)
                    XCTAssertTrue(f.jobs.isEmpty)
                }
            }
        }
    }

    func testSilenceQueuedFramesAndFailuresDoNotTriggerRecovery() {
        for reason in ["level", "dictation", "live", "queued", "failure", "late timer", "focus"] {
            let f = Fixture()
            let mic = f.microphone()
            f.down(mic, ["dictation", "focus"].contains(reason) ? .dictation : .virtualInput)
            let hold = f.holds[0]
            hold.emit(.requested)
            switch reason {
            case "level": hold.emit(.level(0))
            case "dictation": hold.emit(.dictationFrame([0], level: 0))
            case "live": hold.emit(.live)
            case "queued": hold.retryStillValid = false
            case "focus": mic.cancelDictation()
            case "failure": hold.emit(.failed("Bluetooth service not ready"))
            default: break
            }
            f.advance(to: reason == "late timer" ? 4 : 1.5)
            XCTAssertEqual(hold.stops, reason == "failure" ? 1 : 0, reason)
            f.up(mic)
            hold.emit(.cleanup(true))
            XCTAssertEqual(f.holds.count, 1, reason)
        }
    }

    func testNoFeedEvidenceMustBeFreshAndNeverOverrideAFailure() {
        let product = RemoteModel.a3592.rawValue
        for reason in ["No PacketLogger output", "No incoming packets", "No A3592 match", "No A3592 audio"] {
            var feed = ClickpadFeed()
            XCTAssertFalse(feed.canRetry(at: 0))
            feed.pending(reason, product: product, at: 1)
            XCTAssertTrue(feed.canRetry(at: 1.5))
            XCTAssertFalse(feed.canRetry(at: 2))
            feed.cancel()
            feed.pending(reason, product: product, at: 3)
            XCTAssertFalse(feed.canRetry(at: 3))
        }
        for failure in ["Unsupported A3592 audio", "Incomplete A3592 audio", "No A2854 audio",
                        "PacketLogger requires a profile", "PacketLogger disconnected", "PacketLogger access denied"] {
            var feed = ClickpadFeed()
            feed.pending(failure, product: product, at: 1)
            feed.pending("No PacketLogger output", product: product, at: 1.4)
            XCTAssertFalse(feed.canRetry(at: 1.5), failure)
        }
    }
}
