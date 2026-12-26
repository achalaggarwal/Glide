import XCTest
import GlideCore
import GlideMicIPC
@testable import Glide

final class ClickpadVoiceTests: XCTestCase {
    private let remote = RemoteIdentity(product: 0x0316, identifier: "test-remote")
    private final class Hold: MicrophoneHold {
        var starts: [MicrophoneDestination] = []
        var stops = 0
        var emit: (MicrophoneEvent) -> Void = { _ in }
        private(set) var reload = false
        func start(_ destination: MicrophoneDestination, reloadBluetooth: Bool, event: @escaping (MicrophoneEvent) -> Void) {
            reload = reloadBluetooth
            starts.append(destination)
            emit = event
        }
        func stop() { stops += 1 }
    }

    func testReloadRequiresOneConfirmedMeterHoldOnTheSameRemote() {
        for cancel in ["none", "close", "change", "shortcut"] {
            let first = Hold(), second = Hold()
            var holds = [first, second].makeIterator()
            let mic = SiriMicrophone(makeClickpad: { _ in holds.next()! }, makeHold: { XCTFail(); return Hold() })
            mic.remoteChanged(remote)
            mic.armReloadTest()
            XCTAssertTrue(mic.reloadArmed)
            if cancel == "close" { mic.resetMeter() }
            if cancel == "change" { mic.remoteChanged(nil); mic.remoteChanged(remote) }
            mic.edge(down: true, destination: cancel == "shortcut" ? .virtualInput : .meter, product: remote.product)
            XCTAssertEqual(first.reload, cancel == "none")
            XCTAssertFalse(mic.reloadArmed)
            mic.edge(down: false, destination: nil, product: nil)
            XCTAssertTrue(mic.cleanupPending)
            mic.edge(down: true, destination: .meter, product: remote.product)
            XCTAssertTrue(second.starts.isEmpty)
            first.emit(.cleanup(true))
            XCTAssertFalse(mic.cleanupPending)
            mic.edge(down: true, destination: .meter, product: remote.product)
            XCTAssertEqual(second.starts, [.meter])
            XCTAssertFalse(second.reload)
            mic.stop()
        }
    }

    private func repressDuringReloadCleanup() -> (SiriMicrophone, Hold, Hold) {
        let first = Hold(), second = Hold()
        let mic = SiriMicrophone(makeClickpad: { _ in first.starts.isEmpty ? first : second },
                                 makeHold: { XCTFail("A1513 path"); return Hold() })
        mic.remoteChanged(remote)
        mic.setReloadOnHold(true)
        mic.edge(down: true, destination: .virtualInput, product: remote.product)
        XCTAssertTrue(first.reload)
        mic.edge(down: false, destination: .virtualInput, product: remote.product)
        mic.edge(down: true, destination: .virtualInput, product: remote.product)
        XCTAssertEqual(first.stops, 1)
        XCTAssertTrue(mic.cleanupPending)
        XCTAssertTrue(second.starts.isEmpty)
        return (mic, first, second)
    }

    func testHeldRepressStartsOnceAfterMatchingCleanup() {
        let (mic, first, second) = repressDuringReloadCleanup()
        first.emit(.cleanup(true))
        first.emit(.cleanup(true))
        first.emit(.cleanup(false))
        XCTAssertEqual(second.starts, [.virtualInput])
        XCTAssertTrue(second.reload)
        XCTAssertTrue(mic.cleanupPending)
        XCTAssertFalse(mic.cleanupFailed)
        mic.edge(down: false, destination: .virtualInput, product: remote.product)
        XCTAssertEqual(second.stops, 1)
        second.emit(.cleanup(true))
        XCTAssertFalse(mic.cleanupPending)
    }

    func testFailedCleanupDiscardsRepressEvenWithLateSuccess() {
        let (mic, first, second) = repressDuringReloadCleanup()
        first.emit(.cleanup(false))
        first.emit(.cleanup(true))
        XCTAssertTrue(second.starts.isEmpty)
        XCTAssertTrue(mic.cleanupFailed)
        XCTAssertFalse(mic.reloadOnHold)
    }

