import AppKit
import SwiftUI
import GlideCore

struct AssignmentEditor: View {
    @ObservedObject var model: GlideModel
    let input: Control
    let app: String
    @Environment(\.dismiss) private var dismiss
    @State private var draft: Assignment
    @State private var recording = false
    @State private var confirmPower = false
    private let hasClickpad: Bool

    init(model: GlideModel, input: Control, app: String) {
        self.model = model
        self.input = input
        self.app = app
        self.hasClickpad = model.hasClickpad
        _draft = State(initialValue: model.config.assignment(input, app: app))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 19) {
            Label(input.label(hasClickpad: hasClickpad), systemImage: input.symbol(hasClickpad: hasClickpad))
                .font(.title2.weight(.semibold))
            ActionPicker(title: input.isSwipe ? "Action" : "Press", value: $draft.press, recording: $recording)
            if !input.isSwipe {
                Divider()
                ActionPicker(title: "Hold", value: $draft.hold, recording: $recording)
                if draft.hold == .none && draft.press.canRepeat {
                    Toggle("Repeat while held", isOn: $draft.repeats)
                }
            }
            Divider()
            HStack {
                Button(app.isEmpty ? "Restore Default" : "Use All Apps") {
                    model.config.assign(nil, to: input, app: app)
                    dismiss()
                }.disabled(!model.config.customized(input, app: app))
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    if input == .power && (draft.press != .none || draft.hold != .none) {
                        confirmPower = true
                    } else { save() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(recording || !draft.press.isComplete || !draft.hold.isComplete)
            }
        }
        .padding(24)
        .frame(width: 460)
        .onAppear { model.editing = true }
        .onDisappear { model.editing = false }
        .alert("Assign the Power button?", isPresented: $confirmPower) {
            Button("Assign", action: save)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("macOS may also put your Mac to sleep when you press Power.")
        }
    }

    private func save() {
        if input.isSwipe { draft.hold = .none }
        if input.isSwipe || !draft.press.canRepeat || draft.hold != .none { draft.repeats = false }
        model.config.assign(draft, to: input, app: app)
        dismiss()
    }
}

private enum Kind: String, CaseIterable {
    case none = "None", key = "Keyboard shortcut", modifier = "Modifier key"
    case mouse = "Mouse button", media = "Media key"
    case toggleMode = "Toggle pointer / scroll", open = "Open app, file or URL"
    case shortcut = "Run Shortcut", text = "Type text", shell = "Shell command"

    var initial: Action {
        switch self {
        case .none: .none
        case .key: .key(KeyChord(36))
        case .modifier: .key(KeyChord(55))
        case .mouse: .mouse(.left)
        case .media: .media(.playPause)
        case .open: .open("")
        case .shortcut: .shortcut("")
        case .text: .text("")
        case .shell: .shell("")
        case .toggleMode: .toggleMode
        }
    }
}

private extension Action {
    var kind: Kind {
        switch self {
        case .none: .none
        case .key(let chord): chord.modifier != nil && chord.flags == 0 ? .modifier : .key
        case .mouse: .mouse
        case .media: .media
        case .text: .text
        case .open: .open
        case .shell: .shell
        case .shortcut: .shortcut
        case .toggleMode: .toggleMode
        }
    }

    var isComplete: Bool {
        switch self {
        case .shell(let s), .open(let s), .shortcut(let s):
            !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .text(let s): !s.isEmpty
        default: true
        }
    }
}

private struct ActionPicker: View {
    let title: String
    @Binding var value: Action
    @Binding var recording: Bool

