import Foundation

public enum PadEffect: Equatable {
    case move(Double, Double), scroll(Double, Double), swipe(Control), tap
}

/// Relative motion from a tiny absolute pad. A stroke owns its mode until
/// lift, so moving across the edge never changes a drag into a scroll.
public struct TouchEngine {
    private static let tapDuration = 0.025...0.24
    private enum Ring { case pending, active }

    private struct Stroke {
        var x: Double, y: Double, time: Double
        let startX: Double, startY: Double, startTime: Double
        let fingers: Int
        var mode: PadMode
        var canTap: Bool
        var ring: Ring?
        var sentSwipe = false
        var speed = 0.0
    }
    private var stroke: Stroke?
    private var held: Set<Control> = []
    private var clicked: Bool { !held.isEmpty }
    private var ringHeld: Bool { held.contains(where: \.isRing) }
    private var lastClick = -Double.infinity

    public init() {}

    public mutating func cancelStroke() { stroke = nil }

    public mutating func click(_ down: Bool, at time: Double, input: Control = .click) {
        guard input == .click || input.isRing else { return }
        if down { held.insert(input) } else { held.remove(input) }
        lastClick = time
        // Only a center press can drag. Drop the old pointer anchor even
        // when the contact lifts while a direction is held.
        if ringHeld { stroke = nil; return }
        stroke?.canTap = false
        if down { stroke?.sentSwipe = true }
        if down, stroke?.mode == .scroll { stroke = nil }
    }

    public mutating func sample(x: Double, y: Double, count: Int, at time: Double,
                                options: PadOptions, circularScroll: Bool = false) -> PadEffect? {
        guard !ringHeld, options.mode != .off, time.isFinite, count >= 0 else { stroke = nil; return nil }
        guard count > 0 else {
            defer { stroke = nil }
            guard let s = stroke, s.canTap, options.tapToClick, !clicked,
                  time >= s.time, time - s.time < 0.15,
                  Self.tapDuration.contains(time - s.startTime) else { return nil }
            return .tap
        }
        guard x.isFinite, y.isFinite, (-0.1...1.1).contains(x), (-0.1...1.1).contains(y) else {
            stroke = nil
            return nil
        }

        guard var s = stroke, s.fingers == count, time >= s.time, time - s.time < 0.15 else {
            let edge = options.mode == .pointer && options.edgeScroll && !clicked && count == 1
            let ring = edge && circularScroll && time - lastClick > 0.10
                && (0.36...0.56).contains(hypot(x - 0.5, y - 0.5))
            let scrolling = (!clicked && count >= 2) || (edge && !circularScroll && x >= 0.80) || ring
            let mode: PadMode = options.mode == .pointer && scrolling ? .scroll : options.mode
            // Both the right edge and circular rim still accept taps.
            let canTap = options.tapToClick && options.mode == .pointer && stroke == nil
                && count == 1 && !clicked && time - lastClick > 0.10
            stroke = Stroke(x: x, y: y, time: time, startX: x, startY: y, startTime: time,
                            fingers: count, mode: mode, canTap: canTap,
                            ring: ring ? .pending : nil, sentSwipe: clicked)
            return nil
        }
        let previousX = s.ring == .pending ? s.startX : s.x
        let previousY = s.ring == .pending ? s.startY : s.y
        let dx = x - s.x, dy = s.y - y // Quartz +y is down
        let length = hypot(dx, dy)
        let dt = max(1 / 240.0, time - s.time)
        s.x = x
        s.y = y
        s.time = time
        let across = x - s.startX, up = y - s.startY
        let travel = hypot(across, up)
        if time - s.startTime > Self.tapDuration.upperBound || travel > 0.043 {
            s.canTap = false
        }
        defer { stroke = s }
        if s.canTap { return nil }

        if s.ring == .pending {
            // Distinguish a turn along the rim from a pointer stroke toward
            // the center. Commit once and keep that choice through lift.
            guard travel >= 0.055 else { return nil }
            let startRadius = hypot(s.startX - 0.5, s.startY - 0.5)
            let radius = hypot(x - 0.5, y - 0.5)
            if radius >= 0.30 && abs(radius - startRadius) <= travel * 0.5 {
                s.ring = .active
            } else {
                s.ring = nil
                s.mode = .pointer
            }
        }

        switch s.mode {
        case .pointer:
            // Small corrections stay precise. Fast strokes can cross a large display.
            if length < 0.001 { return nil }
            s.speed += (length / dt - s.speed) * min(1, dt / 0.025)
            let gain = (580 + min(1, s.speed / 3.5) * 2400) * options.tracking
            return .move(dx * gain, dy * gain)
        case .scroll:
            let gain = 1050 * options.scrolling * (options.natural ? 1 : -1)
            if s.ring == .active {
                let ax = previousX - 0.5, ay = previousY - 0.5
                let bx = x - 0.5, by = y - 0.5
                // Re-anchor after a dip into the center or a jump across the pad.
                guard hypot(ax, ay) >= 0.30, hypot(bx, by) >= 0.30 else { return nil }
                // Signed shortest angle, clockwise positive to match dragging
                // down the right edge. Scale by the nominal ring radius.
                let turn = atan2(ay * bx - ax * by, ax * bx + ay * by)
                guard abs(turn) <= .pi / 2, abs(turn) >= 0.0025 else { return nil }
                return .scroll(0, turn * 0.4 * gain)
            }
            guard length >= 0.001 else { return nil }
            let verticalOnly = options.mode == .pointer && count == 1
            return .scroll(verticalOnly ? 0 : dx * gain, dy * gain)
        case .swipes:
            guard !s.sentSwipe, !clicked, max(abs(across), abs(up)) >= 0.24 else { return nil }
            s.sentSwipe = true
            if abs(across) > abs(up) { return .swipe(across > 0 ? .swipeRight : .swipeLeft) }
            return .swipe(up > 0 ? .swipeUp : .swipeDown)
        case .off: return nil
        }
    }
}
