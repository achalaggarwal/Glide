import AppKit
import SwiftUI
import GlideCore

struct AssignmentEditor: View {
    @ObservedObject var model: GlideModel
    let input: Control
    let app: String
    let maxHeight: CGFloat
    let showMicrophoneSetup: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var draft: Assignment
    @State private var recording = false
    @State private var confirmPower = false
    private let hasClickpad: Bool
    @State private var restoreMapping = false

    init(model: GlideModel, input: Control, app: String, maxHeight: CGFloat, showMicrophoneSetup: @escaping () -> Void) {
        self.showMicrophoneSetup = showMicrophoneSetup
        self.model = model
        self.input = input
        self.app = app
        self.maxHeight = maxHeight
        self.hasClickpad = model.hasClickpad
        _draft = State(initialValue: model.assignment(input, app: app))
    }

    private var canSave: Bool { !recording && draft.press.isComplete && draft.hold.isComplete }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(input.label(hasClickpad: hasClickpad), systemImage: input.symbol(hasClickpad: hasClickpad))
                    .font(.title2.weight(.semibold))
                Spacer()
                if input == .siri {
                    let changed = restoreMapping || draft != model.assignment(input, app: app)
                    Button(changed ? "Save & Open Microphone…" : "Microphone…") {
                        if changed { save() } else { dismiss() }
                        showMicrophoneSetup()
                    }
                    .disabled(!canSave)
                }
            }
            actions
            Divider()
            HStack {
                Button(app.isEmpty ? "Restore Default" : "Use All Apps", action: restore)
                    .disabled(recording || !model.config.customized(input, app: app))
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    if input == .power && (draft.press != .none || draft.hold != .none) {
                        confirmPower = true
                    } else { save() }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(!canSave)
            }
        }
        .padding(20)
        .frame(width: 460)
        // Fit both editors at their natural height until the actions need to scroll.
        .frame(maxHeight: maxHeight)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear { model.editing = true }
        .onDisappear { model.editing = false }
        .alert("Assign the Power button?", isPresented: $confirmPower) {
            Button("Assign", action: save)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("macOS may also put your Mac to sleep when you press Power.")
        }
    }

    private var actions: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                ActionPicker(title: input.isSwipe ? "Action" : "Press", value: $draft.press, recording: $recording)
                if !input.isSwipe {
                    Divider()
                    ActionPicker(title: "Hold", value: $draft.hold, recording: $recording)
                    if draft.hold == .none && draft.press.canRepeat {
                        Toggle("Repeat while held", isOn: $draft.repeats)
                    }
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            // Restoring Siri replaces the draft, including its disclosure defaults.
            .id(restoreMapping)
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private func restore() {
        if input == .siri {
            var inherited = model.config
            inherited.assign(nil, to: input, app: app)
            draft = inherited.assignment(input, app: app)
            restoreMapping = true
            return
        }
        model.config.assign(nil, to: input, app: app)
        dismiss()
    }

    private var normalized: Assignment {
        var value = draft
        if input.isSwipe { value.hold = .none }
        if input.isSwipe || !value.press.canRepeat || value.hold != .none { value.repeats = false }
        return value
    }

    private func save() {
        var updated = model.config
        if restoreMapping { updated.assign(nil, to: input, app: app) }
        if input != .siri || draft != updated.assignment(input, app: app) {
            updated.assign(normalized, to: input, app: app)
        }
        if updated != model.config { model.config = updated }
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
        VStack(alignment: .trailing, spacing: 9) {
            HStack {
                Text(title).font(.headline)
                Spacer()
                Picker(title, selection: Binding(get: { value.kind }, set: { if value.kind != $0 { value = $0.initial } })) {
                    ForEach(Kind.allCases, id: \.self) { kind in Text(kind.rawValue).tag(kind) }
                }.labelsHidden().frame(width: 265, alignment: .trailing).disabled(recording)
            }
            switch value {
            case .key(let chord):
                ShortcutEditor(chord: chord, recording: $recording) { value = .key($0) }
                    .id(value.kind)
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
