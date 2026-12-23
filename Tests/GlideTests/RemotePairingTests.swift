import CoreBluetooth
import XCTest
import GlideCore
@testable import Glide

final class RemotePairingTests: XCTestCase {
    private typealias Candidate = RemotePairing.Candidate
    private typealias Phase = RemotePairing.Phase
    private typealias Buttons = PairRemoteView.ButtonStatus
    private typealias Step = AppleTVGuide.Step

    // Second-generation manufacturer record with an invented address.
    private let advertisement = Data([0x4C, 0, 7, 13, 2, 0x14, 3, 2, 0, 1, 2, 3, 4, 5, 81, 82, 83])

    func testAppleTVGuideWaitsFromReleaseThenRequiresFindRemote() {
        let start = Date(timeIntervalSinceReferenceDate: 100)
        let release = start.addingTimeInterval(30)
        let reset = Step.unplug.next(at: start)
        XCTAssertEqual(reset, .reset)
        let waiting = reset.next(at: release)
        XCTAssertEqual(waiting.secondsRemaining(at: release), 10)
        XCTAssertEqual(waiting.secondsRemaining(at: release.addingTimeInterval(9.9)), 1)
        XCTAssertEqual(waiting.next(at: release.addingTimeInterval(9.9)), waiting)
        XCTAssertEqual(waiting.next(at: release.addingTimeInterval(10)), .ready)
        XCTAssertEqual(waiting.next(at: release.addingTimeInterval(60)), .ready)
        XCTAssertEqual(Step.ready.next(at: release.addingTimeInterval(60)), .pairing)
    }

    func testBackingOutOfRestartReturnsToResetAndRestartsTheWaitOnRelease() throws {
        let release = Date(timeIntervalSinceReferenceDate: 100)
        let waiting = Step.reset.next(at: release)
        let reset = try XCTUnwrap(waiting.previous)
        XCTAssertEqual(reset, .reset)
        XCTAssertEqual(Step.ready.previous, reset)
        let retry = reset.next(at: release.addingTimeInterval(8))
        XCTAssertEqual(retry.secondsRemaining(at: release.addingTimeInterval(10)), 8)
        XCTAssertEqual(reset.previous, .unplug)
        XCTAssertNil(Step.unplug.previous)
    }

    func testPermissionDoesNotConsumeTheSearchInterval() {
        XCTAssertNil(Phase.preparing.timeout)
        XCTAssertEqual(Phase.scanning.timeout?.seconds, 45)
        XCTAssertEqual(Phase.scanning.timeout?.result, .finished)
        XCTAssertTrue(Phase.finished.canSelect)
        XCTAssertNil(Phase.finished.timeout)
        XCTAssertFalse(Phase.settings.canSelect)
    }

    func testTimeoutBeforeAndAfterTheBluetoothLinkAreDifferent() {
        let connecting = Phase.connecting(.a2540)
        let linked = Phase.waitingForButtons(.a2540)
        XCTAssertEqual(connecting.timeout?.result, .connectionFailed(.a2540))
        XCTAssertEqual(linked.timeout?.result, .noButtons(.a2540))
        XCTAssertFalse(connecting.canSelect)
        XCTAssertFalse(linked.canSelect)
    }

    func testOnlyAnExplicitBluetoothErrorIndicatesLostPairing() {
        let removed = CBError(.peerRemovedPairingInformation)
        let connecting = Phase.connecting(.a2540)
        let linked = Phase.waitingForButtons(.a2540)
        XCTAssertEqual(connecting.failure(removed), .pairingRemoved(.a2540))
        XCTAssertEqual(linked.failure(removed), .pairingRemoved(.a2540))
        XCTAssertEqual(connecting.failure(CBError(.connectionTimeout)), .connectionFailed(.a2540))
        XCTAssertEqual(linked.failure(nil), .disconnected(.a2540))
        XCTAssertNil(Phase.finished.failure(removed))
    }

    func testNewlyAvailableRemoteCanBeSelectedAfterAnInitialPartialRecord() throws {
        let id = UUID()
        let seen = try XCTUnwrap(Candidate(id: id, data: advertisement, connectable: nil, previous: nil))
        XCTAssertEqual(seen.advertisement.model, .a2540)
        XCTAssertFalse(seen.canConnect)
        let available = try XCTUnwrap(Candidate(id: id, data: nil, connectable: true, previous: seen))
        XCTAssertTrue(available.canConnect)
        XCTAssertEqual(Candidate(id: id, data: advertisement, connectable: nil, previous: available), available)
        let inactive = try XCTUnwrap(Candidate(id: id, data: advertisement, connectable: false, previous: available))
        XCTAssertFalse(inactive.canConnect)
        XCTAssertEqual(Candidate(id: id, data: advertisement, connectable: true, previous: inactive), available)
    }

    func testUnrelatedPeripheralCannotInheritARecognizedRecord() throws {
        let id = UUID()
        let seen = try XCTUnwrap(Candidate(id: id, data: advertisement, connectable: true, previous: nil))
        XCTAssertNil(Candidate(id: UUID(), data: nil, connectable: true, previous: seen))
        XCTAssertNil(Candidate(id: id, data: Data([0x4C, 0, 7]), connectable: true, previous: seen))
        XCTAssertNil(Candidate(id: id, data: nil, connectable: true, previous: nil))
    }

    func testButtonInterfaceMustMatchAndOpenBeforeDismissing() {
        XCTAssertEqual(Buttons(remote: nil, expected: .a2540, hasError: false), .waiting)
        XCTAssertEqual(Buttons(remote: .a1513, expected: .a2540, hasError: false), .other(.a1513))
        XCTAssertEqual(Buttons(remote: .a2540, expected: .a2540, hasError: true), .blocked)
        XCTAssertEqual(Buttons(remote: .a2540, expected: .a2540, hasError: false), .connected)
        XCTAssertEqual(Buttons(remote: .a1962, expected: nil, hasError: false), .connected)
    }
}