    func testCancelledRepressCannotStartAfterCleanup() {
        for cancel in ["release", "stop", "remote", "opt-out"] {
            let (mic, first, second) = repressDuringReloadCleanup()
            switch cancel {
            case "release": mic.edge(down: false, destination: .virtualInput, product: remote.product)
            case "stop": mic.stop()
            case "remote": mic.remoteChanged(RemoteIdentity(product: remote.product, identifier: "other"))
            default: mic.setReloadOnHold(false)
            }
            first.emit(.cleanup(true))
            XCTAssertTrue(second.starts.isEmpty, cancel)
            XCTAssertFalse(mic.cleanupPending, cancel)
        }
    }

    func testCleanupFailureAfterReleaseBlocksFurtherTestsAndDoesNotCancelShortcuts() {
        let hold = Hold()
        let mic = SiriMicrophone(makeClickpad: { _ in hold }, makeHold: { XCTFail(); return Hold() })
        var failures = 0
        mic.onCleanupFailure = { failures += 1 }
        mic.onStreamLost = { XCTFail("A3592 shortcuts must stay independent") }
        mic.remoteChanged(remote)
        mic.armReloadTest()
        mic.edge(down: true, destination: .meter, product: remote.product)
        mic.edge(down: false, destination: nil, product: nil)
        hold.emit(.cleanup(false))
        hold.emit(.cleanup(false))
        mic.armReloadTest()
        mic.edge(down: true, destination: .virtualInput, product: remote.product)
        XCTAssertTrue(mic.cleanupFailed)
        XCTAssertFalse(mic.reloadArmed)
        XCTAssertEqual(failures, 1)
        XCTAssertEqual(hold.starts, [.meter])
    }

    func testFailureBeforeBeginDoesNotContactHelperOrBlockNextHold() {
        var confirmed: Bool?
        CleanupReceipt.request(beginSent: false) { _ in
            XCTFail("No diagnostics were requested")
        } completion: { confirmed = $0 }
        XCTAssertEqual(confirmed, true)
    }

    func testEveryBeginNeedsPositiveCleanupEvenBeforePreparedAndResolvesOnce() {
        for response: Bool? in [nil, false, true] {
            var results: [Bool] = []
            CleanupReceipt.request(beginSent: true) { receipt in
                receipt.finish(response)
                receipt.finish(true)
                receipt.finish(nil)
            } completion: { results.append($0) }
            XCTAssertEqual(results, [response == true])
        }
    }

    func testLostReplyAfterNonReloadCaptureBlocksRepressAndIgnoresLateSuccess() throws {
        for destination in [MicrophoneDestination.meter, .virtualInput] {
            let hold = Hold()
            let mic = SiriMicrophone(makeClickpad: { _ in hold }, makeHold: { XCTFail(); return Hold() })
            mic.onStreamLost = { XCTFail("A3592 shortcut uses physical release") }
            mic.remoteChanged(remote)
            mic.edge(down: true, destination: destination, product: remote.product)
            XCTAssertFalse(hold.reload)
            hold.emit(.requested)
            hold.emit(.level(0.4))
            mic.edge(down: false, destination: nil, product: nil)
            XCTAssertTrue(mic.cleanupPending)
            mic.edge(down: true, destination: destination, product: remote.product)
            hold.emit(.level(0.8))
            XCTAssertEqual(mic.level, 0)
            XCTAssertEqual(hold.starts.count, 1)
            let timeout = expectation(description: "Missing end reply pauses audio")
            var delayed: CleanupReceipt?
            CleanupReceipt.request(beginSent: true, timeout: .milliseconds(10)) { delayed = $0 } completion: { ok in
                DispatchQueue.main.async {
                    hold.emit(.cleanup(ok))
                    timeout.fulfill()
                }
            }
            wait(for: [timeout], timeout: 1)
            try XCTUnwrap(delayed).finish(true)
            XCTAssertTrue(mic.cleanupFailed)
            XCTAssertFalse(mic.cleanupPending)
            mic.edge(down: true, destination: destination, product: remote.product)
            XCTAssertEqual(hold.starts.count, 1)
        }
    }

