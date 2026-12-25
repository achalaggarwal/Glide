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
