import XCTest
import GlideCore

final class ClickpadRemoteTests: XCTestCase {
    private struct Edge: Equatable {
        let control: Control
        let down: Bool
        init(_ control: Control, _ down: Bool) { self.control = control; self.down = down }
    }

    private let clickpadModels: [RemoteModel] = [.a2540, .a2854, .a3592]
    private let buttons: [(UInt16, UInt32, Control)] = [
        (0x0001, 0x60, .tv), (0x0002, 0xE9, .volumeUp), (0x0004, 0xEA, .volumeDown),
        (0x0008, 0x80, .click), (0x0010, 0x30, .power), (0x0020, 0x04, .siri),
        (0x0040, 0x40, .menu), (0x0080, 0xE2, .mute), (0x0100, 0xCD, .playPause),
        (0x0200, 0x42, .ringUp), (0x0400, 0x45, .ringRight),
        (0x0800, 0x43, .ringDown), (0x1000, 0x44, .ringLeft)
    ]

    private var report = RemoteReport(model: .a2854)
    private func receive(_ bytes: [UInt8], id: UInt32 = 0xFB) -> [Edge] {
        var events: [Edge] = []
        bytes.withUnsafeBufferPointer { buffer in
            report.accept(buffer, id: id) { events.append(Edge($0, $1)) }
        }
        return events
    }

    private func element(_ usage: UInt32, _ value: Int, page: UInt32 = 12) -> [Edge] {
        var events: [Edge] = []
        report.acceptValue(page: page, usage: usage, value: value) { events.append(Edge($0, $1)) }
        return events
    }

    func testOnlyTheFiveRemoteProductsAreAllowed() {
        XCTAssertEqual(RemoteReport.products, [0x0266, 0x026D, 0x0314, 0x0315, 0x0316])
        XCTAssertEqual(RemoteModel.allCases.map(\.modelNumber), ["A1513", "A1962", "A2540", "A2854", "A3592"])
        XCTAssertEqual(RemoteModel.allCases.filter(\.hasClickpad), clickpadModels)
        XCTAssertNil(RemoteModel(rawValue: 0x0269)) // Magic Mouse
        XCTAssertEqual(Set(Control.buttons), Set(buttons.map { $0.2 }))
        XCTAssertEqual(Control.buttons.count, 13)
        XCTAssertEqual(Control.touchSurfaceButtons.count, 7)
        XCTAssertTrue(Set(Control.buttons).isDisjoint(with: Control.swipes))
    }

    func testFiveModelsIdentifyFourSiriRemoteGenerations() {
        XCTAssertEqual(RemoteGeneration.allCases.map(\.name), [
            "Siri Remote (1st generation)", "Siri Remote (2nd generation)",
            "Siri Remote (3rd generation)", "Siri Remote (4th generation)"
        ])
        XCTAssertEqual(RemoteModel.allCases.map(\.generation), [.first, .first, .second, .third, .fourth])
        XCTAssertEqual(RemoteModel.a1513.name, "Siri Remote (1st generation) · A1513")
        XCTAssertEqual(RemoteModel.a1962.name, "Siri Remote (1st generation) · A1962")
        XCTAssertEqual(RemoteModel.a2854.name, "Siri Remote (3rd generation) · A2854")
    }

    func testButtonMasksAndReleasesWithAndWithoutPrefix() {
        for model in clickpadModels {
            report = RemoteReport(model: model)
            for (mask, _, input) in buttons {
                let bytes = [UInt8(truncatingIfNeeded: mask), UInt8(mask >> 8)]
                XCTAssertEqual(receive([0xFB] + bytes, id: 0), [Edge(input, true)])
                XCTAssertEqual(receive(bytes), [])
                XCTAssertEqual(receive([0, 0]), [Edge(input, false)])
                XCTAssertEqual(receive(bytes), [Edge(input, true)])
                XCTAssertEqual(receive([0xFB, 0, 0]), [Edge(input, false)])
            }
        }
    }

    func testMalformedAndOtherGenerationPacketsDontChangeHeldButtons() {
        XCTAssertEqual(receive([0x20, 0x10]), [Edge(.siri, true), Edge(.ringLeft, true)])
        XCTAssertEqual(receive([0xFA, 0], id: 0xFA), [])
        XCTAssertEqual(receive([0xFB, 0], id: 0), [])
        XCTAssertEqual(receive([0xFC, 0, 0]), [])
        XCTAssertEqual(receive([0, 0, 0, 0]), [])
        XCTAssertEqual(receive([0x20, 0xF0]), []) // Upper three bits are reserved.
        XCTAssertEqual(receive([0x20, 0]), [Edge(.ringLeft, false)])
        XCTAssertEqual(receive([0, 0]), [Edge(.siri, false)])
        for model in [RemoteModel.a1513, .a1962] {
            report = RemoteReport(model: model)
            XCTAssertEqual(receive([0xFB, 0x10, 0]), [])
            XCTAssertEqual(element(0x04, 1), [])
            XCTAssertEqual(receive([0xFA, 0x10], id: 0xFA), [Edge(.siri, true)])
        }
    }

