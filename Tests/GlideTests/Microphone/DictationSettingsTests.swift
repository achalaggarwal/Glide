import XCTest
@testable import Glide

final class DictationSettingsTests: XCTestCase {
    func testDefaultsKeepRecognizedCaseAndPunctuationOnOneLine() {
        let settings = DictationSettings()
        XCTAssertFalse(settings.trailingSpace)
        XCTAssertTrue(settings.keywordEntries.isEmpty)
        XCTAssertNil(settings.keywordError)
        XCTAssertEqual(settings.formatted("\n Hello,\tTinyASR! \r\n How’s it going?  "), "Hello, TinyASR! How’s it going?")
        XCTAssertEqual(settings.formatted("\t\n  "), "")
    }

    func testFinalPeriodAndCasingDoNotAddPasteSpacingToHistory() {
        var settings = DictationSettings(capitalization: .lowercase, punctuation: .noFinalPeriod, trailingSpace: true)
        for ending in [".", "...", "…", ". . ."] {
            XCTAssertEqual(settings.formatted("  Café. It’s 3.14\(ending) \n"), "café. it’s 3.14")
        }
        XCTAssertEqual(settings.formatted("Wait! Really?"), "wait! really?")
        XCTAssertEqual(settings.formatted("…"), "")
        settings.capitalization = .uppercase
        XCTAssertEqual(settings.formatted("Don’t stop."), "DON’T STOP")
    }

    func testNoPunctuationPreservesContractionsNamesTimesAndNumbers() {
        let settings = DictationSettings(punctuation: .none)
        XCTAssertEqual(settings.formatted("It's 9:30. Don’t forget: $1,250.50, plus tax!"),
                       "It's 9:30 Don’t forget $1,250.50 plus tax")
        XCTAssertEqual(settings.formatted("Re-check glide.ach.al; then…wait?!Okay."),
                       "Re-check glide.ach.al then wait Okay")
        XCTAssertEqual(settings.formatted("  ...!?  "), "")
    }

    func testKeywordSeparatorsAndDuplicatesKeepFirstSpellingAndOrder() {
        let settings = DictationSettings(keywords: "  SwiftUI;\tAda  Lovelace\r\nSWIFTUI,\0Café; CAFÉ\n Ada\tLovelace, ; ")
        XCTAssertEqual(settings.keywordEntries, ["SwiftUI", "Ada Lovelace", "Café"])
        XCTAssertNil(settings.keywordError)
    }

    func testKeywordLimitsApplyAfterNormalizationAndDeduplication() {
        var settings = DictationSettings(keywords: (1...32).map { "Name \($0)" }.joined(separator: ", "))
        settings.keywords += "; NAME  1"
        XCTAssertNil(settings.keywordError)
        settings.keywords += "\nName 33"
        XCTAssertNotNil(settings.keywordError)
        settings.keywords = String(repeating: "é", count: 80)
        XCTAssertNil(settings.keywordError)
        settings.keywords += "x"
        XCTAssertNotNil(settings.keywordError)
    }

    func testSaveAndLoadNormalizeKeywordsAndLeaveLastValidSettingsIntact() throws {
        let name = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        XCTAssertEqual(DictationSettings.load(from: defaults), DictationSettings())
        var settings = DictationSettings(capitalization: .uppercase, punctuation: .none,
                                         trailingSpace: true, keywords: "Ada  Lovelace; Glide, GLIDE")
        settings.save(to: defaults)
        settings.keywords = "Ada Lovelace\nGlide"
        XCTAssertEqual(DictationSettings.load(from: defaults), settings)
        DictationSettings(keywords: String(repeating: "x", count: 81)).save(to: defaults)
        XCTAssertEqual(DictationSettings.load(from: defaults), settings)
    }

    func testMalformedAndOutOfBoundsPreferencesFallBackToDefaults() throws {
        let name = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let invalid = DictationSettings(capitalization: .lowercase, keywords: String(repeating: "x", count: 81))
        for data in [Data("corrupt".utf8), Data("{}".utf8), try JSONEncoder().encode(invalid)] {
            defaults.set(data, forKey: "dictationSettings")
            XCTAssertEqual(DictationSettings.load(from: defaults), DictationSettings())
        }
    }
}
