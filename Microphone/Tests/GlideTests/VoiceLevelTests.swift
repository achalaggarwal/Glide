import XCTest
@testable import Glide

final class VoiceLevelTests: XCTestCase {
    private let silence = [Int16](repeating: 0, count: 320)
    private let fullScale = [Int16](repeating: .min, count: 320)

    func testSilenceAndSubfloorNoiseStayAtZero() {
        var meter = VoiceLevel()
        XCTAssertEqual(meter.update(silence), 0)
        XCTAssertEqual(meter.update([]), 0)
        XCTAssertEqual(meter.update([Int16](repeating: -32, count: 320)), 0)
    }

    func testFullScaleAttacksOnFirstFrameAndStaysBounded() {
        for value in [Int16.min, Int16.max] {
            var meter = VoiceLevel()
            let frame = [Int16](repeating: value, count: 320)
            XCTAssertGreaterThan(meter.update(frame), 0.9)
            for _ in 0..<20 { XCTAssertTrue((0...1).contains(meter.update(frame))) }
        }
    }

    func testMeterUsesMeanSquarePowerAcrossTheFrame() {
        var meter = VoiceLevel()
        // A quarter of the samples at full scale has RMS 0.5, or −6.02 dBFS.
        let frame = Array(fullScale.prefix(80) + silence.prefix(240))
        for _ in 0..<10 { _ = meter.update(frame) }
        XCTAssertEqual(meter.update(frame), 1 - 6.0206 / 60, accuracy: 0.0001)
    }

    func testDecayIsGradualAndReturnsToExactSilence() {
        var meter = VoiceLevel()
        let peak = meter.update(fullScale)
        var previous = meter.update(silence)
        XCTAssertLessThan(previous, peak)
        XCTAssertGreaterThan(previous, peak * 0.7)
        for _ in 0..<50 {
            let next = meter.update(silence)
            XCTAssertLessThanOrEqual(next, previous)
            previous = next
        }
        XCTAssertEqual(previous, 0)
    }
}
