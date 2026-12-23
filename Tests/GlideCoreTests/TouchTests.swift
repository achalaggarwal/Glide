import XCTest
import GlideCore

final class TouchTests: XCTestCase {
    private var pad = TouchEngine()
    private var options = PadOptions()
    private var circularScroll = false

    private func frame(_ x: Double, _ y: Double, at time: Double, count: Int = 1) -> PadEffect? {
        pad.sample(x: x, y: y, count: count, at: time, options: options, circularScroll: circularScroll)
    }

    private func lift(at time: Double) -> PadEffect? {
        frame(0, 0, at: time, count: 0)
    }

    func testTapRequiresOptInAndShortStationaryContact() {
        XCTAssertNil(frame(0.5, 0.5, at: 0))
        XCTAssertNil(lift(at: 0.08))
        options.tapToClick = true
        XCTAssertNil(frame(0.5, 0.5, at: 1))
        XCTAssertNil(lift(at: 1.01))
        XCTAssertNil(frame(0.5, 0.5, at: 2))
        XCTAssertNil(frame(0.51, 0.49, at: 2.03))
        XCTAssertEqual(lift(at: 2.07), .tap)
        XCTAssertNil(lift(at: 2.08))
        for time in [3.0, 3.1, 3.2] { XCTAssertNil(frame(0.5, 0.5, at: time)) }
        XCTAssertNil(lift(at: 3.26))
    }

    func testExcursionCancelsTapEvenWhenFingerReturnsToOrigin() {
        options.tapToClick = true
        XCTAssertNil(frame(0.5, 0.5, at: 0))
        XCTAssertNotNil(frame(0.6, 0.5, at: 0.03))
        XCTAssertNotNil(frame(0.5, 0.5, at: 0.06))
        XCTAssertNil(lift(at: 0.09))
    }

    func testTwoQuickTapsProduceOneClickEach() {
        options.tapToClick = true
        for start in [0.0, 0.15] {
            XCTAssertNil(frame(0.45, 0.45, at: start))
            XCTAssertEqual(lift(at: start + 0.065), .tap)
            XCTAssertNil(lift(at: start + 0.070))
        }
    }

    func testRightEdgeTapAndScrollAreMutuallyExclusive() {
        options.tapToClick = true
        options.edgeScroll = true
        XCTAssertNil(frame(0.90, 0.5, at: 0))
        XCTAssertNil(frame(0.91, 0.51, at: 0.04))
        XCTAssertEqual(lift(at: 0.08), .tap)
        XCTAssertNil(frame(0.90, 0.5, at: 1))
        guard case .scroll = frame(0.90, 0.62, at: 1.04) else { return XCTFail() }
        XCTAssertNil(lift(at: 1.08))
        XCTAssertNil(frame(0.90, 0.5, at: 2, count: 2))
        XCTAssertNil(lift(at: 2.08))
    }

    func testFineMotionResumesAfterTapWindowExpires() {
        options.tapToClick = true
        for time in [0.0, 0.1, 0.2] { XCTAssertNil(frame(0.5, 0.5, at: time)) }
        guard case .move = frame(0.51, 0.5, at: 0.26) else { return XCTFail() }
        XCTAssertNil(lift(at: 0.28))
    }

    func testPhysicalClickSuppressesTapAndContactBounce() {
        options.tapToClick = true
        XCTAssertNil(frame(0.5, 0.5, at: 0))
        pad.click(true, at: 0.02)
        pad.click(false, at: 0.05)
        XCTAssertNil(lift(at: 0.06))
        XCTAssertNil(frame(0.5, 0.5, at: 0.08))
        XCTAssertNil(lift(at: 0.12))
        XCTAssertNil(frame(0.5, 0.5, at: 0.2))
        XCTAssertEqual(lift(at: 0.25), .tap)
    }

    func testPointerInvertsVerticalAxisAndHonorsTrackingSpeed() {
        XCTAssertNil(frame(0.5, 0.5, at: 0))
        guard case let .move(x, y) = frame(0.625, 0.75, at: 0.05) else { return XCTFail() }
        XCTAssertGreaterThan(x, 0)
        XCTAssertEqual(y, -2 * x, accuracy: 1e-8)
        XCTAssertNil(lift(at: 0.06))
        options.tracking = 2
        XCTAssertNil(frame(0.5, 0.5, at: 1))
        guard case let .move(fastX, fastY) = frame(0.625, 0.75, at: 1.05) else { return XCTFail() }
        XCTAssertEqual(fastX, 2 * x, accuracy: 1e-8)
        XCTAssertEqual(fastY, 2 * y, accuracy: 1e-8)
    }

