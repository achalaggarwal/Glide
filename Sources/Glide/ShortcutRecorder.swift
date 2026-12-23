import AppKit
import GlideCore

extension KeyChord {
    func setting(_ key: ModifierKey, down: Bool) -> Self {
        var active = resolvedFlags
        if down { active.subtract(key.peer) }
        key.set(down, in: &active)
        modifier?.set(false, in: &active)
        return Self(code, flags: active.rawValue)
    }
}

/// A local AppKit monitor provides both device-independent and hardware bits.
/// Track physical key codes as well, since some events supply only generic flags.
struct ShortcutRecorder {
    private var held: CGEventFlags = []

    mutating func receive(code: CGKeyCode, flags: CGEventFlags, type: NSEvent.EventType) -> KeyChord? {
        switch type {
        case .flagsChanged:
            guard let key = ModifierKey.key(code) else { return nil }
            let down = flags.intersection([key.bit, key.peer]).isEmpty
                ? flags.contains(key.flag) && !held.contains(key.bit)
                : flags.contains(key.bit)
            let wasHeld = held.contains(key.bit)
            key.set(down, in: &held)
            guard wasHeld && !down else { return nil }
            return KeyChord(code, flags: held.rawValue)
        case .keyDown:
            var selected: CGEventFlags = []
            for key in ModifierKey.all where flags.contains(key.flag) {
                // Arrow and function keys can set Fn without a physical Fn press.
                if key.peer.isEmpty && !held.contains(key.bit) { continue }
                let bits = flags.intersection([key.bit, key.peer])
                if bits.contains(key.bit) || (bits.isEmpty && held.contains(key.bit)) {
                    key.set(true, in: &selected)
                } else if bits.isEmpty && held.intersection([key.bit, key.peer]).isEmpty {
                    selected.insert(key.flag)
                }
            }
            return KeyChord(code, flags: selected.rawValue)
        default:
            return nil
        }
    }
}
