import GlideMicIPC
import Security
import XCTest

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
}