    func testEdgeScrollIsVerticalAndDecidedAtTouchDown() {
        XCTAssertNil(frame(0.9, 0.5, at: 0))
        guard case let .scroll(x, y) = frame(0.6, 0.6, at: 0.03) else { return XCTFail() }
        XCTAssertEqual(x, 0)
        XCTAssertLessThan(y, 0)
        XCTAssertNil(lift(at: 0.05))
        XCTAssertNil(frame(0.6, 0.5, at: 1))
        guard case .move = frame(0.9, 0.6, at: 1.03) else { return XCTFail() }
        XCTAssertNil(lift(at: 1.05))
        options.edgeScroll = false
        XCTAssertNil(frame(0.9, 0.5, at: 2))
        guard case .move = frame(0.9, 0.6, at: 2.03) else { return XCTFail() }
    }

    func testPressDuringEdgeScrollStartsDragWithoutJumpOrTap() {
        options.tapToClick = true
        XCTAssertNil(frame(0.9, 0.5, at: 0))
        pad.click(true, at: 0.01)
        XCTAssertNil(frame(0.9, 0.7, at: 0.02))
        guard case .move = frame(0.85, 0.8, at: 0.04) else { return XCTFail() }
        pad.click(false, at: 0.05)
        XCTAssertNil(lift(at: 0.06))
    }

    func testCircularScrollCompletesARevolutionAndReversesWithoutJumping() {
        circularScroll = true
        XCTAssertNil(frame(0.9, 0.5, at: 0))
        for step in 1...17 {
            let angle = Double(step == 17 ? 15 : step) * .pi / 8
            let effect = frame(0.5 + 0.4 * cos(angle), 0.5 - 0.4 * sin(angle), at: Double(step) * 0.02)
            guard case let .scroll(x, y) = effect else { return XCTFail("Step \(step)") }
            XCTAssertEqual(x, 0)
            let expected = 0.4 * Double.pi / 8 * 1050
            XCTAssertEqual(y, step == 17 ? -expected : expected, accuracy: 1e-8)
        }
        XCTAssertNil(lift(at: 0.36))
    }

    func testCircularScrollPreservesTapsAndUsesFullInitialTurnAndScrollSettings() {
        circularScroll = true
        options.tapToClick = true
        XCTAssertNil(frame(0.5, 0.9, at: 0))
        XCTAssertNil(frame(0.52, 0.9, at: 0.02))
        XCTAssertEqual(lift(at: 0.07), .tap)
        XCTAssertNil(frame(0.5, 0.9, at: 1))
        XCTAssertNil(frame(0.53, 0.9, at: 1.02))
        guard case let .scroll(0, y) = frame(0.6, 0.89, at: 1.04) else { return XCTFail() }
        XCTAssertGreaterThan(y, 0)
        XCTAssertNil(lift(at: 1.08))
        options.natural = false
        options.scrolling = 0.5
        XCTAssertNil(frame(0.5, 0.9, at: 2))
        XCTAssertEqual(frame(0.6, 0.89, at: 2.04), .scroll(0, -y / 2))
        XCTAssertNil(lift(at: 2.08))
    }

    func testCircularScrollLeavesCenterAndRadialPointerStrokesAlone() {
        circularScroll = true
        XCTAssertNil(frame(0.5, 0.5, at: 0))
        guard case .move = frame(0.9, 0.5, at: 0.02) else { return XCTFail() }
        guard case .move = frame(0.89, 0.6, at: 0.04) else { return XCTFail() }
        XCTAssertNil(lift(at: 0.06))
        XCTAssertNil(frame(0.9, 0.5, at: 1))
        guard case .move = frame(0.8, 0.51, at: 1.02) else { return XCTFail() }
        guard case .move = frame(0.8, 0.7, at: 1.04) else { return XCTFail() }
        XCTAssertNil(lift(at: 1.06))
        options.edgeScroll = false
        XCTAssertNil(frame(0.9, 0.5, at: 2))
        guard case .move = frame(0.89, 0.6, at: 2.02) else { return XCTFail() }
    }

