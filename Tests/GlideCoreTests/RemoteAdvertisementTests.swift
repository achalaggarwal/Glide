import XCTest
import GlideCore

final class RemoteAdvertisementTests: XCTestCase {
    private func parse(_ bytes: [UInt8]) -> RemoteAdvertisement? {
        RemoteAdvertisement(manufacturerData: Data(bytes))
    }

    // Synthetic address and transmit calibration bytes.
    private let clickpad: [UInt8] = [
        0x4C, 0, 7, 13, 2, 0x14, 3, 2, 0, 1, 2, 3, 0xAB, 0x07, 83, 84, 83
    ]
    private let first: [UInt8] = [0x4C, 0, 0x8A, 7, 0x66, 2, 1, 2, 3, 4, 5]

    func testBothFirstGenerationRecords() {
        XCTAssertEqual(parse(first)?.model, .a1513)
        XCTAssertNil(parse(first)?.addressSuffix)
        var refresh = first
        refresh[4] = 0x6D
        XCTAssertEqual(parse(refresh)?.model, .a1962)
    }

    func testUnnamedClickpadRecordsOnlyKeepTheLastTwoAddressBytes() {
        for model in [RemoteModel.a2540, .a2854, .a3592] {
            var sample = clickpad
            sample[5] = UInt8(truncatingIfNeeded: model.rawValue)
            XCTAssertEqual(parse(sample)?.model, model)
            XCTAssertEqual(parse(sample)?.addressSuffix, "AB:07")
        }
    }

    func testRejectsUnrelatedDevices() {
        for (index, byte) in [(0, 0xFF), (1, 1), (2, 0x8A), (3, 12), (4, 1), (5, 0x13), (6, 4)] {
            var sample = clickpad
            sample[index] = UInt8(byte)
            XCTAssertNil(parse(sample))
        }
        var wrongFamily = clickpad
        wrongFamily[5...6] = [0x66, 2]
        XCTAssertNil(parse(wrongFamily))
    }

    func testTruncatedAndNestedRecordsNeverMatch() {
        for packet in [clickpad, first] {
            for count in 0..<packet.count { XCTAssertNil(parse(Array(packet.prefix(count)))) }
            var embedded = packet
            embedded.insert(contentsOf: [0x10, UInt8(packet.count - 2)], at: 2)
            XCTAssertNil(parse(embedded))
        }
        var extraField = clickpad
        extraField.insert(contentsOf: [0x10, 0], at: 2)
        XCTAssertEqual(parse(extraField)?.model, .a2540)
    }
}
