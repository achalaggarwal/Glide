import XCTest
import CoreGraphics
import GlideCore
import GlideMicIPC
@testable import Glide

private final class Hold: MicrophoneHold {
    private(set) var starts = 0
    private(set) var stops = 0
    var send: (MicrophoneEvent) -> Void = { _ in }
    private(set) var destination: MicrophoneDestination?
    func start(_ destination: MicrophoneDestination, event: @escaping (MicrophoneEvent) -> Void) {
        self.destination = destination
        starts += 1
        send = event
    }
    func stop() { stops += 1 }
}

final class SiriMicrophoneTests: XCTestCase {
    func testDiagnosticsAreBoundToTheAppAndDestination() {
        XCTAssertTrue(MicrophoneIPC.usesLiveDiagnostics(meter: true))
        XCTAssertTrue(MicrophoneIPC.usesLiveDiagnostics(meter: false))
        XCTAssertEqual(MicrophoneIPC.service, "local.glide.remote.Mic")
        XCTAssertEqual(MicrophoneIPC.driver, "/Library/Audio/Plug-Ins/HAL/GlideRemoteMicrophone.driver")
        XCTAssertEqual(MicrophoneIPC.logger, "/Library/PrivilegedHelperTools/local.glide.remote.Mic/Apple/Resources/packetlogger")
    }

    func testSiriUnmutesAlongsideOneRightOptionDownAndUp() {
        // Keep Quartz events in memory. Exercise both forms of physical
        // release and failure before/after the remote starts streaming.
        enum End: CaseIterable { case hid, stream, missingHelper, interrupted }
        for end in End.allCases {
            let hold = Hold()
            let mic = SiriMicrophone { hold }
            var keyboard: [CGEvent] = []
            let output = MacOutput(post: { keyboard.append($0) })
            var buttons = ButtonEngine()
            var settings = Configuration()
            settings.assign(Assignment(.key(KeyChord(61))), to: .siri)
            settings.microphoneEnabled = true
            let mode = RemoteMode.normal
            var report = RemoteReport(model: .a1513)
            func send(_ effects: [Effect]) {
                for effect in effects {
                    switch effect {
                    case .begin(let action): output.begin(action)
                    case .end(let action): output.end(action)
                    case .repeatPress: XCTFail("A held modifier must not repeat")
                    }
                }
            }
            func edge(_ input: Control, _ down: Bool) {
                guard input == .siri else { return }
                let destination = mode.microphoneDestination(enabled: settings.microphoneEnabled == true,
                                                             trusted: true, remote: .a1513)
                mic.edge(down: down, destination: destination, product: RemoteModel.a1513.rawValue)
                guard mode.sendsMapping(for: input, remote: .a1513) else { return }
                send(down ? buttons.down(input, settings.assignment(input), at: 0) : buttons.up(input, at: 1))
            }
            func receive(_ mask: UInt8) {
                [0xfa, mask].withUnsafeBufferPointer { report.accept($0, id: 0xfa, edge: edge) }
            }
            mic.onRelease = { if report.releaseSiri() { edge(.siri, false) } }
            mic.onStreamLost = { send(buttons.cancel(.siri)) }
            receive(0x10)
            XCTAssertEqual(hold.destination, .virtualInput)
            XCTAssertEqual(keyboard.map(\.flags.rawValue), [0x080040])
            if end == .missingHelper {
                hold.send(.failed("Helper unavailable"))
                XCTAssertEqual(keyboard.count, 1, "Early failure leaves the mapping active until HID up")
            } else {
                hold.send(.requested)
                hold.send(.level(0.75))
                XCTAssertEqual(mic.level, 0.75)
                XCTAssertEqual(keyboard.count, 1)
                if end == .interrupted { hold.send(.failed("Stream lost")) }
            }
            receive(0x10)
            if end == .stream { hold.send(.released) }
            receive(0)
            hold.send(.released)
            XCTAssertEqual(hold.starts, 1)
            XCTAssertEqual(hold.stops, 1)
            XCTAssertEqual(mic.level, 0)
            XCTAssertEqual(keyboard.map(\.type), [.flagsChanged, .flagsChanged])
            XCTAssertEqual(keyboard.map { $0.getIntegerValueField(.keyboardEventKeycode) }, [61, 61])
            XCTAssertEqual(keyboard.map(\.flags.rawValue), [0x080040, 0])
        }
    }

