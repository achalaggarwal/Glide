import GlideCore
import XCTest
@testable import Glide

final class MicrophoneModeTests: XCTestCase {
    func testSelectingTranscribeOpensHistoryAndOtherChoicesStayInMicrophone() throws {
        for remote in RemoteModel.allCases {
            var config = Configuration()
            config.assign(Assignment(.key(KeyChord(61))), to: .siri)
            config.assign(Assignment(.key(KeyChord(55))), to: .siri, app: "notes")
            let mappings = config.mappings
            XCTAssertEqual(MicrophoneMode(config, remote: remote), .off)
            for choice in [MicrophoneMode.rawAudio, .transcribe, .rawAudio, .off, .transcribe, .off] {
                let section = choice.apply(to: &config, for: remote)
                XCTAssertEqual(section, choice == .transcribe ? .transcriptions : .microphone)
                config = try JSONDecoder().decode(Configuration.self, from: JSONEncoder().encode(config))
                XCTAssertEqual(MicrophoneMode(config, remote: remote), choice)
                XCTAssertEqual(config.enabledMicrophoneModels, choice == .off ? [] : [remote])
                XCTAssertEqual(config.dictates(for: remote), choice == .transcribe)
                XCTAssertEqual(config.mappings, mappings)
                XCTAssertEqual(MicrophoneMode(config, remote: nil), .off)
            }
        }
    }

    func testDriverAndAccessibilityAreRequiredOnlyByTheirRespectiveModes() {
        for flags in 0..<16 {
            let input = flags & 1 != 0
            let helper = flags & 2 != 0
            let tinyASR = flags & 4 != 0
            let trusted = flags & 8 != 0
            func available(_ choice: MicrophoneMode) -> Bool {
                choice.available(virtualInput: input, helper: helper, tinyASR: tinyASR, trusted: trusted)
            }
            XCTAssertTrue(available(.off))
            XCTAssertEqual(available(.rawAudio), helper && input)
            XCTAssertEqual(available(.transcribe), helper && tinyASR && trusted)
        }
    }

    func testSwitchingModesPreservesExplicitReloadChoiceForEachRemote() {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let model = GlideModel(settingsURL: folder.appendingPathComponent("settings.json"))
        let mic = SiriMicrophone { _ in fatalError("Choosing a mode must never start a capture") }
        model.microphone = mic
        for remote in RemoteModel.allCases {
            mic.remoteChanged(RemoteIdentity(product: remote.rawValue, identifier: "test"))
            _ = MicrophoneMode.rawAudio.apply(to: &model.config, for: remote)
            for reload in [true, false] {
                mic.setReloadOnHold(reload)
                _ = MicrophoneMode.transcribe.apply(to: &model.config, for: remote)
                XCTAssertEqual(mic.reloadOnHold, reload)
                _ = MicrophoneMode.rawAudio.apply(to: &model.config, for: remote)
                XCTAssertEqual(mic.reloadOnHold, reload)
            }
        }
    }
}
