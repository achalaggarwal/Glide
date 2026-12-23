import Carbon.HIToolbox
import CoreGraphics
import IOKit.hidsystem

/// A physical key has a unique device bit and a shared, side-independent flag.
/// Keep both in KeyChord.flags so existing settings need no schema change.
public struct ModifierKey: Identifiable {
    public let id: CGKeyCode
    public let flag: CGEventFlags
    public let bit: CGEventFlags
    public let peer: CGEventFlags
    public let right: Bool

    private init(_ code: Int, _ flag: CGEventFlags, _ bit: Int32, _ peer: Int32, right: Bool = false) {
        id = CGKeyCode(code)
        self.flag = flag
        self.bit = CGEventFlags(rawValue: UInt64(bit))
        self.peer = CGEventFlags(rawValue: UInt64(peer))
        self.right = right
    }

    public static let all: [Self] = [
        .init(kVK_Control, .maskControl, NX_DEVICELCTLKEYMASK, NX_DEVICERCTLKEYMASK),
        .init(kVK_RightControl, .maskControl, NX_DEVICERCTLKEYMASK, NX_DEVICELCTLKEYMASK, right: true),
        .init(kVK_Option, .maskAlternate, NX_DEVICELALTKEYMASK, NX_DEVICERALTKEYMASK),
        .init(kVK_RightOption, .maskAlternate, NX_DEVICERALTKEYMASK, NX_DEVICELALTKEYMASK, right: true),
        .init(kVK_Shift, .maskShift, NX_DEVICELSHIFTKEYMASK, NX_DEVICERSHIFTKEYMASK),
        .init(kVK_RightShift, .maskShift, NX_DEVICERSHIFTKEYMASK, NX_DEVICELSHIFTKEYMASK, right: true),
        .init(kVK_Command, .maskCommand, NX_DEVICELCMDKEYMASK, NX_DEVICERCMDKEYMASK),
        .init(kVK_RightCommand, .maskCommand, NX_DEVICERCMDKEYMASK, NX_DEVICELCMDKEYMASK, right: true),
        .init(kVK_Function, .maskSecondaryFn, Int32(CGEventFlags.maskSecondaryFn.rawValue), 0)
    ]

    public static func key(_ code: CGKeyCode) -> Self? { all.first { $0.id == code } }

    public func set(_ down: Bool, in flags: inout CGEventFlags) {
        if down {
            flags.formUnion([flag, bit])
        } else {
            flags.remove(bit)
            if peer.isEmpty || !flags.contains(peer) { flags.remove(flag) }
        }
    }
}

public extension KeyChord {
    var modifier: ModifierKey? { ModifierKey.key(code) }

    /// Resolve each binding separately before merging held keys. A legacy ⌘
    /// shortcut and an explicit right Command can then be held independently.
    var resolvedFlags: CGEventFlags {
        var result = CGEventFlags(rawValue: flags)
        modifier?.set(true, in: &result)
        for key in ModifierKey.all where !key.right && result.contains(key.flag) {
            if result.intersection([key.bit, key.peer]).isEmpty {
                result.insert(key.bit)
            }
        }
        return result
    }
}
