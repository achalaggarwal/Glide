import XCTest
@testable import Glide

final class RemoteReaderTests: XCTestCase {
    private final class Interface {}
    private typealias Recovery = RemoteRecovery<Interface>
    private let first = Interface()
    private let replacement = Interface()
    private var recovery = Recovery()

    override func setUp() {
        recovery.start()
    }

    func testExclusiveOpenFailureNeverReservesDeviceAndRetryIsBounded() {
        for delay in [0.25, 0.5, 1, 2, 4, Recovery.watchdog, Recovery.watchdog] {
            XCTAssertNil(recovery.acquire([first]) { _ in false })
            XCTAssertNil(recovery.selected)
            XCTAssertEqual(recovery.interval, delay)
        }
        XCTAssertTrue(recovery.acquire([first]) { _ in true } === first)
        XCTAssertEqual(recovery.interval, Recovery.watchdog)
        XCTAssertTrue(recovery.remove(first))
        recovery.failed()
        XCTAssertEqual(recovery.interval, 0.25)
    }

    func testNewMatchCanOpenImmediatelyWhileAnotherInterfaceIsBusy() {
        XCTAssertNil(recovery.acquire([first]) { _ in false })
        let attached = recovery.acquire([first, replacement]) { $0 === self.replacement }
        XCTAssertTrue(attached === replacement)
        XCTAssertTrue(recovery.selected === replacement)
        XCTAssertEqual(recovery.interval, Recovery.watchdog)
    }

    func testHotplugBeforeRemovalSkipsStaleInterfaceAndLateRemoval() {
        XCTAssertTrue(recovery.acquire([first]) { _ in true } === first)
        XCTAssertNil(recovery.acquire([first, replacement]) { _ in
            XCTFail("A second interface must not be opened while a selection is active")
            return true
        })
        XCTAssertTrue(recovery.remove(first))
        let attached = recovery.acquire([first, replacement], excluding: first) { _ in true }
        XCTAssertTrue(attached === replacement)
        XCTAssertFalse(recovery.remove(first))
        XCTAssertTrue(recovery.selected === replacement)
    }

    func testRemovalBeforeHotplugLeavesIdleWatchdogArmed() {
        XCTAssertTrue(recovery.acquire([first]) { _ in true } === first)
        XCTAssertTrue(recovery.remove(first))
        XCTAssertNil(recovery.acquire([first], excluding: first) { _ in true })
        XCTAssertNil(recovery.acquire([]) { _ in true })
        XCTAssertEqual(recovery.interval, Recovery.watchdog)
        XCTAssertTrue(recovery.acquire([replacement]) { _ in true } === replacement)
    }

    func testStopCancelsRetriesAndBlocksLateWorkUntilRestart() {
        recovery.failed()
        XCTAssertEqual(recovery.interval, 0.25)
        recovery.stop()
        recovery.failed()
        XCTAssertNil(recovery.interval)
        XCTAssertNil(recovery.acquire([first]) { _ in
            XCTFail("Stopped readers must ignore pending work")
            return true
        })
        recovery.start()
        XCTAssertEqual(recovery.interval, Recovery.watchdog)
        XCTAssertTrue(recovery.acquire([replacement]) { _ in true } === replacement)
        recovery.stop()
        XCTAssertNil(recovery.selected)
        XCTAssertNil(recovery.interval)
    }
}
