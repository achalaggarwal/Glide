import GlideMicIPC
import Security
import XCTest
@testable import GlideMicHelper

final class ClientRequirementTests: XCTestCase {
    private let arm = String(repeating: "a1", count: 20)
    private let intel = String(repeating: "f9", count: 20)

    func testOnlyBundledSlicesAreAccepted() throws {
        let requirement = try XCTUnwrap(MicrophoneIPC.clientRequirement(for: [arm, intel]))
        XCTAssertEqual(requirement, "cdhash H\"\(arm)\" or cdhash H\"\(intel)\"")
        var parsed: SecRequirement?
        XCTAssertEqual(SecRequirementCreateWithString(requirement as CFString, [], &parsed), errSecSuccess)
    }

    func testMalformedPinsFailClosed() {
        for hashes in [[], [arm], [arm, arm], [arm, intel, arm], [arm, ""],
                       [arm, String(intel.dropLast())], [arm, intel + "f"],
                       [arm, String(repeating: "g", count: 40)], [arm.uppercased(), intel],
                       [arm, "abc\" or true or cdhash H\"123456789012345"]] {
            XCTAssertNil(MicrophoneIPC.clientRequirement(for: hashes))
        }
    }

    func testOnlyCurrentConsoleUserCanContinueSetupOrReceiveAudio() {
        var owner: uid_t? = 501
        let client = MicrophoneClient(uid: 501) { owner }
        XCTAssertTrue(client.authorized)
        XCTAssertTrue(client.claim(.hold))
        owner = 502
        XCTAssertFalse(client.authorized)
        owner = nil
        XCTAssertFalse(client.authorized)
        XCTAssertFalse(MicrophoneClient(uid: 0) { 0 }.authorized)
        client.close()
        owner = 501
        XCTAssertFalse(client.authorized)
    }

    func testOnlyOriginalCaptureConnectionCanAcknowledgeCleanup() {
        let original = MicrophoneClient(uid: 501) { 501 }
        XCTAssertTrue(original.claim(.hold))
        XCTAssertFalse(original.claim(.restart))
        original.close()
        XCTAssertTrue(original.receivedHold)
        XCTAssertFalse(original.claim(.hold))

        let reconnected = MicrophoneClient(uid: 501) { 501 }
        reconnected.close()
        XCTAssertFalse(reconnected.receivedHold)
        XCTAssertFalse(reconnected.claim(.hold))

        let restart = MicrophoneClient(uid: 501) { 501 }
        XCTAssertTrue(restart.claim(.restart))
        XCTAssertFalse(restart.claim(.hold))
        XCTAssertFalse(restart.receivedHold)
    }
}
