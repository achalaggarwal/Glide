import XCTest
@testable import Glide

final class WiredRemoteTests: XCTestCase {
    func testOnlyLastFourSerialCharactersAreKept() {
        XCTAssertEqual(WiredRemote.suffix(of: "ABC1234X9z"), "4X9z")
        XCTAssertEqual(WiredRemote.suffix(of: "1234"), "1234")
    }

    func testInvalidOrMissingSerialYieldsNoHint() {
        XCTAssertNil(WiredRemote.suffix(of: nil))
        for invalid in ["", "ABC", "AB-1234", "1234 ", "12\n34", "ΔBCD1234", "ＡＢＣＤ"] {
            XCTAssertNil(WiredRemote.suffix(of: invalid))
        }
    }
}
