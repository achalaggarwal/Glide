import Foundation
import XCTest
@testable import GlideMicHelper

/// Exercise the same transaction and lifetime pipe without touching Bluetooth
/// or the system preference domain, including when tests run as an admin.
final class MeterWindowTests: XCTestCase {
    private var settings: [String: Any] = [:]
    private var events: [String] = []
    private var failActivationSync = false
    private var rejectCleanup = false

    private var window: MeterDiagnostics {
        MeterDiagnostics(read: { self.settings }, write: { value in
            self.events.append(value == nil ? "remove" : "set")
            if self.rejectCleanup && value == nil { return false }
            self.settings["HCITraces"] = value
            return value == nil || !self.failActivationSync
        })
    }

    func testOnlyLiveWhileHeld() {
        let result = window.run {
            XCTAssertEqual(settings.count, 1)
            XCTAssertEqual(settings["HCITraces"] as? [String: Bool],
                           ["StackDebugEnabled": true, "HCILiveTraces": true, "HCIFileTraces": false])
            events.append("hold")
            return .ready
        }
        XCTAssertEqual(result, .ready)
        XCTAssertEqual(events, ["set", "hold", "remove"])
        XCTAssertTrue(settings.isEmpty)
    }

    func testExistingDiagnosticsAreNeverAdoptedOrOverwritten() {
        for key in ["HCITraces", "Other"] {
            settings = [key: MeterDiagnostics.live]
            XCTAssertEqual(window.run { XCTFail("Must refuse"); return .ready }, .busy)
            XCTAssertEqual(settings[key] as? [String: Bool], MeterDiagnostics.live)
            XCTAssertTrue(events.isEmpty)
        }
    }

    private var target: BluetoothReload {
        let original = BluetoothReload.Identity(pid: 123, seconds: 10, microseconds: 3)
        return BluetoothReload(original: original, current: { original }) {
            self.events.append("reload")
            return true
        }
    }

    func testReloadIsOptInAndBoundToOneHoldIncludingTimeout() {
        for outcome in [MeterDiagnostics.Result.ready, .expired, .unavailable] {
            events = []
            let result = window.run(pin: { self.events.append("pin"); return self.target }) {
                events.append("hold")
                return outcome
            }
            XCTAssertEqual(result, outcome)
            XCTAssertEqual(events, ["pin", "set", "reload", "hold", "remove", "reload"])
            XCTAssertTrue(settings.isEmpty)
        }
    }

    func testBusyOrUnverifiedServiceLeavesSettingsAlone() {
        settings["Other"] = true
        XCTAssertEqual(window.run(pin: { XCTFail("Unexpected lookup"); return nil }) { .ready }, .busy)
        settings = [:]
        XCTAssertEqual(window.run(pin: { nil }) { XCTFail("Unexpected hold"); return .ready }, .reloadUnavailable)
        XCTAssertTrue(events.isEmpty)
    }

    func testGuardRefusalsAreDistinctAndNeverWriteDiagnostics() {
        let cases: [(BluetoothReload.Refusal, MeterDiagnostics.Result)] = [
            (.service, .serviceMissing), (.state, .unsafeState),
            (.recentStart, .recentStart),
            (.identity, .unverifiedService), (.unsupported, .unsupported)
        ]
        for (failure, expected) in cases {
            XCTAssertEqual(window.run(pin: { throw failure }) { XCTFail(); return .ready }, expected)
        }
        XCTAssertTrue(events.isEmpty)
        XCTAssertTrue(settings.isEmpty)
    }

    func testNeverOverwritesChangesDuringServiceVerification() {
        XCTAssertEqual(window.run(pin: {
            self.settings["Other"] = true
            return self.target
        }) { XCTFail("Unexpected hold"); return .ready }, .busy)
        XCTAssertEqual(settings["Other"] as? Bool, true)
        XCTAssertTrue(events.isEmpty)
    }

    func testFailedReloadRollsBackWithoutRetry() {
        let original = target.original
        let unavailable = BluetoothReload(original: original, current: { original }) {
            self.events.append("denied")
            return false
        }
        XCTAssertEqual(window.run(pin: { unavailable }) { XCTFail("Must refuse"); return .ready }, .reloadUnavailable)
        XCTAssertTrue(settings.isEmpty)
        XCTAssertEqual(events, ["set", "denied", "remove"])
    }

