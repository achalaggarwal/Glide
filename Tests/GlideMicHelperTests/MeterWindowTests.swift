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
