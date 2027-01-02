import AppKit
import Combine
import GlideCore
import XCTest
@testable import Glide

final class QuitTests: XCTestCase {
    private final class Hold: MicrophoneHold {
        var events: [(MicrophoneEvent) -> Void] = []
        var stops = 0

        func start(_ destination: MicrophoneDestination, reloadBluetooth: Bool,
                   event: @escaping (MicrophoneEvent) -> Void) {
            events.append(event)
        }

        func stop() { stops += 1 }
    }

    private let remote = RemoteIdentity(product: RemoteModel.a3592.rawValue, identifier: "fixture")

    private func makeModel(_ hold: Hold = Hold()) -> GlideModel {
        let model = GlideModel(settingsURL: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
        model.microphone = SiriMicrophone { _ in hold }
        model.microphone.remoteChanged(remote)
        return model
    }

    func testIdleQuitStopsInputsSynchronouslyAndCannotResume() {
        let model = makeModel()
        model.activity.held = [.siri]
        model.activity.contact = .zero
        var notifications = 0
        let token = NotificationCenter.default.publisher(for: .glideWillSuspend).sink { _ in notifications += 1 }
        defer { token.cancel() }

        XCTAssertEqual(GlideApp.requestQuit(model) { XCTFail() }, .terminateNow)
        XCTAssertEqual(notifications, 1)
        XCTAssertTrue(model.activity.held.isEmpty)
        XCTAssertNil(model.activity.contact)
        model.resume()
        model.resume(.inactiveSession)
        model.restart()
        XCTAssertTrue(model.quitting)
        XCTAssertTrue(model.suspended)
        XCTAssertEqual(GlideApp.requestQuit(model) { XCTFail() }, .terminateNow)
        XCTAssertEqual(notifications, 1)
    }

    func testWakeDoesNotReclaimRemoteDuringInactiveSessionOrQuit() {
        for reason in [GlideModel.Suspension.sleep, .inactiveSession] {
            let model = makeModel()
            XCTAssertFalse(model.settingsActive)
            model.windowVisible = true
            XCTAssertTrue(model.settingsActive)
            model.suspend(.inactiveSession)
            model.suspend(.sleep)
            model.resume(reason)
            model.resume(reason)
            XCTAssertTrue(model.suspended)
            XCTAssertFalse(model.settingsActive)
            XCTAssertEqual(GlideApp.requestQuit(model) { XCTFail() }, .terminateNow)
            model.resume(.inactiveSession)
            model.resume(.sleep)
            XCTAssertTrue(model.suspended)
        }
    }

    func testActiveQuitStopsOnceAndWaitsForMatchingReceiptEvenOnFailure() {
        for result: Bool? in [true, false, nil] {
            let hold = Hold()
            let model = makeModel(hold)
            let mic = model.microphone
            mic.edge(down: true, destination: .virtualInput, product: remote.product)
            mic.stop()
            hold.events[0](.cleanup(true))
            mic.edge(down: true, destination: .virtualInput, product: remote.product)
            hold.events[1](.level(0.5))
            var replies = 0
            XCTAssertEqual(GlideApp.requestQuit(model) { replies += 1 }, .terminateLater)
            XCTAssertEqual(GlideApp.requestQuit(model) { XCTFail() }, .terminateLater)
            XCTAssertEqual(hold.stops, 2)
            XCTAssertEqual(mic.level, 0)
            hold.events[0](.cleanup(true))
            XCTAssertEqual(replies, 0)
            hold.events[1](.cleanup(result))
            hold.events[1](.cleanup(true))
            XCTAssertEqual(replies, 1)
            XCTAssertEqual(mic.cleanupFailed, result != true)
            XCTAssertEqual(GlideApp.requestQuit(model) { XCTFail() }, .terminateNow)
        }
    }

    func testQuitWhileReleasingCancelsQueuedPressAndBoundsWaitInModalLoop() {
        let hold = Hold()
        let model = makeModel(hold)
        let mic = model.microphone
        mic.setReloadOnHold(true)
        mic.edge(down: true, destination: .virtualInput, product: remote.product)
        mic.edge(down: false, destination: nil, product: nil)
        mic.edge(down: true, destination: .virtualInput, product: remote.product)
        var replies = 0
        XCTAssertEqual(GlideApp.requestQuit(model, timeout: 0.01) { replies += 1 }, .terminateLater)
        XCTAssertEqual(replies, 0)
        let deadline = Date(timeIntervalSinceNow: 1)
        while replies == 0 && Date() < deadline {
            _ = RunLoop.main.run(mode: .modalPanel, before: deadline)
        }
        XCTAssertEqual(replies, 1)
        hold.events[0](.cleanup(true))
        XCTAssertEqual(replies, 1)
        XCTAssertEqual(hold.stops, 1)
        XCTAssertEqual(hold.events.count, 1)
    }
}