    func testLostVoiceStreamCancelsOnlySiriWithoutDispatchingDelayedTap() {
        var buttons = ButtonEngine()
        let menu = Action.mouse(.right)
        XCTAssertEqual(buttons.down(.menu, Assignment(menu), at: 0), [.begin(menu)])
        let other = Assignment(.key(KeyChord(61)), hold: .toggleMode)
        XCTAssertEqual(buttons.down(.siri, other, at: 0), [])
        XCTAssertEqual(buttons.cancel(.siri), [])
        XCTAssertNil(buttons.nextDeadline)
        XCTAssertEqual(buttons.up(.siri, at: 1), [])
        XCTAssertEqual(buttons.up(.menu, at: 1), [.end(menu)])
    }

    func testVirtualInputUpdatesTheWaveformOnlyWhileHeld() {
        let hold = Hold()
        let mic = SiriMicrophone { hold }
        mic.edge(down: true, destination: .virtualInput, product: RemoteMode.voiceModel.rawValue)
        hold.send(.level(0.82))
        XCTAssertEqual(mic.levels, [0.82])
        XCTAssertEqual(mic.status, .live)
        hold.send(.released)
        hold.send(.level(0.75))
        XCTAssertTrue(mic.levels.isEmpty)
        XCTAssertEqual(mic.level, 0)
        XCTAssertEqual(mic.status, .idle)
    }
    func testMeterOverridesOnlySiriAndBypassesTheVirtualInput() {
        let mode = RemoteMode.testMicrophone
        for trusted in [false, true] {
            for enabled in [false, true] {
                XCTAssertEqual(mode.microphoneDestination(enabled: enabled, trusted: trusted), .meter)
                XCTAssertNil(RemoteMode.testButtons.microphoneDestination(enabled: enabled, trusted: trusted))
                XCTAssertEqual(RemoteMode.normal.microphoneDestination(enabled: enabled, trusted: trusted),
                               enabled ? .virtualInput : nil)
            }
        }
        for input in Control.buttons {
            XCTAssertEqual(mode.sendsMapping(for: input), input != .siri)
            XCTAssertTrue(RemoteMode.normal.sendsMapping(for: input))
            XCTAssertFalse(RemoteMode.testButtons.sendsMapping(for: input))
        }
    }

    func testMeterOnlyMovesForCurrentHoldAndClearsOnReleaseOrFailure() {
        let first = Hold(), second = Hold()
        var holds = [first, second]
        let mic = SiriMicrophone { holds.removeFirst() }
        mic.edge(down: true, destination: .meter, product: RemoteMode.voiceModel.rawValue)
        XCTAssertEqual(first.destination, .meter)
        XCTAssertEqual(mic.status, .starting)
        XCTAssertEqual(mic.level, 0)
        first.send(.level(0.6))
        XCTAssertEqual(mic.status, .live)
        XCTAssertEqual(mic.level, 0.6)
        mic.edge(down: false, destination: .meter, product: RemoteMode.voiceModel.rawValue)
        XCTAssertEqual(mic.level, 0)
        XCTAssertEqual(mic.status, .idle)
        mic.edge(down: true, destination: .meter, product: RemoteMode.voiceModel.rawValue)
        XCTAssertEqual(mic.testFrames, 0)
        first.send(.level(0.8))
        XCTAssertEqual(mic.level, 0)
        second.send(.level(0.3))
        XCTAssertEqual(mic.testFrames, 1)
        second.send(.failed("No audio"))
        second.send(.level(0.2))
        XCTAssertEqual(mic.level, 0)
        XCTAssertEqual(mic.status, .failed("No audio"))
        mic.stop()
        XCTAssertEqual(mic.status, .idle)
    }

