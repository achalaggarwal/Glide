import AppKit
import Carbon.HIToolbox

/// Remember the field, never its contents. A delayed result must still belong
/// to the same editable control in the same foreground process.
struct DictationTarget {
    private let check: () -> Bool
    private let write: (String) -> Bool

    init(isCurrent: @escaping () -> Bool, insert: @escaping (String) -> Bool) {
        check = isCurrent
        write = insert
    }

    var isCurrent: Bool { Thread.isMainThread && check() }

    func insert(_ text: String, separate: Bool = false) -> Bool {
        // Dictation is a single utterance. Never turn whitespace into a
        // submit, tab or other keyboard command.
        let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !line.isEmpty, !line.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }),
              isCurrent else { return false }
        return write(separate ? " " + line : line)
    }

    static func capture() -> Self? {
        guard let field = Field.focused() else { return nil }
        let current = { Field.focused() == field }
        return Self(isCurrent: current) { text in
            switch field.method {
            case .replaceSelection:
                // Never retry a failed write with keystrokes. A timeout can
                // mean the app already accepted the replacement.
                return AXUIElementSetAttributeValue(field.element, kAXSelectedTextAttribute as CFString,
                                                    text as CFString) == .success
            case .type:
                return type(text, isCurrent: current) { $0.postToPid(field.pid) }
            }
        }
    }

    // Some browser fields expose a writable value but no selection setter.
    // Reuse Glide's Unicode chunks and never replace the entire field value.
    static func type(_ text: String, isCurrent: @escaping () -> Bool, post: @escaping (CGEvent) -> Void) -> Bool {
        var sent = false
        var active = true
        let output = MacOutput(post: { event in
            guard active else { return }
            if event.type == .keyDown && !isCurrent() {
                active = false
                return
            }
            post(event)
            sent = true
        })
        output.begin(.text(text))
        return active && sent
    }

    enum Method {
        case replaceSelection, type

        init?(role: String, subrole: String?, enabled: Bool, writableSelection: Bool,
              writableValue: Bool, hasRange: Bool) {
            guard enabled, [kAXTextAreaRole, kAXTextFieldRole, kAXComboBoxRole].contains(role),
                  subrole?.localizedCaseInsensitiveContains("secure") != true,
                  subrole?.localizedCaseInsensitiveContains("password") != true else { return nil }
            if writableSelection { self = .replaceSelection }
            else if writableValue && hasRange { self = .type }
            else { return nil }
        }
    }

    private struct Field: Equatable {
        let pid: pid_t
        let element: AXUIElement
        let method: Method

        static func focused() -> Self? {
            guard Thread.isMainThread, AXIsProcessTrusted(), !IsSecureEventInputEnabled(),
                  let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
                  pid > 0, pid != getpid() else { return nil }
            let app = AXUIElementCreateApplication(pid)
            // Bound a hung app's individual replies without changing the
            // process-wide Accessibility timeout.
            AXUIElementSetMessagingTimeout(app, 0.15)
            func focusedElement() -> AXUIElement? {
                var focused: CFTypeRef?
                guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
                      let focused, CFGetTypeID(focused) == AXUIElementGetTypeID() else { return nil }
                return (focused as! AXUIElement)
            }
            guard let element = focusedElement() else { return nil }
            AXUIElementSetMessagingTimeout(element, 0.15)
            var owner: pid_t = 0
            guard AXUIElementGetPid(element, &owner) == .success, owner == pid else { return nil }

            func attribute(_ name: String) -> CFTypeRef? {
                var value: CFTypeRef?
                guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
                return value
            }
            func writable(_ name: String) -> Bool? {
                var result: DarwinBoolean = false
                switch AXUIElementIsAttributeSettable(element, name as CFString, &result) {
                case .success: return result.boolValue
                case .attributeUnsupported: return false
                default: return nil
                }
            }
            func hasSelectionRange() -> Bool {
                guard let value = attribute(kAXSelectedTextRangeAttribute),
                      CFGetTypeID(value) == AXValueGetTypeID() else { return false }
                var range = CFRange()
                return AXValueGetValue(value as! AXValue, .cfRange, &range) && range.location >= 0 && range.length >= 0
            }

            var subrole: CFTypeRef?
            switch AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &subrole) {
            case .success: guard subrole is String else { return nil }
            case .attributeUnsupported, .noValue: break
            default: return nil
            }
            guard let role = attribute(kAXRoleAttribute) as? String,
                  attribute(kAXIsEditableAttribute) as? Bool != false,
                  let replace = writable(kAXSelectedTextAttribute),
                  let method = Method(role: role, subrole: subrole as? String,
                                      enabled: attribute(kAXEnabledAttribute) as? Bool == true,
                                      writableSelection: replace, writableValue: !replace && writable(kAXValueAttribute) == true,
                                      hasRange: !replace && hasSelectionRange()),
                  focusedElement() == element, !IsSecureEventInputEnabled(),
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return nil }
            return Self(pid: pid, element: element, method: method)
        }
    }
}
