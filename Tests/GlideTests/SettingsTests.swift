import XCTest
import GlideCore
@testable import Glide

final class SettingsTests: XCTestCase {
    private var folder: URL!
    private var file: URL { folder.appendingPathComponent("settings.json") }

    override func setUp() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: folder.path) {
            try FileManager.default.removeItem(at: folder)
        }
    }

    func testOnlyRemoteControlsAreShown() {
        XCTAssertEqual(SectionTab.allCases, [.buttons, .pad, .test])
    }

    func testButtonMatchingSkipsChargingInterfaceAndNonButtonCollections() {
        for product in RemoteReport.products {
            XCTAssertEqual(RemoteReader.buttonProduct(vendor: 0x4C, product: product, page: 12, usage: 1,
                                                       transport: "Bluetooth Low Energy"), product)
            XCTAssertNil(RemoteReader.buttonProduct(vendor: 0x05AC, product: product, page: 12, usage: 1,
                                                     transport: "USB"))
            XCTAssertNil(RemoteReader.buttonProduct(vendor: 0x4C, product: product, page: 13, usage: 5,
                                                     transport: "Bluetooth"))
            XCTAssertNil(RemoteReader.buttonProduct(vendor: 0x4C, product: product, page: 12, usage: 4,
                                                     transport: "Bluetooth"))
        }
    }

    func testOfflineLayoutDoesNotInventAConnectionOrWriteSettings() {
        let model = GlideModel(settingsURL: file)
        XCTAssertEqual(model.previewGeneration, .first)
        for generation in RemoteGeneration.allCases {
            model.previewGeneration = generation
            XCTAssertNil(model.remoteModel)
            XCTAssertEqual(model.status, "Disconnected")
            XCTAssertEqual(model.hasClickpad, generation != .first)
            XCTAssertEqual(Control.menu.label(hasClickpad: model.hasClickpad), generation == .first ? "Menu" : "Back")
            XCTAssertEqual(Control.click.label(hasClickpad: model.hasClickpad), generation == .first ? "Trackpad click" : "Center")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }

    func testOldMicrophoneSettingDoesNotInterceptSiri() throws {
        var settings = Configuration()
        let rightOption = Assignment(.key(KeyChord(61)))
        settings.pad.tapToClick = true
        settings.assign(rightOption, to: .siri, app: "com.example.notes")
        settings.assign(Assignment(.none), to: .siri, app: "com.example.muted")
        let data = try JSONEncoder().encode(settings)
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        legacy["microphoneEnabled"] = true
        let bytes = try JSONSerialization.data(withJSONObject: legacy)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try bytes.write(to: file)

        let model = GlideModel(settingsURL: file)
        XCTAssertNil(model.issue)
        XCTAssertTrue(model.config.pad.tapToClick)
        XCTAssertEqual(model.config.assignment(.siri), .standard(.siri))
        XCTAssertEqual(model.config.assignment(.siri, app: "com.example.notes"), rightOption)
        XCTAssertEqual(model.config.assignment(.siri, app: "com.example.muted"), Assignment(.none))
        XCTAssertEqual(try Data(contentsOf: file), bytes)

        model.config.assign(rightOption, to: .siri)
        XCTAssertEqual(GlideModel(settingsURL: file).config.assignment(.siri), rightOption)
    }

    func testSavedMappingsSurviveReopening() {
        let a = GlideModel(settingsURL: file)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        a.config.addApp(id: "com.example.music", name: "Music")
        a.config.assign(Assignment(.key(KeyChord(36))), to: .siri, app: "com.example.music")
        a.config.pad.mode = .swipes
        a.config.holdSeconds = 0.8
        XCTAssertNil(a.issue)
        let b = GlideModel(settingsURL: file)
        XCTAssertNil(b.issue)
        XCTAssertEqual(a.config, b.config)
        XCTAssertEqual(b.config.assignment(.siri, app: "com.example.music").press, .key(KeyChord(36)))
        XCTAssertEqual(b.config.assignment(.siri), .standard(.siri))
    }

    func testBadSettingsArePreserved() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let bytes = Data("incomplete".utf8)
        try bytes.write(to: file)
        let model = GlideModel(settingsURL: file)
        XCTAssertNotNil(model.issue)
        model.config.holdSeconds = 0.8
        XCTAssertEqual(try Data(contentsOf: file), bytes)
    }
}