    func testReleaseDuringServiceVerificationPreventsWriteAndReload() throws {
        let client = MicrophoneClient(uid: 501) { 501 }
        XCTAssertTrue(client.claim(.hold))
        let lifetime = try XCTUnwrap(client.beginDiagnostics())
        XCTAssertNil(client.beginDiagnostics())
        let descriptor = lifetime.pipe.fileHandleForReading.fileDescriptor
        let deadline = DispatchTime.now() + 1
        XCTAssertTrue(MeterWindow.mayActivate(descriptor: descriptor, deadline: deadline))
        XCTAssertFalse(MeterWindow.mayActivate(descriptor: descriptor, deadline: .now()))
        let result = window.run(pin: {
            client.close()
            return self.target
        }, mayActivate: {
            MeterWindow.mayActivate(descriptor: descriptor, deadline: deadline)
        }) { XCTFail("Unexpected hold"); return .ready }
        XCTAssertEqual(result, .unavailable)
        XCTAssertFalse(lifetime.beginReading())
        XCTAssertNil(client.beginDiagnostics())
        XCTAssertTrue(events.isEmpty)
    }

    func testReleaseOrDisconnectWaitsForReaderExitWithAndWithoutReload() throws {
        try checkDiagnosticsCleanup(reloadBluetooth: false)
        events = []
        try checkDiagnosticsCleanup(reloadBluetooth: true)
    }

    private func checkDiagnosticsCleanup(reloadBluetooth: Bool) throws {
        let client = MicrophoneClient(uid: 501) { 501 }
        XCTAssertTrue(client.claim(.hold))
        let lifetime = try XCTUnwrap(client.beginDiagnostics())
        let capture = MeterWindow(lifetime: lifetime, reloadBluetooth: reloadBluetooth)
        let descriptor = lifetime.pipe.fileHandleForReading.fileDescriptor
        let deadline = DispatchTime.now() + 1
        let result = window.run(pin: reloadBluetooth ? { self.target } : nil) {
            XCTAssertTrue(capture.readerLifetime.beginReading())
            client.close()
            client.close()
            XCTAssertFalse(client.authorized)
            XCTAssertFalse(lifetime.closedCleanly)
            XCTAssertTrue(MeterWindow.mayActivate(descriptor: descriptor, deadline: deadline))
            events.append("reader exited")
            capture.readerLifetime.readerExited()
            lifetime.cancel()
            return MeterWindow.waitForEnd(descriptor: descriptor, deadline: deadline)
        }
        XCTAssertEqual(result, .ready)
        XCTAssertTrue(lifetime.closedCleanly)
        XCTAssertEqual(events, reloadBluetooth ? ["set", "reload", "reader exited", "remove", "reload"]
                                               : ["set", "reader exited", "remove"])
        XCTAssertTrue(settings.isEmpty)
    }

    func testUnexpectedReaderExitOrFailedLaunchClosesPipeImmediately() {
        let lifetime = DiagnosticsLifetime()
        XCTAssertTrue(lifetime.beginReading())
        lifetime.readerExited()
        lifetime.cancel()
        let descriptor = lifetime.pipe.fileHandleForReading.fileDescriptor
        XCTAssertFalse(MeterWindow.mayActivate(descriptor: descriptor, deadline: .now() + 1))
        XCTAssertTrue(lifetime.closedCleanly)
        XCTAssertFalse(lifetime.beginReading())
    }

    func testStuckReaderCannotHoldDiagnosticsOrReportCleanShutdown() {
        let lifetime = DiagnosticsLifetime(grace: .milliseconds(10))
        let descriptor = lifetime.pipe.fileHandleForReading.fileDescriptor
        XCTAssertTrue(lifetime.beginReading())
        lifetime.cancel()
        lifetime.cancel()
        XCTAssertEqual(MeterWindow.waitForEnd(descriptor: descriptor, deadline: .now() + 1), .ready)
        lifetime.readerExited()
        XCTAssertFalse(lifetime.closedCleanly)
    }

    func testReleaseDuringSyncRemovesPreferenceWithoutReload() {
        let result = window.run(pin: { self.target }, mayActivate: { self.settings.isEmpty }) {
            XCTFail("Unexpected hold")
            return .ready
        }
        XCTAssertEqual(result, .unavailable)
        XCTAssertEqual(events, ["set", "remove"])
        XCTAssertTrue(settings.isEmpty)
    }

