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
        XCTAssertEqual(SectionTab.visible(includesDictation: false), [.buttons, .pad, .microphone, .test])
        XCTAssertEqual(SectionTab.visible(includesDictation: true), [.buttons, .pad, .microphone, .transcriptions, .test])
    }

    func testHelpUsesRunningBundleVersionAndBuild() {
        let info = ["CFBundleShortVersionString": "1.2.3", "CFBundleVersion": "42"]
        XCTAssertEqual(GlideApp.versionLabel(info: info), "Glide 1.2.3 (build 42)")
        XCTAssertEqual(GlideApp.versionLabel(info: ["CFBundleShortVersionString": "1.2.3"]), "Glide 1.2.3")
        XCTAssertEqual(GlideApp.versionLabel(info: ["CFBundleVersion": "42"]), "Glide (build 42)")
        XCTAssertEqual(GlideApp.versionLabel(info: nil), "Glide (development)")
    }

    private func copy(_ text: String, to board: NSPasteboard) {
        let done = expectation(description: "Clipboard write")
        ClipboardWriter { board }.write(text) { success in
            XCTAssertTrue(success)
            done.fulfill()
        }
        wait(for: [done], timeout: 2)
    }

    @MainActor
    func testCopyWritesOnlyTheSelectedTranscription() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        let history = TranscriptionHistory(directory: folder)
        history.record("First sentence.")
        history.record("Second sentence.")
        for entry in history.entries {
            copy(entry.text, to: board)
            XCTAssertEqual(board.string(forType: .string), entry.text)
        }
        XCTAssertEqual(history.entries.count, 2)
    }

    func testHelpCopiesAnUnquotedPathForTheOpenAction() throws {
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        copy(GlideHelp.missionControlPath, to: board)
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
        XCTAssertTrue(model.config.enabledMicrophoneModels.isEmpty)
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
            XCTAssertEqual(model.config.microphoneEnabled(for: remote), remote == .a1513)
            XCTAssertEqual(model.config.assignment(.siri, remote: remote), .standard(.siri))
            XCTAssertEqual(model.config.assignment(.siri, app: "com.example.notes", remote: remote), shortcut)
            XCTAssertEqual(RemoteMode.normal.microphoneDestination(enabled: true, trusted: true, remote: remote),
                           .virtualInput)
            XCTAssertEqual(RemoteMode.testMicrophone.microphoneDestination(enabled: false, trusted: false, remote: remote),
                           .meter)
            XCTAssertFalse(RemoteMode.testMicrophone.sendsMapping(for: .siri, remote: remote))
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
            for remote in RemoteModel.allCases {
                XCTAssertEqual(mode.microphoneDestination(enabled: true, trusted: trusted, remote: remote), .virtualInput)
                XCTAssertNil(mode.microphoneDestination(enabled: false, trusted: trusted, remote: remote))
            }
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
        let micOnly = RemoteReader.VoiceSelection(enabled: [.a1513], trusted: false, mode: .normal)
        XCTAssertEqual(micOnly.products, [RemoteModel.a1513.rawValue])
        XCTAssertEqual(micOnly.ordered(devices) { $0.rawValue }, [.a1513])
        XCTAssertEqual(micOnly.ordered([RemoteModel.a2540]) { $0.rawValue }, [])
        let full = RemoteReader.VoiceSelection(enabled: [.a1513], trusted: true, mode: .normal)
        XCTAssertEqual(full.ordered(devices) { $0.rawValue }, [.a1513, .a2540, .a1962])
        XCTAssertEqual(full.ordered([RemoteModel.a2540]) { $0.rawValue }, [.a2540])
        for trusted in [false, true] {
            let off = RemoteReader.VoiceSelection(enabled: [], trusted: trusted, mode: .normal)
            XCTAssertEqual(off.ordered(devices) { $0.rawValue }, devices)
            XCTAssertEqual(RemoteReader.VoiceSelection(enabled: [.a1513], trusted: trusted, mode: .testButtons), .normal)
        }
    }

    func testExistingMicrophoneConsentDoesNotExtendToAnotherModel() throws {
        var config = Configuration()
        config.microphoneEnabled = true
        config.a3592AudioOptIn = true
        let data = try JSONEncoder().encode(config)
        var upgraded = try JSONDecoder().decode(Configuration.self, from: data)
        XCTAssertEqual(upgraded.enabledMicrophoneModels, [.a1513, .a3592])
        for remote in [RemoteModel.a1962, .a2540, .a2854] {
            upgraded.setMicrophoneEnabled(true, for: remote)
            let saved = try JSONEncoder().encode(upgraded)
            upgraded = try JSONDecoder().decode(Configuration.self, from: saved)
            XCTAssertEqual(upgraded.enabledMicrophoneModels, [.a1513, remote, .a3592])
            upgraded.setMicrophoneEnabled(false, for: remote)
            XCTAssertEqual(upgraded.enabledMicrophoneModels, [.a1513, .a3592])
        }
    }

    func testMicrophoneOnlyReaderUsesExactModelsAndRestrictsMeterToTestedModel() {
        let remotes = RemoteModel.allCases
        let enabled: [RemoteModel] = [.a2540, .a2854]
        let input = RemoteReader.VoiceSelection(enabled: enabled, trusted: false, mode: .normal)
        XCTAssertEqual(input.products, enabled.map(\.rawValue))
        XCTAssertEqual(input.ordered(remotes) { $0.rawValue }, enabled)
        for remote in remotes {
            let meter = RemoteReader.VoiceSelection(enabled: enabled, trusted: false, mode: .testMicrophone, testing: remote)
            XCTAssertEqual(meter.products, [remote.rawValue])
            XCTAssertEqual(meter.ordered(remotes) { $0.rawValue }, [remote])
        }
        let disconnected = RemoteReader.VoiceSelection(enabled: enabled, trusted: false, mode: .testMicrophone)
        XCTAssertTrue(disconnected.products.isEmpty)
        XCTAssertTrue(disconnected.ordered(remotes) { $0.rawValue }.isEmpty)
    }

    func testOptOutClearsOneReloadConsentAndUninstallClearsAll() throws {
        final class UnusedHold: MicrophoneHold {
            func start(_ destination: MicrophoneDestination, reloadBluetooth: Bool,
                       event: @escaping (MicrophoneEvent) -> Void) { XCTFail("Unexpected audio capture") }
            func stop() {}
        }
        let name = UUID().uuidString
        let prefs = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { prefs.removePersistentDomain(forName: name) }
        func makeMic() -> SiriMicrophone {
            SiriMicrophone(preferences: prefs) { _ in UnusedHold() }
        }
        let model = GlideModel(settingsURL: file)
        model.microphone = makeMic()
        let devices = RemoteModel.allCases
        for device in devices {
            model.config.setMicrophoneEnabled(true, for: device)
            model.microphone.remoteChanged(RemoteIdentity(product: device.rawValue, identifier: "fixture"))
            XCTAssertFalse(model.microphone.reloadOnHold)
            model.microphone.setReloadOnHold(true)
            XCTAssertTrue(model.microphone.reloadOnHold)
        }

        model.config.setMicrophoneEnabled(false, for: .a2540)
        model.config.setMicrophoneEnabled(true, for: .a2540)
        let reopened = makeMic()
        for device in devices {
            reopened.remoteChanged(RemoteIdentity(product: device.rawValue, identifier: "fixture"))
            XCTAssertEqual(reopened.reloadOnHold, device != .a2540)
        }
        MicrophoneLaunch.removal.reconcile(&model.config, componentsPresent: false)
        let afterRemoval = makeMic()
        for device in devices {
            afterRemoval.remoteChanged(RemoteIdentity(product: device.rawValue, identifier: "fixture"))
            XCTAssertFalse(afterRemoval.reloadOnHold)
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
