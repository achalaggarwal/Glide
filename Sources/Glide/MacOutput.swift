import AppKit
import GlideCore
import IOKit.hidsystem

/// Called on the main thread. The private event source keeps Glide's simulated
/// key and button state separate from the hardware keyboard and mouse.
final class MacOutput {
    var onError: (String) -> Void = { _ in }

    private let source = CGEventSource(stateID: .privateState)
    private let cursor: () -> CGPoint?
    private let post: (CGEvent) -> Void
    private var held: [Action: Int] = [:]
    private var modifiers: CGEventFlags = []
    private var clicks: [MouseButton: Click] = [:]
    private var lastMousePoint: CGPoint?
    private var motion = Fractions()
    private var scrolling = Fractions()

    init(cursor: @escaping () -> CGPoint? = { CGEvent(source: nil)?.location },
         post: @escaping (CGEvent) -> Void = { $0.post(tap: .cghidEventTap) }) {
        self.cursor = cursor
        self.post = post
        source?.localEventsSuppressionInterval = 0
    }

    func begin(_ action: Action) {
        switch action {
        case .none, .toggleMode: break
        case .key, .media, .mouse:
            held[action, default: 0] += 1
            guard held[action] == 1 else { return }
            send(action, down: true)
        case .text(let text): typeText(text)
        case .open(let target): open(target)
        case .shortcut(let name): run("/usr/bin/shortcuts", ["run", name])
        case .shell(let command): run("/bin/zsh", ["-c", command])
        }
    }

    func end(_ action: Action) {
        guard let count = held[action] else { return }
        if count > 1 {
            held[action] = count - 1
            return
        }
        held.removeValue(forKey: action)
        send(action, down: false)
    }

    func repeatPress(_ action: Action) {
        guard held[action] != nil else { return }
        send(action, down: true, repeating: true)
    }

    func releaseAll() {
        for action in held.keys {
            held.removeValue(forKey: action)
            send(action, down: false)
        }
        clicks.removeAll()
        lastMousePoint = nil
        motion = Fractions()
        scrolling = Fractions()
    }

    private func send(_ action: Action, down: Bool, repeating: Bool = false) {
        switch action {
        case .key(let chord):
            if down && !repeating { updateModifiers() }
            if chord.modifier == nil {
                key(chord.code, down: down, flags: modifiers, repeating: repeating)
            }
            if !down { updateModifiers() }
        case .mouse(let button) where !repeating:
            mouse(button, down: down)
        case .media(let key):
            media(key, down: down, repeating: repeating)
        default: break
        }
    }

    // MARK: Keyboard

    // Compare physical keys separately. Releasing one side must preserve
    // the shared flag for any shortcut that still holds the opposite side.
    private func updateModifiers() {
        var desired: CGEventFlags = []
        for case .key(let chord) in held.keys {
            desired.formUnion(chord.resolvedFlags)
        }
        for modifier in ModifierKey.all {
            let down = desired.contains(modifier.bit)
            guard down != modifiers.contains(modifier.bit) else { continue }
            modifier.set(down, in: &modifiers)
            key(modifier.id, down: down, flags: modifiers)
        }
    }