    func testLeavingMicrophonePanelDisarmsAndPreservesSettings() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("settings.json")
        let hold = Hold()
        let mic = SiriMicrophone { hold }
        let model = GlideModel(settingsURL: file)
        model.microphone = mic
        model.config.assign(Assignment(.key(KeyChord(61))), to: .siri)
        let saved = try Data(contentsOf: file)
        for end in [{ model.endMicrophoneTest() }, { model.windowVisible = false },
                    { model.editing = true }, { model.suspend() }] {
            model.windowVisible = true
            model.editing = false
            model.mode = .testMicrophone
            mic.edge(down: true, destination: .meter, product: RemoteMode.voiceModel.rawValue)
            hold.send(.level(0.7))
            end()
            XCTAssertEqual(mic.level, 0)
            XCTAssertTrue(mic.levels.isEmpty)
            XCTAssertEqual(mic.testFrames, 0)
            XCTAssertEqual(mic.status, .idle)
            XCTAssertEqual(model.mode, .normal)
            XCTAssertNil(model.config.microphoneEnabled)
            XCTAssertEqual(try Data(contentsOf: file), saved)
        }
        XCTAssertEqual(hold.stops, 4)
    }

    func testMeterDropsStaleLevelBeforeTransportTimeout() {
        let hold = Hold()
        let mic = SiriMicrophone { hold }
        mic.edge(down: true, destination: .meter, product: RemoteMode.voiceModel.rawValue)
        hold.send(.level(0.9))
        let cleared = expectation(description: "Missing frames return to silence")
        let observation = mic.$level.first(where: { $0 == 0 }).sink { _ in cleared.fulfill() }
        wait(for: [cleared], timeout: 1)
        observation.cancel()
        XCTAssertEqual(mic.level, 0)
        hold.send(.level(0.5))
        XCTAssertEqual(mic.level, 0.5)
        hold.send(.released)
        XCTAssertEqual(mic.level, 0)
    }

    func testDisabledInvalidOrUnsupportedNeverStarts() {
        let hold = Hold()
        let mic = SiriMicrophone { hold }
        mic.edge(down: true, destination: nil, product: RemoteMode.voiceModel.rawValue)
        mic.edge(down: true, destination: .virtualInput, product: nil)
        for model in RemoteModel.allCases where model != RemoteMode.voiceModel {
            XCTAssertNil(RemoteMode.testMicrophone.microphoneDestination(enabled: true, trusted: true, remote: model))
            mic.edge(down: true, destination: .meter, product: model.rawValue)
            mic.edge(down: true, destination: .virtualInput, product: model.rawValue)
        }
        mic.edge(down: false, destination: .virtualInput, product: RemoteMode.voiceModel.rawValue)
        XCTAssertEqual(hold.starts, 0)
        XCTAssertEqual(mic.status, .idle)
    }

    func testQuickReleaseAndDelayedCallbacksCannotReopen() {
        let first = Hold(), second = Hold()
        var holds = [first, second]
        let mic = SiriMicrophone { holds.removeFirst() }
        mic.edge(down: true, destination: .virtualInput, product: RemoteMode.voiceModel.rawValue)
        mic.edge(down: true, destination: .virtualInput, product: RemoteMode.voiceModel.rawValue)
        XCTAssertEqual(first.starts, 1)
        XCTAssertEqual(mic.status, .starting)
        mic.edge(down: false, destination: nil, product: nil)
        first.send(.live)
        XCTAssertEqual(first.stops, 1)
        XCTAssertEqual(mic.status, .idle)
        mic.edge(down: true, destination: .virtualInput, product: RemoteMode.voiceModel.rawValue)
        second.send(.live)
        first.send(.released)
        first.send(.failed("stale"))
        XCTAssertEqual(mic.status, .live)
        XCTAssertEqual(second.stops, 0)
        mic.stop()
        mic.stop()
        XCTAssertEqual(second.stops, 1)
        XCTAssertEqual(mic.status, .idle)
    }

    func testMeterTimeoutStaysVisibleUntilNextArmedPress() {
        let hold = Hold()
        let mic = SiriMicrophone { hold }
        let model = RemoteMode.voiceModel
        var report = RemoteReport(model: model)
        mic.onRelease = { _ = report.releaseSiri() }
        func receive(down: Bool) {
            let packet: [UInt8] = model.hasClickpad ? [0xfb, down ? 0x20 : 0, 0] : [0xfa, down ? 0x10 : 0]
            packet.withUnsafeBufferPointer { bytes in
                report.accept(bytes, id: UInt32(packet[0])) { control, down in
                    if control == .siri { mic.edge(down: down, destination: .meter, product: model.rawValue) }
                }
            }
        }
        receive(down: true)
        hold.send(.requested)
        hold.send(.failed("No Bluetooth audio"))
        for _ in 0..<200 { receive(down: true) }
        receive(down: false)
        XCTAssertEqual(hold.starts, 1)
        XCTAssertEqual(mic.status, .failed("No Bluetooth audio"))
        receive(down: true)
        XCTAssertEqual(hold.starts, 2)
        XCTAssertEqual(mic.status, .starting)
        hold.send(.requested)
        receive(down: false)
        XCTAssertEqual(mic.status, .failed("No audio received"))
    }

    func testEmptyMeterOnlyFailsAfterAcceptedRequestOnEitherReleasePath() {
        for requested in [false, true] {
            for inBand in [false, true] {
                let hold = Hold()
                let mic = SiriMicrophone { hold }
                var releases = 0
                mic.onRelease = { releases += 1 }
                mic.edge(down: true, destination: .meter, product: RemoteMode.voiceModel.rawValue)
                if requested { hold.send(.requested) }
                XCTAssertEqual(mic.requested, requested)
                XCTAssertEqual(mic.status, .starting)
                if inBand { hold.send(.released) }
                mic.edge(down: false, destination: .meter, product: RemoteMode.voiceModel.rawValue)
                hold.send(.requested)
                hold.send(.level(0.8))
                XCTAssertEqual(releases, inBand ? 1 : 0)
                XCTAssertEqual(hold.stops, 1)
                XCTAssertEqual(mic.status, requested ? .failed("No audio received") : .idle)
                XCTAssertEqual(mic.testFrames, 0)
                XCTAssertTrue(mic.levels.isEmpty)
            }
        }
    }

    func testEmptyReleaseKeepsLatestDiagnosisOnlyForThisPress() {
        for inBand in [false, true] {
            let first = Hold(), next = Hold()
            var holds = [first, next]
            let mic = SiriMicrophone { holds.removeFirst() }
            let product = RemoteMode.voiceModel.rawValue
            mic.edge(down: true, destination: .meter, product: product)
            first.send(.requested)
            first.send(.pending("No Bluetooth audio"))
            first.send(.pending("No A1513 stream"))
            XCTAssertEqual(mic.meterStatus, "Waiting for audio…")
            if inBand { first.send(.released) }
            mic.edge(down: false, destination: .meter, product: product)
            XCTAssertEqual(mic.meterStatus, "No A1513 stream")
            XCTAssertEqual(first.stops, 1)

            mic.edge(down: true, destination: .meter, product: product)
            next.send(.requested)
            first.send(.pending("A1513 sent no audio"))
            next.send(.released)
            XCTAssertEqual(mic.meterStatus, "No audio received")
        }
    }

    func testCleanupFailureAfterReleaseBlocksFurtherHoldsAndWarnsOnce() {
        let hold = Hold()
        let mic = SiriMicrophone { hold }
        var warnings = 0
        mic.onCleanupFailure = { warnings += 1 }
        mic.edge(down: true, destination: .meter, product: RemoteMode.voiceModel.rawValue)
        hold.send(.requested)
        hold.send(.released)
        hold.send(.cleanupFailed)
        hold.send(.cleanupFailed)
        XCTAssertEqual(warnings, 1)
        mic.stop()
        mic.edge(down: true, destination: .virtualInput, product: RemoteMode.voiceModel.rawValue)
        XCTAssertEqual(hold.starts, 1)
        XCTAssertEqual(mic.status, .failed("Check Bluetooth diagnostic settings"))
    }

    func testPendingDiagnosisDoesNotReplaceAudioOrFailAShortcut() {
        for destination in [MicrophoneDestination.meter, .virtualInput] {
            let hold = Hold()
            let mic = SiriMicrophone { hold }
            mic.onStreamLost = { XCTFail("A pending diagnosis must not cancel a shortcut") }
            mic.edge(down: true, destination: destination, product: RemoteMode.voiceModel.rawValue)
            hold.send(.requested)
            hold.send(.pending("No Bluetooth audio"))
            if destination == .meter {
                hold.send(.level(0))
                hold.send(.pending("No A1513 stream"))
                XCTAssertEqual(mic.status, .live)
            }
            hold.send(.released)
            XCTAssertEqual(mic.status, .idle)
            XCTAssertEqual(hold.stops, 1)
        }
    }

    func testWaveformRetainsOnlyRecentLevelsAndClearsOnNextPress() {
        let hold = Hold()
        let mic = SiriMicrophone { hold }
        mic.edge(down: true, destination: .meter, product: RemoteMode.voiceModel.rawValue)
        hold.send(.requested)
        let levels = (0..<100).map { Double($0) / 100 }
        for level in levels { hold.send(.level(level)) }
        hold.send(.released)
        XCTAssertEqual(mic.level, 0)
        XCTAssertEqual(mic.testFrames, 100)
        XCTAssertEqual(mic.levels, Array(levels.suffix(96)))
        mic.edge(down: true, destination: .meter, product: RemoteMode.voiceModel.rawValue)
        XCTAssertFalse(mic.requested)
        XCTAssertTrue(mic.levels.isEmpty)
        mic.edge(down: false, destination: .meter, product: RemoteMode.voiceModel.rawValue)
        XCTAssertEqual(mic.status, .idle)
    }

    func testStreamReleaseAndFailure() {
        let hold = Hold()
        let mic = SiriMicrophone { hold }
        var releases = 0
        mic.onRelease = { releases += 1 }
        mic.edge(down: true, destination: .virtualInput, product: RemoteMode.voiceModel.rawValue)
        hold.send(.live)
        hold.send(.released)
        hold.send(.released)
        XCTAssertEqual(releases, 1)
        XCTAssertEqual(hold.stops, 1)
        XCTAssertEqual(mic.status, .idle)
        mic.edge(down: true, destination: .virtualInput, product: RemoteMode.voiceModel.rawValue)
        hold.send(.failed("No audio"))
        XCTAssertEqual(hold.stops, 2)
        XCTAssertEqual(mic.status, .failed("No audio"))
        XCTAssertEqual(releases, 1, "A failed request must wait for a physical release")
    }

    func testOlderConfigurationDefaultsOffAndPreservesRightOption() throws {
        var settings = Configuration()
        let rightOption = Assignment(.key(KeyChord(61)))
        settings.assign(rightOption, to: .siri)
        let data = try JSONEncoder().encode(settings)
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("microphoneEnabled"))
        var decoded = try JSONDecoder().decode(Configuration.self, from: data)
        XCTAssertNil(decoded.microphoneEnabled)
        decoded.microphoneEnabled = true
        let updated = try JSONDecoder().decode(Configuration.self, from: JSONEncoder().encode(decoded))
        XCTAssertEqual(updated.microphoneEnabled, true)
        XCTAssertEqual(updated.assignment(.siri), rightOption)
    }

    func testVoiceEndResetsOnlySiriForTheNextPress() {
        var report = RemoteReport()
        var controls: [Control] = []
        func receive(_ mask: UInt8) {
            [0xFA, mask].withUnsafeBufferPointer { bytes in
                report.accept(bytes, id: 0xFA) { control, _ in controls.append(control) }
            }
        }
        receive(0x11)
        XCTAssertTrue(report.releaseSiri())
        XCTAssertFalse(report.releaseSiri())
        receive(0x01)
        receive(0x11)
        XCTAssertEqual(controls, [.tv, .siri, .siri])
    }

    func testDefaultSiriMappingDuringDictation() {
        var config = Configuration()
        config.microphoneEnabled = true
        XCTAssertEqual(config.assignment(.siri), Assignment.standard(.siri))
        config.microphoneEnabled = false
        XCTAssertEqual(config.assignment(.siri), Assignment.standard(.siri))
    }
}