    var body: some View {
        VStack(alignment: .trailing, spacing: 12) {
            HStack {
                Text(title).fontWeight(.medium)
                Spacer()
                Picker(title, selection: Binding(get: { value.kind }, set: { value = $0.initial })) {
                    ForEach(Kind.allCases, id: \.self) { kind in Text(kind.rawValue).tag(kind) }
                }.labelsHidden().frame(width: 265, alignment: .trailing).disabled(recording)
            }
            switch value {
            case .key(let chord):
                ChordPicker(chord: chord, recording: $recording) { value = .key($0) }
            case .mouse(let button):
                Picker("Button", selection: Binding(get: { button }, set: { value = .mouse($0) })) {
                    ForEach(MouseButton.allCases, id: \.self) { Text($0.label).tag($0) }
                }.labelsHidden().frame(width: 265, alignment: .trailing)
            case .media(let key):
                Picker("Media", selection: Binding(get: { key }, set: { value = .media($0) })) {
                    ForEach(MediaKey.allCases, id: \.self) { Text($0.label).tag($0) }
                }.labelsHidden().frame(width: 265, alignment: .trailing)
            case .open(let path):
                HStack {
                    TextField("App, file path or URL", text: Binding(get: { path }, set: { value = .open($0) }))
                    Button("Choose…") {
                        let panel = NSOpenPanel()
                        panel.canChooseDirectories = true
                        if panel.runModal() == .OK, let target = panel.url { value = .open(target.path) }
                    }
                }
            case .shortcut(let name):
                TextField("Shortcut name", text: Binding(get: { name }, set: { value = .shortcut($0) }))
            case .text(let text):
                TextField("Text", text: Binding(get: { text }, set: { value = .text($0) }), axis: .vertical)
                    .lineLimit(2...5)
            case .shell(let command):
                TextField("zsh command", text: Binding(get: { command }, set: { value = .shell($0) }), axis: .vertical)
                    .lineLimit(2...5).font(.system(.body, design: .monospaced))
            default: EmptyView()
            }
        }.textFieldStyle(.roundedBorder)
    }
}

private struct ChordPicker: View {
    let chord: KeyChord
    @Binding var recording: Bool
    let save: (KeyChord) -> Void
    @State private var monitor: Any?

    var body: some View {
        VStack(alignment: .trailing, spacing: 10) {
            HStack(spacing: 8) {
                if chord.modifier != nil && chord.flags == 0 {
                    Picker("Modifier key", selection: Binding(get: { chord.code }, set: { save(KeyChord($0)) })) {
                        ForEach(ModifierKey.all) { key in Text(key.name).tag(key.id) }
                    }.labelsHidden()
                } else {
                    keyMenu
                }
                Button(monitor == nil ? "Record" : "Stop") {
                    if monitor == nil { start() } else { stop() }
                }.disabled(recording && monitor == nil)
                .tint(monitor == nil ? nil : Color.red)
            }
            if chord.modifier == nil || chord.flags != 0 {
                HStack(spacing: 4) {
                    ForEach(ModifierKey.all) { key in
                        Toggle(key.shortName, isOn: Binding(
                            get: { chord.resolvedFlags.contains(key.bit) },
                            set: { save(chord.setting(key, down: $0)) }
                        ))
                        .toggleStyle(.button)
                        .accessibilityLabel(key.name)
                        .help(key.name)
                        .disabled(chord.code == key.id || recording)
                    }
                }.controlSize(.small)
            }
        }
        .onDisappear { stop() }
    }

    private var keyMenu: some View {
        Menu(chord.keyName) {
            keyList([36, 48, 49, 51, 53, 76, 117, 123, 124, 125, 126, 115, 119, 116, 121])
            Divider()
            Menu("Letters & symbols") { keyList(KeyChord.keys.keys.filter { $0 < 48 || $0 == 50 }.sorted {
                KeyChord.keys[$0]! < KeyChord.keys[$1]!
            }) }
            Menu("Function keys") { keyList([122,120,99,118,96,97,98,100,101,109,103,111,105,107,113,106,64,79,80,90]) }
            Menu("Modifiers") {
                ForEach(ModifierKey.all) { key in
                    Button(key.name) { save(KeyChord(key.id)) }
                }
            }
            Menu("Number pad") { keyList(KeyChord.keys.keys.filter { (65...92).contains($0) }.sorted()) }
        }.frame(width: 160)
    }

    private func keyList(_ codes: [UInt16]) -> some View {
        ForEach(codes, id: \.self) { code in
            Button(KeyChord.keys[code] ?? "") { save(KeyChord(code, flags: chord.flags)) }
        }
    }

    private func start() {
        // A modifier by itself is committed on release, leaving time for a chord.
        var recorder = ShortcutRecorder()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown]) { event in
            let flags = CGEventFlags(rawValue: UInt64(event.modifierFlags.rawValue))
            if let result = recorder.receive(code: event.keyCode, flags: flags, type: event.type) {
                save(result)
                stop()
            }
            return event.type == .keyDown ? nil : event
        }
        recording = monitor != nil
    }

    private func stop() {
        guard let monitor else { return }
        NSEvent.removeMonitor(monitor)
        self.monitor = nil
        recording = false
    }
}
