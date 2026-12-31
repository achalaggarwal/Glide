import AppKit
import Carbon.HIToolbox

/// Remember the application, never the contents or Accessibility role of
/// a field. The application's own Paste command resolves the first responder.
struct DictationTarget {
    private let check: () -> Bool
    private let write: (String) -> Bool

    init(isCurrent: @escaping () -> Bool, insert: @escaping (String) -> Bool) {
        check = isCurrent
        write = insert
    }

    var isCurrent: Bool { Thread.isMainThread && check() }

    func insert(_ text: String, separate: Bool = false, trailingSpace: Bool = false) -> Bool {
        let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !line.isEmpty, !line.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }),
              isCurrent else { return false }
        return write((separate ? " " : "") + line + (trailingSpace ? " " : ""))
    }

    static func capture() -> Self? {
        guard Thread.isMainThread, AXIsProcessTrusted(), !IsSecureEventInputEnabled(),
              let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier > 0 else { return nil }
        let pid = app.processIdentifier
        let current = {
            !app.isTerminated && NSWorkspace.shared.frontmostApplication == app &&
                AXIsProcessTrusted() && !IsSecureEventInputEnabled()
        }
        return pasteTarget(board: .general, isCurrent: current) { $0.postToPid(pid) }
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