    func testRegularReloadIsLocalExplicitAndExclusiveToA3592VirtualInput() throws {
        let name = UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { prefs.removePersistentDomain(forName: name) }
        prefs.set("confirmed", forKey: "a1513BluetoothReloadConsent")
        let first = Hold(), next = Hold(), meter = Hold(), gen1 = Hold(), final = Hold()
        var holds = [first, next, meter, final].makeIterator()
        func makeMic() -> SiriMicrophone {
            SiriMicrophone(preferences: prefs, makeClickpad: { _ in holds.next()! }, makeHold: { gen1 })
        }
        let mic = makeMic()
        XCTAssertFalse(mic.reloadOnHold)
        mic.remoteChanged(remote)
        mic.armReloadTest()
        mic.edge(down: true, destination: .virtualInput, product: remote.product)
        XCTAssertFalse(first.reload)
        mic.setReloadOnHold(true)
        XCTAssertFalse(mic.reloadOnHold)
        mic.edge(down: false, destination: nil, product: nil)
        first.emit(.cleanup(true))
        mic.setReloadOnHold(true)
        let relaunched = makeMic()
        XCTAssertTrue(relaunched.reloadOnHold)
        relaunched.remoteChanged(remote)
        relaunched.edge(down: true, destination: .virtualInput, product: remote.product)
        XCTAssertTrue(next.reload)
        relaunched.edge(down: false, destination: nil, product: nil)
        XCTAssertEqual(next.stops, 1)
        next.emit(.cleanup(true))
        relaunched.edge(down: true, destination: .meter, product: remote.product)
        XCTAssertFalse(meter.reload)
        relaunched.stop()
        meter.emit(.cleanup(true))
        let black = RemoteIdentity(product: RemoteModel.a1513.rawValue, identifier: "other")
        relaunched.remoteChanged(black)
        relaunched.edge(down: true, destination: .virtualInput, product: black.product)
        XCTAssertFalse(gen1.reload)
        relaunched.remoteChanged(remote)
        gen1.emit(.cleanup(true))
        relaunched.edge(down: true, destination: .virtualInput, product: remote.product)
        XCTAssertTrue(final.reload)
        relaunched.edge(down: false, destination: nil, product: nil)
        final.emit(.cleanup(false))
        XCTAssertFalse(relaunched.reloadOnHold)
        XCTAssertFalse(makeMic().reloadOnHold)
    }

    func testClickpadVoiceEnvelopesRejectShortAndUnrelatedReports() throws {
        var bytes = [UInt8](repeating: 0, count: 99)
        bytes[2...7] = [0x12, 0x34, 3, 0xB8, 0xFF, 0xFE]
        for payload in [bytes, bytes + [UInt8](repeating: 0, count: 109)] {
            let packet = try XCTUnwrap(ClickpadVoicePacket(bytes: payload[...]))
            XCTAssertEqual(packet.sequence, 0x3412)
            XCTAssertEqual(packet.opus, Data([0xB8, 0xFF, 0xFE]))
        }
        for n in 0..<99 where n != 8 { XCTAssertNil(ClickpadVoicePacket(bytes: bytes.prefix(n))) }
        XCTAssertEqual(ClickpadVoicePacket(bytes: bytes.prefix(8))?.opus.count, 3)
        XCTAssertNil(ClickpadVoicePacket(bytes: ([0xFB] + bytes)[...]))
        for length: UInt8 in [0, 1, 95, 255] {
            bytes[4] = length
            XCTAssertNil(ClickpadVoicePacket(bytes: bytes[...]))
        }
        bytes[4] = 3
        bytes[5] = 0
        XCTAssertNil(ClickpadVoicePacket(bytes: bytes[...]))
    }

    func testClickpadOptInIsIndependentOfFirstGenerationAndShortcuts() throws {
        var config = Configuration()
        config.microphoneEnabled = true
        XCTAssertFalse(config.microphoneEnabled(for: .a3592))
        config.microphoneEnabled = false
        let rightOption = Assignment(.key(KeyChord(61)))
        let alternate = Assignment(.key(KeyChord(49)), hold: .key(KeyChord(55)))
        config.assign(rightOption, to: .siri)
        config.assign(alternate, to: .siri, app: "notes")
        let original = config.mappings
        config.setMicrophoneEnabled(true, for: .a3592)
        let saved = try JSONDecoder().decode(Configuration.self, from: JSONEncoder().encode(config))
        XCTAssertTrue(saved.microphoneEnabled(for: .a3592))
        XCTAssertFalse(saved.microphoneEnabled(for: .a1513))
        XCTAssertEqual(saved.mappings, original)
        let selection = RemoteReader.VoiceSelection(enabled: false, trusted: false, mode: .normal, clickpad: true)
        XCTAssertEqual(selection.products, [0x0316])
        let meter = RemoteReader.VoiceSelection(enabled: true, trusted: false, mode: .testMicrophone, testing: .a3592)
        XCTAssertEqual(meter.products, [0x0316])
    }

