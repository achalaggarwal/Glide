import AppKit
import Carbon.HIToolbox

/// Remember the keyboard owner, never the contents or role of a field.
/// The application's own Paste command resolves the first responder.
struct DictationTarget {
    private let check: () -> Bool
    private let write: (String) -> Bool

    init(isCurrent: @escaping () -> Bool, insert: @escaping (String) -> Bool) {
        check = isCurrent
        write = insert
    }

    var isCurrent: Bool { Thread.isMainThread && check() }

    func insert(_ text: String, trailingSpace: Bool = false) -> Bool {
        let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !line.isEmpty, !line.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }),
              isCurrent else { return false }
        return write(line + (trailingSpace ? " " : ""))
    }

    static func capture() -> Self? {
        guard Thread.isMainThread,
              let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier > 0 else { return nil }
        return capture(board: .general, allowed: {
            !app.isTerminated && NSWorkspace.shared.frontmostApplication == app &&
                AXIsProcessTrusted() && !IsSecureEventInputEnabled()
        }, keyboardOwner: focusedApplicationPID, post: { event, pid in event.postToPid(pid) })
    }

    // Spotlight can take keyboard focus without activating its application.
    // NSWorkspace still names the app underneath. Query only the keyboard
    // owner so a paste doesn't depend on a field exposing an editable role.
    private static func focusedApplicationPID() -> pid_t? {
        let system = AXUIElementCreateSystemWide()
        // This lookup runs on the main thread at the start of a hold. The
        // system-wide timeout affects this process, so reset it after the call.
        guard AXUIElementSetMessagingTimeout(system, 0.12) == .success else { return nil }
        defer { AXUIElementSetMessagingTimeout(system, 0) }
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(system, kAXFocusedApplicationAttribute as CFString, &value)
        guard result == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        var pid: pid_t = 0
        guard AXUIElementGetPid(value as! AXUIElement, &pid) == .success else { return nil }
        return pid
    }

    static func capture(board: NSPasteboard, allowed: @escaping () -> Bool,
                        keyboardOwner: @escaping () -> pid_t?,
                        post: @escaping (CGEvent, pid_t) -> Void) -> Self? {
        guard Thread.isMainThread, allowed(), let pid = keyboardOwner(), pid > 0 else { return nil }
        // Never fall back to the underlying app if the panel closes or focus
        // becomes unavailable during recognition or the clipboard write.
        return pasteTarget(board: board, isCurrent: { allowed() && keyboardOwner() == pid }) {
            post($0, pid)
        }
    }

    static func pasteTarget(board: NSPasteboard, isCurrent: @escaping () -> Bool,
                            post: @escaping (CGEvent) -> Void) -> Self {
        Self(isCurrent: isCurrent) { text in
            let key = CGKeyCode(kVK_ANSI_V)
            guard let down = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: true),
                  let up = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: false) else { return false }
            down.flags = .maskCommand
            up.flags = .maskCommand
            // Never read or restore an older clipboard over a subsequent Copy.
            board.prepareForNewContents(with: .currentHostOnly)
            guard board.setString(text, forType: .string), isCurrent() else { return false }
            post(down)
            post(up)
            return true
        }
    }
}