    private func key(_ code: CGKeyCode, down: Bool, flags: CGEventFlags, repeating: Bool = false) {
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down) else { return }
        event.flags = flags
        if repeating { event.setIntegerValueField(.keyboardEventAutorepeat, value: 1) }
        post(event)
    }

    private func typeText(_ text: String) {
        // Quartz keyboard events fit 20 UTF-16 units. Keep surrogate pairs
        // together and leave the clipboard untouched.
        var buffer: [UniChar] = []
        func flush() {
            guard !buffer.isEmpty else { return }
            for down in [true, false] {
                guard let event = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down) else { return }
                event.flags = []
                event.keyboardSetUnicodeString(stringLength: buffer.count, unicodeString: buffer)
                post(event)
            }
            buffer.removeAll(keepingCapacity: true)
        }
        for scalar in text.unicodeScalars {
            if buffer.count + scalar.utf16.count > 20 { flush() }
            buffer.append(contentsOf: scalar.utf16)
        }
        flush()
    }

    private func media(_ key: MediaKey, down: Bool, repeating: Bool) {
        let code: Int32 = switch key {
        case .playPause: NX_KEYTYPE_PLAY
        case .next: NX_KEYTYPE_NEXT
        case .previous: NX_KEYTYPE_PREVIOUS
        case .volumeUp: NX_KEYTYPE_SOUND_UP
        case .volumeDown: NX_KEYTYPE_SOUND_DOWN
        case .mute: NX_KEYTYPE_MUTE
        case .brightnessUp: NX_KEYTYPE_BRIGHTNESS_UP
        case .brightnessDown: NX_KEYTYPE_BRIGHTNESS_DOWN
        }
        // NX auxiliary controls pack the key, direction and repeat bit into data1.
        let direction = Int(down ? NX_KEYDOWN : NX_KEYUP) << 8
        let data = (Int(code) << 16) | direction | (repeating ? 1 : 0)
        let event = NSEvent.otherEvent(
            with: .systemDefined, location: .zero, modifierFlags: .init(rawValue: UInt(direction)),
            timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: 0, context: nil,
            subtype: Int16(NX_SUBTYPE_AUX_CONTROL_BUTTONS), data1: data, data2: -1
        )
        if let event = event?.cgEvent { post(event) }
    }

    // MARK: Trackpad

    private struct Click {
        let point: CGPoint
        let time: TimeInterval
        let count: Int64
    }

    private func mouse(_ button: MouseButton, down: Bool) {
        // A cursor query can fail during sleep or logout. Only release a
        // button we pressed, at the last posted position if necessary.
        guard down || clicks[button] != nil else { return }
        let spec = button.quartz
        let type = down ? spec.down : spec.up
        guard let point = cursor() ?? (down ? nil : lastMousePoint),
              let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point,
                                  mouseButton: spec.button) else {
            if down { clicks[button] = nil }
            return
        }
        if down {
            let now = ProcessInfo.processInfo.systemUptime
            let interval = NSEvent.doubleClickInterval
            var count: Int64 = 1
            if let last = clicks[button], now - last.time <= (interval > 0 ? interval : 0.5),
               hypot(point.x - last.point.x, point.y - last.point.y) <= 4 {
                count += last.count
            }
            clicks[button] = Click(point: point, time: now, count: count)
        }
        lastMousePoint = point
        event.setIntegerValueField(.mouseEventClickState, value: clicks[button]?.count ?? 1)
        event.flags = modifiers
        post(event)
    }

    func move(dx: Double, dy: Double) {
        guard let delta = motion.take(dx, dy), let point = cursor() else { return }
        // Keep both ends in Quartz's global coordinate system. Displays can
        // extend above or to the left of the primary display.
        let target = CGPoint(x: point.x + Double(delta.x), y: point.y + Double(delta.y))
        let drag = [MouseButton.left, .right, .middle].first { held[.mouse($0)] != nil && clicks[$0] != nil }
        let event = CGEvent(mouseEventSource: source, mouseType: drag?.quartz.drag ?? .mouseMoved,
                            mouseCursorPosition: target, mouseButton: drag?.quartz.button ?? .left)
        guard let event else { return }
        lastMousePoint = target
        event.setIntegerValueField(.mouseEventDeltaX, value: Int64(delta.x))
        event.setIntegerValueField(.mouseEventDeltaY, value: Int64(delta.y))
        if let drag { event.setIntegerValueField(.mouseEventClickState, value: clicks[drag]?.count ?? 1) }
        event.flags = modifiers
        post(event)
    }

    func scroll(dx: Double, dy: Double) {
        guard let delta = scrolling.take(dx, dy),
              let event = CGEvent(scrollWheelEvent2Source: source, units: .pixel, wheelCount: 2,
                                  wheel1: delta.y, wheel2: delta.x, wheel3: 0) else { return }
        event.flags = modifiers
        post(event)
    }

    // Carry fractional movement across frames so a very slow swipe still moves.
    private struct Fractions {
        var x = 0.0
        var y = 0.0

        mutating func take(_ dx: Double, _ dy: Double) -> (x: Int32, y: Int32)? {
            guard let px = Int32(exactly: (x + dx).rounded(.toNearestOrEven)),
                  let py = Int32(exactly: (y + dy).rounded(.toNearestOrEven)) else { return nil }
            x += dx - Double(px)
            y += dy - Double(py)
            return (px, py) == (0, 0) ? nil : (px, py)
        }
    }

    // MARK: Local actions

    private func open(_ target: String) {
        let path = (target as NSString).expandingTildeInPath
        let url: URL
        if path.hasPrefix("/") {
            url = URL(filePath: path, directoryHint: .inferFromPath)
        } else if let link = URL(string: target), link.scheme != nil {
            url = link
        } else if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: target) {
            url = app
        } else {
            run("/usr/bin/open", ["-a", target])
            return
        }
        NSWorkspace.shared.open(url, configuration: .init()) { [weak self] _, error in
            if let error { self?.report(error.localizedDescription) }
        }
    }

    private func run(_ executable: String, _ arguments: [String]) {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: executable)
            process.arguments = arguments
            process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            process.terminationHandler = { [weak self] child in
                guard child.terminationStatus != 0 else { return }
                let name = (executable as NSString).lastPathComponent
                self?.report("\(name) exited with status \(child.terminationStatus).")
            }
            do { try process.run() }
            catch { self?.report(error.localizedDescription) }
        }
    }

    private func report(_ message: String) {
        DispatchQueue.main.async { [weak self] in self?.onError(message) }
    }
}

private extension MouseButton {
    var quartz: (button: CGMouseButton, down: CGEventType, up: CGEventType, drag: CGEventType) {
        switch self {
        case .left: (.left, .leftMouseDown, .leftMouseUp, .leftMouseDragged)
        case .right: (.right, .rightMouseDown, .rightMouseUp, .rightMouseDragged)
        case .middle: (.center, .otherMouseDown, .otherMouseUp, .otherMouseDragged)
        }
    }
}