    func testNeverReloadReplacementOnCleanup() {
        let original = target.original
        var current: BluetoothReload.Identity? = original
        let pinned = BluetoothReload(original: original, current: { current }, request: target.request)
        let result = window.run(pin: { pinned }) {
            current = .init(pid: 124, seconds: 100, microseconds: 8)
            return .ready
        }
        XCTAssertEqual(result, .cleanupFailed)
        XCTAssertTrue(settings.isEmpty)
        XCTAssertEqual(events, ["set", "reload", "remove"])
    }

    func testNoReloadAfterUnverifiedWriteOrConcurrentChange() {
        failActivationSync = true
        XCTAssertEqual(window.run(pin: { self.target }) { .ready }, .unavailable)
        XCTAssertEqual(events, ["set", "remove"])
        events = []
        failActivationSync = false
        XCTAssertEqual(window.run(pin: { self.target }) {
            settings["Other"] = true
            return .ready
        }, .cleanupFailed)
        XCTAssertEqual(events, ["set", "reload", "remove"])
        XCTAssertEqual(settings["Other"] as? Bool, true)
    }

    func testFailedActivationRollsBackBeforeReporting() {
        failActivationSync = true
        XCTAssertEqual(window.run { XCTFail("Must not capture"); return .ready }, .unavailable)
        XCTAssertTrue(settings.isEmpty)
        XCTAssertEqual(events, ["set", "remove"])
    }

    func testMissingReadbackDoesNotStartOrRetry() {
        let ignored = MeterDiagnostics(read: { [:] }, write: { _ in
            self.events.append("set")
            return true
        })
        XCTAssertEqual(ignored.run { XCTFail("Must not capture"); return .ready }, .unavailable)
        XCTAssertEqual(events, ["set"])
    }

    func testDoesNotAdoptAnExternallyRestoredSettingAfterMissingReadback() {
        var reads = 0
        let replaced = MeterDiagnostics(read: {
            reads += 1
            return reads < 3 ? [:] : [MeterDiagnostics.key: MeterDiagnostics.live]
        }, write: { value in
            XCTAssertNotNil(value)
            return true
        })
        XCTAssertEqual(replaced.run { XCTFail("Unexpected hold"); return .ready }, .cleanupFailed)
    }

    func testDoesNotClobberConcurrentSettings() {
        XCTAssertEqual(window.run { settings["Other"] = "external"; return .expired }, .expired)
        XCTAssertEqual(settings.count, 1)
        XCTAssertEqual(settings["Other"] as? String, "external")
        settings = [:]
        XCTAssertEqual(window.run {
            settings["HCITraces"] = ["HCILiveTraces": false]
            return .ready
        }, .cleanupFailed)
        XCTAssertEqual(settings["HCITraces"] as? [String: Bool], ["HCILiveTraces": false])
    }

    func testDoesNotRemoveNumericallyEquivalentForeignValues() {
        let replacements = MeterDiagnostics.live.mapValues { $0 ? 1 : 0 }
        XCTAssertEqual(window.run(pin: { self.target }) {
            settings[MeterDiagnostics.key] = replacements
            return .ready
        }, .cleanupFailed)
        XCTAssertEqual(settings[MeterDiagnostics.key] as? [String: Int], replacements)
        XCTAssertEqual(events, ["set", "reload"])
    }

    func testCleanupFailureIsDistinctFromTimeout() {
        rejectCleanup = true
        XCTAssertEqual(window.run { .expired }, .cleanupFailed)
    }

    func testParentLossRestoresSettings() throws {
        let pipe = Pipe()
        let descriptor = pipe.fileHandleForReading.fileDescriptor
        try pipe.fileHandleForWriting.close()
        XCTAssertEqual(window.run {
            MeterWindow.waitForEnd(descriptor: descriptor, deadline: .now() + 1)
        }, .ready)
        XCTAssertTrue(settings.isEmpty)
    }

    func testStalledParentCannotExtendDeadline() {
        let pipe = Pipe()
        XCTAssertEqual(window.run {
            MeterWindow.waitForEnd(descriptor: pipe.fileHandleForReading.fileDescriptor, deadline: .now() + 0.015)
        }, .expired)
        XCTAssertTrue(settings.isEmpty)
    }
}