    func testClickpadRemoteHIDElementsAndAlternateUsages() {
        for (_, usage, input) in buttons {
            XCTAssertEqual(element(usage, 1), [Edge(input, true)])
            XCTAssertEqual(element(usage, 1), [])
            XCTAssertEqual(element(usage, 0), [Edge(input, false)])
        }
        XCTAssertEqual(element(0x86, 1, page: 1), [Edge(.menu, true)])
        XCTAssertEqual(element(0x40, 1), [])
        XCTAssertEqual(element(0x224, 0), [Edge(.menu, false)])
        XCTAssertEqual(element(0x41, 1), [Edge(.click, true)])
        XCTAssertEqual(element(0x80, 0), [Edge(.click, false)])
        XCTAssertEqual(element(0x81, 1, page: 1), [Edge(.power, true)])
        XCTAssertEqual(element(0x30, 0), [Edge(.power, false)])
        XCTAssertEqual(element(0x42, 1, page: 0xFF00), [])
        XCTAssertEqual(element(0x42, 10), [])
        XCTAssertEqual(element(0xFF, 1), [])
    }

    func testReportAndElementCallbacksDoNotDoubleFireAndReattachStartsFresh() {
        XCTAssertEqual(element(0x04, 1), [Edge(.siri, true)])
        XCTAssertEqual(receive([0x20, 0]), [])
        XCTAssertEqual(element(0x04, 0), [Edge(.siri, false)])
        XCTAssertEqual(receive([0, 0]), [])
        report = RemoteReport(model: .a2540)
        XCTAssertEqual(receive([0x20, 0]), [Edge(.siri, true)])
        XCTAssertEqual(element(0x04, 1), [])
        XCTAssertEqual(element(0x04, 0), [])
        XCTAssertEqual(receive([0, 0]), [Edge(.siri, false)])
    }

    func testBatchedFirstTapCannotReplayOnTheOtherQueue() {
        for _ in 0..<2 {
            XCTAssertEqual(element(0x04, 1), [Edge(.siri, true)])
            XCTAssertEqual(element(0x04, 0), [Edge(.siri, false)])
            XCTAssertEqual(receive([0x20, 0]), [])
            XCTAssertEqual(receive([0, 0]), [])
            XCTAssertEqual(receive([0x80, 0]), [Edge(.mute, true)])
            XCTAssertEqual(receive([0, 0]), [Edge(.mute, false)])
            XCTAssertEqual(element(0xE2, 1), [])
            XCTAssertEqual(element(0xE2, 0), [])
        }
    }

    func testRepeatHoldAndCancelIncludeEveryNewButton() {
        for input in Control.buttons {
            var engine = ButtonEngine()
            let hold = Assignment(.none, hold: .key(KeyChord(61)))
            XCTAssertEqual(engine.down(input, hold, at: 0), [])
            XCTAssertEqual(engine.advance(to: 0.41), [.begin(.key(KeyChord(61)))])
            XCTAssertEqual(engine.cancel(), [.end(.key(KeyChord(61)))])
            XCTAssertNil(engine.nextDeadline)
        }
        var engine = ButtonEngine()
        let right = Assignment.standard(.ringRight)
        XCTAssertEqual(engine.down(.ringRight, right, at: 1), [.begin(.key(KeyChord(124)))])
        XCTAssertEqual(engine.advance(to: 1.36), [.repeatPress(.key(KeyChord(124)))])
        XCTAssertEqual(engine.up(.ringRight, at: 1.4), [.end(.key(KeyChord(124)))])
        XCTAssertEqual(Assignment.standard(.power), Assignment(.none))
        XCTAssertEqual(Assignment.standard(.mute), Assignment(.media(.mute)))
    }

    func testClickpadRemoteButtonProfilesRoundTripWithoutChangingExistingShortcuts() throws {
        var config = Configuration()
        config.assign(Assignment(.key(KeyChord(61))), to: .siri)
        config.assign(Assignment(.key(KeyChord(53))), to: .menu)
        config.assign(Assignment(.mouse(.right)), to: .ringUp, app: "player")
        config.assign(Assignment(.media(.playPause)), to: .mute)
        let saved = try JSONDecoder().decode(Configuration.self, from: JSONEncoder().encode(config))
        XCTAssertEqual(saved, config)
        XCTAssertEqual(saved.assignment(.ringUp, app: "player").press, .mouse(.right))
        XCTAssertEqual(saved.assignment(.ringUp).press, .key(KeyChord(126)))
        XCTAssertEqual(saved.assignment(.swipeUp), Assignment(.key(KeyChord(126))))
        XCTAssertEqual(saved.assignment(.siri).press, .key(KeyChord(61)))
        XCTAssertEqual(saved.assignment(.menu).press, .key(KeyChord(53)))
    }
}
