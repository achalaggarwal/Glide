import AppKit
import GlideCore
import GlideMicIPC
import XCTest
@testable import Glide

final class MicrophoneAccessTests: XCTestCase {
    // The A1962 meter has no client-side HID command or virtual output.
    // All requests below go to an anonymous in-process test listener.
    private let remote = RemoteIdentity(product: 0x026D, identifier: "fixture")

    private final class Service: NSObject, NSXPCListenerDelegate, MicrophoneRequest {
        let listener = NSXPCListener.anonymous()
        var access: (@escaping (Bool) -> Void) -> Void = { $0(false) }
        var onBegin: () -> Void = { XCTFail("Unexpected capture") }
        var onEnd: () -> Void = { XCTFail("Unexpected cleanup") }

        override init() {
            super.init()
            listener.delegate = self
            listener.resume()
        }

        func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
            connection.exportedInterface = NSXPCInterface(with: MicrophoneRequest.self)
            connection.exportedObject = self
            connection.resume()
            return true
        }

        func checkAccess(reply: @escaping (Bool) -> Void) { access(reply) }
        func begin(meter: Bool, product: Int, reloadBluetooth: Bool) {
            XCTAssertTrue(meter)
            onBegin()
        }
        func end(reply: @escaping (Bool) -> Void) { onEnd(); reply(true) }
        func restartAudio(reply: @escaping (Bool) -> Void) { XCTFail("Unexpected restart"); reply(false) }
        func renew() {}
    }

    func testMissingJobDoesNotBlockRetryOrRevokeConsent() {
        var attempts = 0
        let mic = SiriMicrophone { remote in
            attempts += 1
            let missing = NSXPCConnection(machServiceName: "local.glide.missing.\(UUID().uuidString)", options: .privileged)
            return RemoteVoiceHold(remote: remote, connection: missing)
        }
        mic.remoteChanged(remote)
        mic.setReloadOnHold(true)
        for attempt in 1...2 {
            mic.edge(down: true, destination: .meter, product: remote.product)
            let done = expectation(for: NSPredicate { _, _ in
                mic.status == .failed(MicrophoneAccess.unavailable) && !mic.cleanupPending
            }, evaluatedWith: nil)
            wait(for: [done], timeout: 4)
            XCTAssertEqual(mic.status, .failed(MicrophoneAccess.unavailable))
            XCTAssertFalse(mic.cleanupFailed)
            XCTAssertFalse(mic.cleanupPending)
            XCTAssertTrue(mic.reloadOnHold)
            XCTAssertEqual(attempts, attempt)
            mic.edge(down: false, destination: .meter, product: remote.product)
            mic.stop()
        }
    }

    func testAccessTimeoutRejectsALatePositiveReply() {
        let service = Service()
        defer { service.listener.invalidate() }
        let requested = expectation(description: "Access requested")
        var respond: ((Bool) -> Void)?
        service.access = { reply in respond = reply; requested.fulfill() }
        let connection = NSXPCConnection(listenerEndpoint: service.listener.endpoint)
        connection.remoteObjectInterface = NSXPCInterface(with: MicrophoneRequest.self)
        connection.resume()
        defer { connection.invalidate() }
        let expired = expectation(description: "Helper timed out")
        MicrophoneAccess.check(connection, timeout: .milliseconds(50)) { allowed in
            XCTAssertFalse(allowed)
            expired.fulfill()
        }
        wait(for: [requested, expired], timeout: 2)
        respond?(true)
    }

    func testDeniedHandshakeNeverSendsBeginOrEnd() {
        let service = Service()
        defer { service.listener.invalidate() }
        let hold = RemoteVoiceHold(remote: remote, connection: NSXPCConnection(listenerEndpoint: service.listener.endpoint))
        let done = expectation(description: "Denied without capture")
        var events: [MicrophoneEvent] = []
        hold.start(.meter, reloadBluetooth: false) { event in
            events.append(event)
            if case .cleanup = event { done.fulfill() }
        }
        wait(for: [done], timeout: 4)
        XCTAssertEqual(events, [.failed(MicrophoneAccess.unavailable), .cleanup(true)])
    }

    func testModalCleanupCannotOvertakeFailure() {
        let service = Service()
        defer { service.listener.invalidate() }
        let hold = RemoteVoiceHold(remote: remote, connection: NSXPCConnection(listenerEndpoint: service.listener.endpoint))
        var events: [MicrophoneEvent] = []
        hold.start(.meter, reloadBluetooth: false) { event in
            events.append(event)
            if case .cleanup = event { CFRunLoopStop(CFRunLoopGetCurrent()) }
        }
        let deadline = Date(timeIntervalSinceNow: 2)
        while events.last != .cleanup(true) && Date() < deadline {
            _ = RunLoop.main.run(mode: .modalPanel, before: deadline)
        }
        XCTAssertEqual(events, [.failed(MicrophoneAccess.unavailable), .cleanup(true)])
    }

    func testReleaseDuringAuthenticationCannotStartALateCapture() {
        let service = Service()
        defer { service.listener.invalidate() }
        let hold = RemoteVoiceHold(remote: remote, connection: NSXPCConnection(listenerEndpoint: service.listener.endpoint))
        let done = expectation(description: "Cancelled without capture")
        service.access = { reply in
            hold.stop()
            reply(true)
        }
        hold.start(.meter, reloadBluetooth: false) { event in
            XCTAssertEqual(event, .cleanup(true))
            done.fulfill()
        }
        wait(for: [done], timeout: 4)
    }

    func testAuthenticatedBeginRequiresEndEvenBeforePrepared() {
        let service = Service()
        defer { service.listener.invalidate() }
        let hold = RemoteVoiceHold(remote: remote, connection: NSXPCConnection(listenerEndpoint: service.listener.endpoint))
        let authenticated = expectation(description: "Access checked")
        let began = expectation(description: "Capture requested")
        let ended = expectation(description: "End requested")
        let done = expectation(description: "Receipt received")
        service.access = { authenticated.fulfill(); $0(true) }
        service.onBegin = { began.fulfill(); hold.stop() }
        service.onEnd = { ended.fulfill() }
        hold.start(.meter, reloadBluetooth: false) { event in
            XCTAssertEqual(event, .cleanup(true))
            done.fulfill()
        }
        wait(for: [authenticated, began, ended, done], timeout: 4, enforceOrder: true)
    }

    func testQuitReceivesHelperReplyInModalLoop() {
        let service = Service()
        defer { service.listener.invalidate() }
        let model = GlideModel(settingsURL: FileManager.default.temporaryDirectory.appending(path: UUID().uuidString))
        model.microphone = SiriMicrophone {
            RemoteVoiceHold(remote: $0, connection: NSXPCConnection(listenerEndpoint: service.listener.endpoint))
        }
        let began = expectation(description: "Capture requested")
        service.access = { $0(true) }
        service.onBegin = { began.fulfill() }
        service.onEnd = {}
        model.microphone.remoteChanged(remote)
        model.microphone.edge(down: true, destination: .meter, product: remote.product)
        wait(for: [began], timeout: 2)
        var replied = false
        XCTAssertEqual(GlideApp.requestQuit(model) {
            replied = true
            CFRunLoopStop(CFRunLoopGetCurrent())
        }, .terminateLater)
        let deadline = Date(timeIntervalSinceNow: 1)
        while !replied && Date() < deadline {
            _ = RunLoop.main.run(mode: .modalPanel, before: deadline)
        }
        XCTAssertTrue(replied)
        XCTAssertFalse(model.microphone.cleanupPending)
        XCTAssertFalse(model.microphone.cleanupFailed)
    }
}