    func testCircularScrollReanchorsAfterCenterAndDiscontinuousPositions() {
        circularScroll = true
        XCTAssertNil(frame(0.9, 0.5, at: 0))
        guard case .scroll = frame(0.89, 0.6, at: 0.02) else { return XCTFail() }
        XCTAssertNil(frame(0.5, 0.5, at: 0.04))
        XCTAssertNil(frame(0.1, 0.5, at: 0.06))
        XCTAssertNil(frame(0.9, 0.5, at: 0.08))
        guard case .scroll = frame(0.89, 0.6, at: 0.10) else { return XCTFail() }
    }

    func testPressOnRimCancelsPendingAndActiveScrollAndAllowsDrag() {
        circularScroll = true
        options.tapToClick = true
        for start in [0.0, 1.0] {
            XCTAssertNil(frame(0.9, 0.5, at: start))
            if start == 1 {
                guard case .scroll = frame(0.89, 0.6, at: 1.01) else { return XCTFail() }
            }
            pad.click(true, at: start + 0.02)
            XCTAssertNil(frame(0.85, 0.7, at: start + 0.04))
            guard case .move = frame(0.8, 0.8, at: start + 0.06) else { return XCTFail() }
            pad.click(false, at: start + 0.08)
            XCTAssertNil(lift(at: start + 0.09))
        }
    }

    func testRingPressResetsPointerAnchorAndSuppressesTapUntilRelease() {
        options.tapToClick = true
        circularScroll = true
        XCTAssertNil(frame(0.4, 0.4, at: 0))
        pad.click(true, at: 0.01, input: .ringRight)
        XCTAssertNil(frame(0.9, 0.5, at: 0.02))
        XCTAssertNil(lift(at: 0.03))
        pad.click(false, at: 0.04, input: .ringRight)
        XCTAssertNil(frame(0.8, 0.5, at: 0.05))
        XCTAssertNil(lift(at: 0.10))
        XCTAssertNil(frame(0.5, 0.5, at: 0.25))
        XCTAssertEqual(lift(at: 0.32), .tap)
    }

    func testOnlyCenterCanDragAndChangingOptionsPreservesHeldButtons() {
        pad.click(true, at: 0)
        pad.click(true, at: 0.01, input: .ringLeft)
        pad.cancelStroke()
        XCTAssertNil(frame(0.6, 0.3, at: 0.02))
        XCTAssertNil(frame(0.8, 0.3, at: 0.03))
        pad.click(false, at: 0.04, input: .ringLeft)
        XCTAssertNil(frame(0.85, 0.5, at: 0.05))
        guard case .move = frame(0.90, 0.5, at: 0.06) else { return XCTFail("Expected center drag") }
    }

    func testCircularScrollDoesNotOverrideTwoFingerScrollOrDedicatedModes() {
        circularScroll = true
        for count in [2, 1] {
            options.mode = count == 2 ? .pointer : .scroll
            XCTAssertNil(frame(0.9, 0.5, at: 0, count: count))
            guard case let .scroll(x, y) = frame(0.8, 0.7, at: 0.02, count: count) else { return XCTFail() }
            XCTAssertLessThan(x, 0)
            XCTAssertEqual(y, 2 * x, accuracy: 1e-8)
            XCTAssertNil(lift(at: 0.04))
        }
        options.mode = .swipes
        XCTAssertNil(frame(0.9, 0.5, at: 1))
        XCTAssertEqual(frame(0.8, 0.8, at: 1.03), .swipe(.swipeUp))
    }

    func testFingerCountChangesReanchorAndNeverTap() {
        options.tapToClick = true
        XCTAssertNil(frame(0.25, 0.25, at: 0))
        XCTAssertNil(frame(0.5, 0.5, at: 0.02, count: 2))
        guard case let .scroll(x, y) = frame(0.6, 0.4, at: 0.04, count: 2) else { return XCTFail() }
        XCTAssertGreaterThan(x, 0)
        XCTAssertGreaterThan(y, 0)
        XCTAssertNil(frame(0.25, 0.25, at: 0.06))
        XCTAssertNil(lift(at: 0.08))
    }

