import XCTest
@testable import Glide

final class RemoteBatteryTests: XCTestCase {
    private let device = RemoteIdentity(product: 614, identifier: "Remote-A")
    private let expected = RemoteBattery(percent: 52, charging: false)

    private func source(_ overrides: [String: Any] = [:]) -> [String: Any] {
        let accessory: [String: Any] = [
            "Type": "Accessory Source", "Product ID": 614, "Vendor ID": 76,
            "Accessory Identifier": "remote-a", "Is Present": true,
            "Current Capacity": 52, "Max Capacity": 100, "Is Charging": false
        ]
        return accessory.merging(overrides) { _, new in new }
    }

    func testClickpadRemoteBatteryMatchesOnlyTheConnectedModel() {
        for product in [0x0314, 0x0315, 0x0316] {
            let remote = RemoteIdentity(product: product, identifier: "Remote-A")
            let battery = source(["Product ID": product])
            XCTAssertEqual(RemoteBattery.match(remote, sources: [source(), battery]), expected)
            XCTAssertNil(RemoteBattery.match(remote, sources: [source()]))
        }
    }

    func testCaseInsensitiveIdentifierSelectsRightRemoteAmongSameModel() {
        let other = source(["Accessory Identifier": "Remote-B", "Current Capacity": 94])
        XCTAssertEqual(RemoteBattery.match(device, sources: [other, source()]), expected)
        XCTAssertNil(RemoteBattery.match(device, sources: [other]))
    }

    func testChargingAndCapacityScaleAreIndependent() {
        let charging = source(["Current Capacity": 15, "Max Capacity": 60, "Is Charging": true])
        XCTAssertEqual(RemoteBattery.match(device, sources: [charging]), RemoteBattery(percent: 25, charging: true))
        for boundary in [0, 100] {
            let battery = source(["Current Capacity": boundary])
            XCTAssertEqual(RemoteBattery.match(device, sources: [battery]),
                           RemoteBattery(percent: boundary, charging: false))
        }
    }

    func testWrongVendorProductOrDisconnectedSourceCannotMatchByIdentifier() {
        XCTAssertNil(RemoteBattery.match(device, sources: []))
        for invalid in [source(["Vendor ID": 999]), source(["Product ID": 621]), source(["Is Present": false])] {
            XCTAssertNil(RemoteBattery.match(device, sources: [invalid]))
        }
    }

    func testMissingOrInvalidCapacityDoesNotProduceAnEstimate() {
        for key in ["Current Capacity", "Max Capacity"] {
            var missing = source()
            missing.removeValue(forKey: key)
            XCTAssertNil(RemoteBattery.match(device, sources: [missing]), key)
            XCTAssertNil(RemoteBattery.match(device, sources: [source([key: "unknown"])]), key)
        }
        for (current, maximum) in [(-1, 100), (101, 100), (0, 0), (0, -1)] {
            let invalid = source(["Current Capacity": current, "Max Capacity": maximum])
            XCTAssertNil(RemoteBattery.match(device, sources: [invalid]))
        }
    }

    func testDuplicateExactIdentifiersAreAmbiguous() {
        let duplicate = source(["Accessory Identifier": "REMOTE-A", "Current Capacity": 18])
        XCTAssertNil(RemoteBattery.match(device, sources: [source(), duplicate]))
    }

    func testMissingIdentifierFallsBackOnlyToOneMatchingVendorAndProduct() {
        let anonymous = RemoteIdentity(product: 614, identifier: nil)
        let otherModel = source(["Product ID": 621])
        let otherVendor = source(["Vendor ID": 999])
        XCTAssertEqual(RemoteBattery.match(anonymous, sources: [otherModel, source(), otherVendor]), expected)
        XCTAssertNil(RemoteBattery.match(anonymous, sources: [source(), source(["Accessory Identifier": "remote-b"])]))

        var unnamed = source()
        unnamed.removeValue(forKey: "Accessory Identifier")
        XCTAssertEqual(RemoteBattery.match(device, sources: [unnamed]), expected)
        XCTAssertNil(RemoteBattery.match(device, sources: [unnamed, unnamed]))
    }
}
