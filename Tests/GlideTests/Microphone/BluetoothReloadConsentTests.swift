import XCTest
@testable import Glide

final class BluetoothReloadConsentTests: XCTestCase {
    func testOnlyExplicitLocalConfirmationEnablesReload() throws {
        let name = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set(true, forKey: "a1513AudioOptIn")
        XCTAssertFalse(BluetoothReloadConsent.enabled(in: defaults))
        XCTAssertNil(defaults.object(forKey: BluetoothReloadConsent.key))
        for invalid in ["true", "yes", "unknown", ""] {
            defaults.set(invalid, forKey: BluetoothReloadConsent.key)
            XCTAssertFalse(BluetoothReloadConsent.enabled(in: defaults))
        }
        defaults.set(BluetoothReloadConsent.confirmed.rawValue, forKey: BluetoothReloadConsent.key)
        let reopened = try XCTUnwrap(UserDefaults(suiteName: name))
        XCTAssertTrue(BluetoothReloadConsent.enabled(in: reopened))
        reopened.set(BluetoothReloadConsent.off.rawValue, forKey: BluetoothReloadConsent.key)
        XCTAssertFalse(BluetoothReloadConsent.enabled(in: defaults))
        XCTAssertTrue(defaults.bool(forKey: "a1513AudioOptIn"))
    }

    func testReleaseAfterAnErrorAllowsChangingConsentWithoutLeavingTheMeter() {
        for status in [SiriMicrophone.Status.idle, .starting, .live, .failed("No audio received")] {
            XCTAssertFalse(BluetoothReloadConsent.canChange(siriHeld: true, status: status))
            XCTAssertEqual(BluetoothReloadConsent.canChange(siriHeld: false, status: status),
                           status == .idle || status == .failed("No audio received"))
        }
    }
}