    func testVirtualInputStartsBeforeDelayedSiriShortcutAndEndsOnPhysicalRelease() {
        let hold = Hold()
        let mic = SiriMicrophone(makeClickpad: { _ in hold }, makeHold: { XCTFail("A1513 path"); return Hold() })
        let mode = RemoteMode.normal
        var config = Configuration()
        config.setMicrophoneEnabled(true, for: .a3592)
        let longPress = Action.key(KeyChord(61))
        config.assign(Assignment(.key(KeyChord(49)), hold: longPress), to: .siri, app: "notes")
        var buttons = ButtonEngine()
        let destination = mode.microphoneDestination(enabled: config.microphoneEnabled(for: .a3592),
                                                      trusted: true, remote: .a3592)
        mic.remoteChanged(remote)
        mic.setReloadOnHold(true)
        mic.edge(down: true, destination: destination, product: remote.product)
        XCTAssertEqual(hold.starts, [.virtualInput])
        XCTAssertTrue(hold.reload)
        XCTAssertTrue(mode.sendsMapping(for: .siri, remote: .a3592))
        let assignment = config.assignment(.siri, app: "notes", remote: .a3592)
        XCTAssertEqual(buttons.down(.siri, assignment, at: 0), [])
        hold.emit(.requested)
        hold.emit(.level(0.45))
        XCTAssertEqual(mic.status, .live)
        XCTAssertEqual(buttons.advance(to: 0.39), [])
        XCTAssertEqual(buttons.advance(to: 0.4), [.begin(longPress)])
        XCTAssertEqual(hold.stops, 0)
        mic.edge(down: false, destination: destination, product: remote.product)
        XCTAssertEqual(buttons.up(.siri, at: 0.6), [.end(longPress)])
        XCTAssertEqual(hold.stops, 1)
        hold.emit(.cleanup(true))
        XCTAssertFalse(mic.cleanupPending)
        XCTAssertEqual(mic.status, .idle)
        XCTAssertEqual(mic.level, 0)
        XCTAssertTrue(mic.levels.isEmpty)
    }

    func testRemoteChangeMutesPreviousHoldAndRejectsLateAudio() {
        let first = Hold()
        let second = Hold()
        let mic = SiriMicrophone(makeClickpad: { $0 == self.remote ? first : second },
                                 makeHold: { XCTFail("A1513 path"); return Hold() })
        mic.remoteChanged(remote)
        mic.edge(down: true, destination: .virtualInput, product: remote.product)
        first.emit(.level(0.4))
        mic.remoteChanged(RemoteIdentity(product: remote.product, identifier: "different-remote"))
        XCTAssertEqual(first.stops, 1)
        XCTAssertEqual(mic.level, 0)
        mic.edge(down: true, destination: .virtualInput, product: remote.product)
        XCTAssertTrue(second.starts.isEmpty)
        first.emit(.cleanup(true))
        mic.edge(down: true, destination: .virtualInput, product: remote.product)
        first.emit(.cleanup(false))
        XCTAssertTrue(mic.cleanupPending)
        XCTAssertFalse(mic.cleanupFailed)
        second.emit(.level(0.6))
        first.emit(.failed("Expired"))
        first.emit(.level(0.8))
        XCTAssertEqual(mic.levels, [0.6])
        mic.remoteChanged(nil)
        XCTAssertEqual(second.stops, 1)
        XCTAssertEqual(mic.status, .idle)
        XCTAssertTrue(mic.levels.isEmpty)
    }

