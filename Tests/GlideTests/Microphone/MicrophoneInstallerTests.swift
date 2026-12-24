import CryptoKit
import XCTest
@testable import Glide

final class MicrophoneInstallerTests: XCTestCase {
    func testSetupRoutesFreshInstallUpgradeRepairAndDelayedDeviceDiscovery() {
        func step(tools: Bool = true, helper: Bool = false, driver: Bool = false,
                  input: Bool = false, bundled: Bool = true) -> MicrophoneSetupStep {
            .init(packetLogger: tools, matchingHelper: helper,
                  driverInstalled: driver, input: input, bundled: bundled)
        }
        XCTAssertEqual(step(tools: false), .getTools)
        XCTAssertEqual(step(), .install)
        XCTAssertEqual(step(driver: true, input: true), .install, "Older helper")
        XCTAssertEqual(step(helper: true, input: true), .install, "Missing driver")
        XCTAssertEqual(step(bundled: false), .repair)
        XCTAssertEqual(step(helper: true, driver: true, bundled: false), .waitForInput)
        XCTAssertEqual(step(helper: true, driver: true, input: true, bundled: false), .ready)
    }

    func testInstallerStagingPreservesBytesAndRejectsReplacementOrSymlink() throws {
        let manager = FileManager.default
        let folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try manager.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: folder) }
        let source = folder.appendingPathComponent("Glide.pkg")
        let bytes = Data("Synthetic package test".utf8)
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        let installer = MicrophoneInstaller(source: source, digest: digest)
        XCTAssertThrowsError(try installer.stage())
        try bytes.write(to: source)
        let staged = try installer.stage()
        let privateFolder = staged.deletingLastPathComponent()
        defer { try? manager.removeItem(at: privateFolder) }
        XCTAssertNotEqual(privateFolder.path, folder.path)
        let attributes = try manager.attributesOfItem(atPath: privateFolder.path)
        XCTAssertEqual(attributes[.posixPermissions] as? Int, 0o700)
        try Data("different".utf8).write(to: source)
        XCTAssertThrowsError(try installer.stage())
        XCTAssertEqual(try Data(contentsOf: staged), bytes)
        try manager.removeItem(at: source)
        try manager.createSymbolicLink(at: source, withDestinationURL: staged)
        XCTAssertThrowsError(try installer.stage())
    }
}
