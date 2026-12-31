import Carbon.HIToolbox
import CoreGraphics
import GlideCore

/// The editor and Help describe the same physical shortcuts. Persist only
/// the ordinary KeyChord so a preset can be edited like a recorded shortcut.
struct ShortcutPreset: Identifiable {
    let name: String
    let chord: KeyChord
    var id: KeyChord { chord }

    static let all: [Self] = [
        .init("Mission Control", .maskControl, kVK_UpArrow),
        .init("App Exposé", .maskControl, kVK_DownArrow),
        .init("Previous desktop", .maskControl, kVK_LeftArrow),
        .init("Next desktop", .maskControl, kVK_RightArrow),
        .init("Show desktop", .maskSecondaryFn, kVK_F11),
        .init("Switch apps", .maskCommand, kVK_Tab),
        .init("Spotlight", .maskCommand, kVK_Space),
        .init("Lock screen", [.maskControl, .maskCommand], kVK_ANSI_Q)
    ]

    private init(_ name: String, _ modifiers: CGEventFlags, _ code: Int) {
        self.name = name
        chord = KeyChord(CGKeyCode(code), flags: modifiers.rawValue)
    }

    static func matching(_ chord: KeyChord) -> Self? {
        all.first { $0.chord.code == chord.code && $0.chord.resolvedFlags == chord.resolvedFlags }
    }

    var keycaps: [String] {
        let flags = CGEventFlags(rawValue: chord.flags)
        var keys: [String] = []
        if flags.contains(.maskControl) { keys.append("⌃ Control") }
        if flags.contains(.maskCommand) { keys.append("⌘ Command") }
        if flags.contains(.maskSecondaryFn) { keys.append("fn") }
        return keys + [chord.keyName]
    }
}
