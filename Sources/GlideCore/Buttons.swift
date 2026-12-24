import Foundation

public enum Effect: Equatable {
    case begin(Action), end(Action), repeatPress(Action)
}

/// An immediate mapping runs at the down edge. Only an explicit alternate
/// hold action delays a press. Keep the binding captured at down across app changes.
public struct ButtonEngine {
    private struct Press {
        let assignment: Assignment
        var active: Action
        var deadline: Double?
    }
    private var pressed: [Control: Press] = [:]
    public init() {}

    public var nextDeadline: Double? {
        pressed.values.compactMap(\.deadline).min()
    }

    public mutating func down(_ input: Control, _ assignment: Assignment, at now: Double) -> [Effect] {
        down(input, assignment, at: now, holdSeconds: 0.4)
    }

    public mutating func down(_ input: Control, _ assignment: Assignment, at now: Double,
                              holdSeconds: Double) -> [Effect] {
        guard pressed[input] == nil else { return [] }
        let deferred = assignment.hold != .none
        let active = deferred ? Action.none : assignment.press
        let repeats = assignment.repeats && active.canRepeat
        let delay = deferred ? min(1.5, max(0.18, holdSeconds)) : 0.35
        pressed[input] = Press(assignment: assignment, active: active,
                               deadline: deferred || repeats ? now + delay : nil)
        return active == .none ? [] : [.begin(active)]
    }

    public mutating func advance(to now: Double) -> [Effect] {
        var result: [Effect] = []
        for input in Control.buttons {
            guard var p = pressed[input], let deadline = p.deadline, now >= deadline else { continue }
            if p.active == .none {
                p.active = p.assignment.hold
                p.deadline = nil
                result.append(.begin(p.active))
            } else {
                result.append(.repeatPress(p.active))
                p.deadline = now + 0.075
            }
            pressed[input] = p
        }
        return result
    }

    public mutating func up(_ input: Control, at now: Double) -> [Effect] {
        guard let p = pressed.removeValue(forKey: input) else { return [] }
        if p.active != .none { return [.end(p.active)] }
        // A delayed main-run-loop timer must not turn a long hold into a tap.
        let longPress = p.deadline.map { now >= $0 } ?? false
        let action = longPress ? p.assignment.hold : p.assignment.press
        return action == .none ? [] : [.begin(action), .end(action)]
    }

    /// Release just this control without dispatching a pending tap or hold.
    public mutating func cancel(_ input: Control) -> [Effect] {
        guard let p = pressed.removeValue(forKey: input), p.active != .none else { return [] }
        return [.end(p.active)]
    }

    public mutating func cancel() -> [Effect] {
        defer { pressed.removeAll() }
        return pressed.values.compactMap { $0.active == .none ? nil : .end($0.active) }
    }
}