    func testDedicatedScrollUsesBothAxesAndHonorsDirectionAndSpeed() {
        options.mode = .scroll
        XCTAssertNil(frame(0.5, 0.5, at: 0))
        guard case let .scroll(x, y) = frame(0.75, 0.75, at: 0.04) else { return XCTFail() }
        XCTAssertGreaterThan(x, 0)
        XCTAssertLessThan(y, 0)
        XCTAssertNil(lift(at: 0.08))
        options.natural = false
        options.scrolling = 0.5
        XCTAssertNil(frame(0.5, 0.5, at: 1))
        XCTAssertEqual(frame(0.75, 0.75, at: 1.04), .scroll(-x / 2, -y / 2))
    }

    func testSwipeUsesDominantAxisAndFiresOncePerStroke() {
        options.mode = .swipes
        let directions: [(Double, Double, Control)] = [
            (0.9, 0.55, .swipeRight), (0.1, 0.55, .swipeLeft),
            (0.55, 0.9, .swipeUp), (0.55, 0.1, .swipeDown)
        ]
        for (index, gesture) in directions.enumerated() {
            let t = Double(index)
            XCTAssertNil(frame(0.5, 0.5, at: t))
            XCTAssertNil(frame(0.6, 0.6, at: t + 0.01))
            XCTAssertEqual(frame(gesture.0, gesture.1, at: t + 0.03), .swipe(gesture.2))
            XCTAssertNil(frame(1 - gesture.0, 1 - gesture.1, at: t + 0.06))
            XCTAssertNil(lift(at: t + 0.08))
        }
    }

    func testTimestampGapsAndReversalCannotJumpOrTap() {
        options.tapToClick = true
        for next in [0.99, 1.2] {
            XCTAssertNil(frame(0.1, 0.1, at: 1))
            XCTAssertNil(frame(0.7, 0.7, at: next))
            XCTAssertNil(lift(at: next + 0.04))
        }
    }

    func testStaleAndOutOfOrderLiftsNeverTap() {
        options.tapToClick = true
        XCTAssertNil(frame(0.5, 0.5, at: 0))
        XCTAssertNil(lift(at: 0.20))
        XCTAssertNil(frame(0.5, 0.5, at: 1))
        XCTAssertNil(frame(0.5, 0.5, at: 1.07))
        XCTAssertNil(lift(at: 1.05))
        XCTAssertNil(frame(0.5, 0.5, at: 2))
        XCTAssertNil(frame(0.5, 0.5, at: 2.10))
        XCTAssertEqual(lift(at: 2.20), .tap)
    }

    func testInvalidFingerCountCannotFinishATap() {
        options.tapToClick = true
        XCTAssertNil(frame(0.5, 0.5, at: 0))
        XCTAssertNil(frame(0, 0, at: 0.05, count: -1))
        XCTAssertNil(lift(at: 0.06))
    }

    func testPhysicalClickConsumesSwipeUntilLift() {
        options.mode = .swipes
        XCTAssertNil(frame(0.2, 0.5, at: 0))
        pad.click(true, at: 0.01)
        XCTAssertNil(frame(0.6, 0.5, at: 0.02))
        pad.click(false, at: 0.03)
        XCTAssertNil(frame(0.9, 0.5, at: 0.04))
        XCTAssertNil(lift(at: 0.05))
        pad.click(true, at: 0.50)
        XCTAssertNil(frame(0.2, 0.5, at: 0.51))
        pad.click(false, at: 0.52)
        XCTAssertNil(frame(0.7, 0.5, at: 0.53))
        XCTAssertNil(lift(at: 0.54))
        XCTAssertNil(frame(0.2, 0.5, at: 1))
        XCTAssertEqual(frame(0.6, 0.5, at: 1.04), .swipe(.swipeRight))
    }

    func testOffCancelsPendingContact() {
        options.tapToClick = true
        XCTAssertNil(frame(0.2, 0.2, at: 0))
        options.mode = .off
        XCTAssertNil(frame(0.7, 0.7, at: 0.02))
        options.mode = .pointer
        XCTAssertNil(lift(at: 0.04))
    }

    func testMalformedFramesCancelPendingTap() {
        options.tapToClick = true
        let samples: [(Double, Double, Double)] = [
            (.nan, 0.5, 0.02), (0.5, .infinity, 0.02), (0.5, 0.5, .nan),
            (-1, 0.5, 0.02), (0.5, 2, 0.02)
        ]
        for (x, y, time) in samples {
            XCTAssertNil(frame(0.5, 0.5, at: 0))
            XCTAssertNil(frame(x, y, at: time))
            XCTAssertNil(lift(at: 0.05))
        }
    }
}