    func testClickpadFailureNeverCancelsAnIndependentShortcut() {
        let hold = Hold()
        let mic = SiriMicrophone(makeClickpad: { _ in hold }, makeHold: { XCTFail("A1513 path"); return Hold() })
        mic.onStreamLost = { XCTFail("A clickpad timeout must leave the shortcut held until HID up") }
        mic.onRelease = { XCTFail("Only the physical button releases clickpad Siri") }
        mic.remoteChanged(remote)
        var hid = RemoteReport(model: .a3592)
        var buttons = ButtonEngine()
        var effects: [Effect] = []
        let shortcut = Action.key(KeyChord(61))
        func send(_ mask: UInt8) {
            [0xfb, mask, 0].withUnsafeBufferPointer { bytes in
                hid.accept(bytes, id: 0xfb) { control, down in
                    let mode = RemoteMode.normal
                    let destination = mode.microphoneDestination(enabled: true, trusted: true, remote: .a3592)
                    if control == .siri {
                        mic.edge(down: down, destination: destination, product: remote.product)
                    }
                    if mode.sendsMapping(for: control, remote: .a3592) {
                        let press = control == .siri ? shortcut : .mouse(.right)
                        effects += down ? buttons.down(control, Assignment(press), at: 0) : buttons.up(control, at: 1)
                    }
                }
            }
        }
        send(0x20)
        send(0x20)
        hold.emit(.requested)
        send(0x60)
        hold.emit(.failed("No audio"))
        XCTAssertEqual(effects, [.begin(shortcut), .begin(.mouse(.right))])
        send(0x20)
        send(0)
        XCTAssertEqual(effects, [.begin(shortcut), .begin(.mouse(.right)), .end(.mouse(.right)), .end(shortcut)])
        XCTAssertEqual(hold.starts, [.virtualInput])
        XCTAssertEqual(hold.stops, 1)
        XCTAssertEqual(mic.testFrames, 0)
    }

    func testEarlyReleaseKeepsOnlyTheCurrentHoldsLastObservation() {
        let holds = [Hold(), Hold(), Hold()]
        var next = holds.makeIterator()
        let mic = SiriMicrophone(makeClickpad: { _ in next.next()! }, makeHold: { XCTFail("A1513 path"); return Hold() })
        mic.remoteChanged(remote)
        func press(_ hold: Hold) {
            mic.edge(down: true, destination: .meter, product: remote.product)
            hold.emit(.requested)
        }
        func release() { mic.edge(down: false, destination: nil, product: nil) }
        press(holds[0])
        holds[0].emit(.pending("No PacketLogger output"))
        holds[0].emit(.pending("No A3592 match"))
        XCTAssertEqual(mic.status, .starting)
        release()
        XCTAssertEqual(mic.status, .failed("No A3592 match"))
        holds[0].emit(.cleanup(true))

        press(holds[1])
        holds[0].emit(.pending("Late update"))
        release()
        XCTAssertEqual(mic.status, .failed("No audio received"))
        holds[1].emit(.cleanup(true))

        press(holds[2])
        holds[2].emit(.pending("No PacketLogger output"))
        holds[2].emit(.level(0.7))
        release()
        XCTAssertEqual(mic.status, .idle)
        XCTAssertEqual(mic.testFrames, 1)
    }

    func testMeterRequiresSelectedClickpadDeviceAndIgnoresLateFrames() {
        let hold = Hold()
        let mic = SiriMicrophone(makeClickpad: { _ in hold }, makeHold: { XCTFail("A1513 path"); return Hold() })
        mic.edge(down: true, destination: .meter, product: remote.product)
        XCTAssertTrue(hold.starts.isEmpty)
        mic.remoteChanged(remote)
        mic.edge(down: true, destination: .meter, product: remote.product)
        XCTAssertEqual(mic.testFrames, 0)
        hold.emit(.level(0.7))
        XCTAssertEqual(mic.testFrames, 1)
        XCTAssertEqual(hold.starts, [.meter])
        mic.edge(down: false, destination: nil, product: nil)
        mic.remoteChanged(nil)
        mic.resetMeter()
        hold.emit(.level(0.9))
        XCTAssertEqual(mic.testFrames, 0)
        XCTAssertEqual(mic.level, 0)
        XCTAssertEqual(hold.stops, 1)
    }
}
