import GlideCore
import XCTest

final class HandsFreeTests: XCTestCase {
    func testRequiresAnEnabledClickpadMicrophone() {
        for remote in RemoteModel.allCases {
            var config = Configuration()
            config.setHandsFreeEnabled(true, for: remote)
            XCTAssertEqual(config, Configuration())
            XCTAssertFalse(config.handsFreeEnabled(for: nil))
            config.setMicrophoneEnabled(true, for: remote)
            XCTAssertFalse(config.handsFreeEnabled(for: remote))
            config.setHandsFreeEnabled(true, for: remote)
            XCTAssertEqual(config.handsFreeEnabled(for: remote), remote.hasClickpad)
            config.enableDictation(for: remote)
            XCTAssertFalse(config.handsFreeEnabled(for: remote))
            config.setHandsFreeEnabled(true, for: remote)
            XCTAssertEqual(config.handsFreeEnabled(for: remote), remote.hasClickpad)
        }
    }

    func testOnlyTheButtonPreferenceChangesOnDisk() throws {
        var config = Configuration()
        config.assign(Assignment(.key(KeyChord(61))), to: .siri)
        config.setMicrophoneEnabled(true, for: .a2540)
        config.enableDictation(for: .a2854)
        config.setMicrophoneEnabled(true, for: .a3592)
        let before = config
        for remote in [RemoteModel.a2540, .a2854] {
            config.setHandsFreeEnabled(true, for: remote)
            config.setHandsFreeEnabled(true, for: remote)
        }

        let data = try JSONEncoder().encode(config)
        let saved = try JSONDecoder().decode(Configuration.self, from: data)
        XCTAssertTrue(saved.handsFreeEnabled(for: .a2540))
        XCTAssertTrue(saved.handsFreeEnabled(for: .a2854))
        XCTAssertFalse(saved.handsFreeEnabled(for: .a3592))
        XCTAssertTrue(saved.dictates(for: .a2854))
        XCTAssertFalse(saved.dictates(for: .a2540))

        // With the new key ignored, every setting visible to the release
        // and the earlier local-dictation preview must be unchanged.
        var older = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(older.removeValue(forKey: "handsFreeModels") as? [Int],
                       [RemoteModel.a2540.rawValue, RemoteModel.a2854.rawValue])
        XCTAssertEqual(older["a2854AudioOptIn"] as? Bool, false)
        let previous = try JSONDecoder().decode(Configuration.self, from: JSONSerialization.data(withJSONObject: older))
        XCTAssertEqual(previous, before)
        XCTAssertFalse(previous.handsFreeEnabled(for: .a2540))
        XCTAssertFalse(previous.handsFreeEnabled(for: .a2854))
    }

    func testChangingRouteOrDisablingClearsOnlyTheAffectedModel() {
        var config = Configuration()
        config.enableDictation(for: .a2854)
        config.setHandsFreeEnabled(true, for: .a2854)
        config.enableDictation(for: .a2854)
        config.setMicrophoneEnabled(true, for: .a3592)
        config.setHandsFreeEnabled(true, for: .a3592)
        config.setMicrophoneEnabled(true, for: .a3592)
        XCTAssertTrue(config.handsFreeEnabled(for: .a3592))
        config.setMicrophoneEnabled(false, for: .a3592)
        config.setMicrophoneEnabled(true, for: .a3592)
        XCTAssertFalse(config.handsFreeEnabled(for: .a3592))
        XCTAssertTrue(config.handsFreeEnabled(for: .a2854))
        config.setMicrophoneEnabled(true, for: .a2854)
        XCTAssertFalse(config.handsFreeEnabled(for: .a2854))

        config.setHandsFreeEnabled(true, for: .a3592)
        config.a3592AudioOptIn = false
        config.a3592AudioOptIn = true
        XCTAssertFalse(config.handsFreeEnabled(for: .a3592))
    }

    func testDisablingHandsFreePreservesDictationAndUninstallClearsEverything() {
        var config = Configuration()
        config.enableDictation(for: .a2540)
        let original = config
        config.setHandsFreeEnabled(true, for: .a2540)
        config.setHandsFreeEnabled(false, for: .a2540)
        XCTAssertEqual(config, original)
        config.setHandsFreeEnabled(true, for: .a2540)
        config.resetMicrophoneOptIns()
        XCTAssertEqual(config, Configuration())
    }
}
