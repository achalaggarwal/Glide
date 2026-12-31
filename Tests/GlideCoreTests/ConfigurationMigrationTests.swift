import GlideCore
import XCTest

final class ConfigurationMigrationTests: XCTestCase {
    func testLegacyTapSettingIsIgnoredWithoutChangingAudioOrControls() throws {
        var expected = Configuration()
        expected.assign(Assignment(.key(KeyChord(61))), to: .siri)
        expected.addApp(id: "notes", name: "Notes")
        expected.assign(Assignment(.key(KeyChord(49))), to: .siri, app: "notes")
        expected.pad.tapToClick = true
        expected.holdSeconds = 0.65
        expected.setMicrophoneEnabled(true, for: .a2540)
        expected.enableDictation(for: .a2854)

        let encoded = try JSONEncoder().encode(expected)
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        legacy["handsFreeModels"] = [RemoteModel.a2540.rawValue, RemoteModel.a2854.rawValue, RemoteModel.a3592.rawValue]
        let data = try JSONSerialization.data(withJSONObject: legacy)
        let restored = try JSONDecoder().decode(Configuration.self, from: data)
        XCTAssertEqual(restored, expected)
        XCTAssertFalse(restored.microphoneEnabled(for: .a3592))

        let saved = try JSONEncoder().encode(restored)
        let settings = try XCTUnwrap(JSONSerialization.jsonObject(with: saved) as? [String: Any])
        XCTAssertNil(settings["handsFreeModels"])
    }

    func testResetClearsOnlyMicrophoneAndDictationOptIns() {
        var config = Configuration()
        config.assign(Assignment(.key(KeyChord(61))), to: .siri)
        config.pad.tapToClick = true
        let original = config
        config.enableDictation(for: .a2540)
        config.setMicrophoneEnabled(true, for: .a3592)
        config.resetMicrophoneOptIns()
        XCTAssertEqual(config, original)
    }
}
