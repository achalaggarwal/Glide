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

    func testFourthGenerationPairingMatchesBluetoothButtonInterface() throws {
        // Synthetic pairing data with the A3592 product ID observed on macOS 27.3.
        var record = advertisement
        record[5] = 0x16
        let id = UUID()
        var scan = RemotePairing.Scan()
        _ = scan.observe(id: id, data: record, connectable: true, at: .now)
        let expected = try XCTUnwrap(scan.select(id, at: .now)?.advertisement.model)
        XCTAssertEqual(expected, .a3592)
        let product = try XCTUnwrap(RemoteReader.buttonProduct(vendor: 0x004C, product: 0x0316,
                                                              page: 12, usage: 1, transport: "Bluetooth Low Energy"))
        let remote = try XCTUnwrap(RemoteModel(rawValue: product))
        XCTAssertEqual(Buttons(remote: remote, expected: expected, hasError: false), .connected)
        XCTAssertEqual(Buttons(remote: .a2854, expected: expected, hasError: false), .other(.a2854))
    }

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
        XCTAssertEqual(connecting.timeout?.seconds, 30)
        XCTAssertEqual(connecting.timeout?.result, .connectionTimedOut(.a2540))
        XCTAssertNotEqual(connecting.timeout?.result, connecting.failure(nil))
        XCTAssertEqual(linked.timeout?.result, .noButtons(.a2540))
        XCTAssertFalse(connecting.canSelect)
        XCTAssertFalse(linked.canSelect)
    }

    func testDuplicateRecordsRefreshAvailabilityButPartialResponsesDoNot() throws {
        var scan = RemotePairing.Scan()
        let id = UUID()
        let start = ContinuousClock.now
        let seen = try XCTUnwrap(scan.observe(id: id, data: advertisement, connectable: true, at: start))
        XCTAssertEqual(scan.observe(id: id, data: advertisement, connectable: true, at: start + .seconds(4)), seen)
        XCTAssertEqual(scan.observe(id: id, data: nil, connectable: true, at: start + .seconds(8)), seen)
        scan.expire(at: start + .seconds(8))
        XCTAssertEqual(scan.candidates, [seen])
        XCTAssertNil(scan.select(id, at: start + .seconds(9)))
        XCTAssertTrue(scan.candidates.isEmpty)
        XCTAssertNil(scan.observe(id: id, data: nil, connectable: true, at: start + .seconds(10)))
    }

    func testStaleSightingsCannotSupplyMissingConnectabilityOrModel() throws {
        var scan = RemotePairing.Scan()
        let id = UUID()
        let start = ContinuousClock.now
        _ = scan.observe(id: id, data: advertisement, connectable: true, at: start)
        let later = start + .seconds(10)
        XCTAssertNil(scan.observe(id: id, data: nil, connectable: true, at: later))
        let record = try XCTUnwrap(scan.observe(id: id, data: advertisement, connectable: nil, at: later))
        XCTAssertFalse(record.canConnect)
        XCTAssertNil(scan.select(id, at: later))
    }

    func testSelectionUsesOnlyMostRecentPeripheralForSamePairingIdentity() throws {
        var scan = RemotePairing.Scan()
        let first = UUID(), next = UUID()
        let start = ContinuousClock.now
        _ = scan.observe(id: first, data: advertisement, connectable: true, at: start)
        let latest = try XCTUnwrap(scan.observe(id: next, data: advertisement, connectable: true, at: start))
        XCTAssertEqual(scan.candidates, [latest])
        XCTAssertNil(scan.select(first, at: start))
        XCTAssertEqual(scan.select(next, at: start), latest)
    }

    func testOneRetryRequiresNewIdentifierSameRemoteAndConnectableAdvertisement() throws {
        var scan = RemotePairing.Scan()
        let first = UUID(), next = UUID()
        let start = ContinuousClock.now
        let original = try XCTUnwrap(scan.observe(id: first, data: advertisement, connectable: true, at: start))
        XCTAssertFalse(scan.acceptReplacement(original))
        XCTAssertEqual(scan.select(first, at: start), original)
        XCTAssertFalse(scan.acceptReplacement(original))
        var collision = advertisement
        collision[8] ^= 1
        let other = try XCTUnwrap(Candidate(id: UUID(), data: collision, connectable: true, previous: nil))
        XCTAssertEqual(other.advertisement.addressSuffix, original.advertisement.addressSuffix)
        XCTAssertNil(scan.observe(id: other.id, data: collision, connectable: true, at: start))
        XCTAssertFalse(scan.acceptReplacement(other))
        let partial = try XCTUnwrap(scan.observe(id: next, data: advertisement, connectable: false, at: start))
        XCTAssertFalse(scan.acceptReplacement(partial))
        let fresh = try XCTUnwrap(scan.observe(id: next, data: nil, connectable: true, at: start + .seconds(1)))
        XCTAssertTrue(scan.acceptReplacement(fresh))
        XCTAssertNil(scan.retryTarget)
        XCTAssertFalse(scan.acceptReplacement(original))
    }

    func testNoAutomaticRetryForFirstGenerationOrCancelledSearch() throws {
        var scan = RemotePairing.Scan()
        let id = UUID()
        let firstGeneration = Data([0x4C, 0, 0x8A, 7, 0x66, 2, 1, 2, 3, 4, 5])
        _ = scan.observe(id: id, data: firstGeneration, connectable: true, at: .now)
        XCTAssertNotNil(scan.select(id, at: .now))
        XCTAssertNil(scan.retryTarget)
        _ = scan.observe(id: id, data: advertisement, connectable: true, at: .now)
        XCTAssertNotNil(scan.select(id, at: .now))
        let late = try XCTUnwrap(scan.observe(id: UUID(), data: advertisement, connectable: true, at: .now))
        scan = RemotePairing.Scan()
        XCTAssertFalse(scan.acceptReplacement(late))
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
