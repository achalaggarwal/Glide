import CryptoKit
import XCTest
@testable import Glide

final class MicrophoneInstallerTests: XCTestCase {
    func testDiagnosticsRequireAReplyFromTheRunningHelper() {
        XCTAssertTrue(GlideApp.helperResponds { reply in reply(true) })
        XCTAssertFalse(GlideApp.helperResponds { reply in reply(false) })
        var lateReply: ((Bool) -> Void)?
        XCTAssertFalse(GlideApp.helperResponds(timeout: .milliseconds(10)) { lateReply = $0 })
        lateReply?(true)
    }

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

    func testCacheRequiresThisClientAndWellFormedManifest() throws {
        let arm = String(repeating: "b", count: 40)
        let intel = String(repeating: "a", count: 40)
        let digest = String(repeating: "89abcdef", count: 8)
        func verify(_ hashes: [String], _ expected: String, for client: String) throws -> String? {
            let bytes = try PropertyListSerialization.data(fromPropertyList: ["SHA256": expected, "ClientHashes": hashes],
                                                           format: .xml, options: 0)
            return MicrophoneInstaller.validatedDigest(bytes, clientHash: client)
        }
        for hash in [arm, intel] {
            XCTAssertEqual(try verify([arm, intel], digest, for: hash), digest)
            XCTAssertNil(try verify([hash, hash], digest, for: hash))
            XCTAssertNil(try verify([hash], digest, for: hash))
        }
        XCTAssertNil(try verify([arm, intel], digest, for: String(repeating: "f", count: 40)))
        XCTAssertNil(try verify([arm, intel], digest + "a", for: arm))
        XCTAssertNil(try verify([arm, intel], String(repeating: "?", count: 64), for: arm))
        XCTAssertNil(MicrophoneInstaller.validatedDigest(Data(), clientHash: arm))
    }

    func testUninstallerHasItsOwnDigestAndName() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("fixture.pkg")
        let bytes = Data("synthetic removal".utf8)
        try bytes.write(to: file)
        let digest = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        let staged = try MicrophoneInstaller(source: file, digest: digest, action: .uninstall).stage()
        defer { try? FileManager.default.removeItem(at: staged.deletingLastPathComponent()) }
        XCTAssertEqual(staged.lastPathComponent, "Uninstall Glide Microphone.pkg")
        XCTAssertNotEqual(MicrophoneInstaller.Action.install.key, MicrophoneInstaller.Action.uninstall.key)
        XCTAssertThrowsError(try MicrophoneInstaller(source: file, digest: "invalid", action: .uninstall).stage())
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
