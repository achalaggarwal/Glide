import AppKit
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

    func testBuildIdentityAndSections() {
        XCTAssertEqual(GlideApp.title, "Glide")
        XCTAssertEqual(SectionTab.initial, .buttons)
        XCTAssertEqual(RemoteReader.products, RemoteReport.products)
        XCTAssertEqual(SectionTab.allCases, [.buttons, .pad, .microphone, .test])
    }

    func testHelpUsesRunningBundleVersionAndBuild() {
        let info = ["CFBundleShortVersionString": "1.2.3", "CFBundleVersion": "42"]
        XCTAssertEqual(GlideApp.versionLabel(info: info), "Glide 1.2.3 (build 42)")
        XCTAssertEqual(GlideApp.versionLabel(info: ["CFBundleShortVersionString": "1.2.3"]), "Glide 1.2.3")
        XCTAssertEqual(GlideApp.versionLabel(info: ["CFBundleVersion": "42"]), "Glide (build 42)")
        XCTAssertEqual(GlideApp.versionLabel(info: nil), "Glide (development)")
    }

    func testHelpCopiesAnUnquotedPathForTheOpenAction() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        XCTAssertTrue(GlideHelp.copyMissionControlPath(to: board))
        let path = try XCTUnwrap(board.string(forType: .string))
        XCTAssertEqual(path, "/System/Applications/Mission Control.app")
        XCTAssertEqual(Action.open(path).label, "Mission Control.app")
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
        legacy["a1513MicrophoneEnabled"] = true
        legacy["a1513LiveInputEnabled"] = true
        let bytes = try JSONSerialization.data(withJSONObject: legacy)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try bytes.write(to: file)

        let model = GlideModel(settingsURL: file)
        XCTAssertNil(model.issue)
        XCTAssertTrue(model.config.pad.tapToClick)
        XCTAssertNil(model.config.microphoneEnabled)
        XCTAssertEqual(model.config.assignment(.siri), .standard(.siri))
        XCTAssertEqual(model.config.assignment(.siri, app: "com.example.notes"), rightOption)
        XCTAssertEqual(model.config.assignment(.siri, app: "com.example.muted"), Assignment(.none))
        XCTAssertEqual(try Data(contentsOf: file), bytes)

        model.config.assign(rightOption, to: .siri)
        XCTAssertEqual(GlideModel(settingsURL: file).config.assignment(.siri), rightOption)
    }

    func testOptInIsSpecificToA1513AndDoesNotOverwriteCustomMappings() {
        let initial = GlideModel(settingsURL: file)
        XCTAssertNil(initial.config.microphoneEnabled)
        initial.config.microphoneEnabled = true
        let model = GlideModel(settingsURL: file)
        XCTAssertEqual(model.config.microphoneEnabled, true)
        XCTAssertEqual(model.assignment(.siri, app: ""), .standard(.siri), "An offline preview has no microphone")
        let shortcut = Assignment(.key(KeyChord(61)))
        model.config.assign(shortcut, to: .siri, app: "com.example.notes")
        for remote in RemoteModel.allCases {
            let supported = remote == .a1513 || remote == .a3592
            XCTAssertEqual(model.config.assignment(.siri, remote: remote), .standard(.siri))
            XCTAssertEqual(model.config.assignment(.siri, app: "com.example.notes", remote: remote), shortcut)
            XCTAssertEqual(RemoteMode.normal.microphoneDestination(enabled: true, trusted: true, remote: remote),
                           supported ? .virtualInput : nil)
            XCTAssertEqual(RemoteMode.testMicrophone.microphoneDestination(enabled: false, trusted: false, remote: remote),
                           supported ? .meter : nil)
            XCTAssertEqual(RemoteMode.testMicrophone.sendsMapping(for: .siri, remote: remote), !supported)
        }
        XCTAssertNil(RemoteMode.normal.microphoneDestination(enabled: true, trusted: true, remote: nil))
        XCTAssertNil(RemoteMode.testMicrophone.microphoneDestination(enabled: true, trusted: true, remote: nil))
        model.config.microphoneEnabled = false
        XCTAssertEqual(model.config.assignment(.siri, remote: .a1513), .standard(.siri))
        XCTAssertEqual(model.config.assignment(.siri, app: "com.example.notes", remote: .a1513), shortcut)
    }

    func testHoldToTalkIsIndependentOfTheSavedMappingAndAccessibility() {
        let mode = RemoteMode.normal
        for trusted in [true, false] {
            XCTAssertEqual(mode.microphoneDestination(enabled: true, trusted: trusted), .virtualInput)
            XCTAssertNil(mode.microphoneDestination(enabled: false, trusted: trusted))
            XCTAssertNil(mode.microphoneDestination(enabled: true, trusted: trusted, remote: .a2540))
            XCTAssertNil(RemoteMode.testButtons.microphoneDestination(enabled: true, trusted: trusted))
        }
        for input in Control.buttons {
            XCTAssertTrue(mode.sendsMapping(for: input, remote: .a1513))
            XCTAssertTrue(mode.sendsMapping(for: input, remote: .a2540))
        }
    }

    func testUnmutingDoesNotChangeGlobalOrAppSpecificSiriActions() {
        let model = GlideModel(settingsURL: file)
        let global = Assignment(.key(KeyChord(61)))
        let app = Assignment(.key(KeyChord(49)), hold: .key(KeyChord(55)))
        model.config.assign(global, to: .siri)
        model.config.assign(app, to: .siri, app: "custom")
        let original = model.config.mappings
        for enabled in [true, false] {
            model.config.microphoneEnabled = enabled
            let saved = GlideModel(settingsURL: file).config
            XCTAssertEqual(saved.mappings, original)
            XCTAssertEqual(saved.assignment(.siri, app: "custom"), app)
            XCTAssertEqual(saved.assignment(.siri, app: "inherited"), global)
            XCTAssertFalse(saved.customized(.siri, app: "inherited"))
        }
    }

    func testMicOnlySelectionDoesNotClaimAnotherConnectedRemote() {
        let devices: [RemoteModel] = [.a2540, .a1513, .a1962]
        let micOnly = RemoteReader.VoiceSelection(enabled: true, trusted: false, mode: .normal)
        XCTAssertEqual(micOnly.products, [RemoteModel.a1513.rawValue])
        XCTAssertEqual(micOnly.ordered(devices) { $0.rawValue }, [.a1513])
        XCTAssertEqual(micOnly.ordered([RemoteModel.a2540]) { $0.rawValue }, [])
        let full = RemoteReader.VoiceSelection(enabled: true, trusted: true, mode: .normal)
        XCTAssertEqual(full.ordered(devices) { $0.rawValue }, [.a1513, .a2540, .a1962])
        XCTAssertEqual(full.ordered([RemoteModel.a2540]) { $0.rawValue }, [.a2540])
        for trusted in [false, true] {
            let off = RemoteReader.VoiceSelection(enabled: false, trusted: trusted, mode: .normal)
            XCTAssertEqual(off.ordered(devices) { $0.rawValue }, devices)
            XCTAssertEqual(RemoteReader.VoiceSelection(enabled: true, trusted: trusted, mode: .testButtons), .normal)
        }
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
