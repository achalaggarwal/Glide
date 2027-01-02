import AppKit
import GlideCore
import SwiftUI

struct ShortcutEditor: View {
    let chord: KeyChord
    @Binding var recording: Bool
    let save: (KeyChord) -> Void
    @State private var monitor: Any?
    @State private var editingKeys: Bool

    init(chord: KeyChord, recording: Binding<Bool>, save: @escaping (KeyChord) -> Void) {
        self.chord = chord
        _recording = recording
        self.save = save
        _editingKeys = State(initialValue: ShortcutPreset.matching(chord) == nil)
    }

    private var modifierOnly: Bool { chord.modifier != nil && chord.flags == 0 }

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                if modifierOnly {
                    Picker("Modifier key", selection: Binding(get: { chord.code }, set: { save(KeyChord($0)) })) {
                        ForEach(ModifierKey.all) { key in Text(key.name).tag(key.id) }
                    }
                    .labelsHidden()
                    .disabled(recording)
                } else {
                    presets
                        .fixedSize()
                        .disabled(recording)
                    Spacer(minLength: 0)
                    Text(chord.label)
                        .font(.system(.title3, design: .rounded, weight: .semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .padding(.horizontal, 9)
                        .frame(minWidth: 42, minHeight: 27)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                        .accessibilityLabel("Current shortcut")
                        .accessibilityValue(chord.label)
                        .help(chord.label)
                }
                Button(monitor == nil ? "Record" : "Stop",
                       systemImage: monitor == nil ? "record.circle" : "stop.circle.fill") {
                    if monitor == nil { start() } else { stop() }
                }
                .fixedSize()
                .disabled(recording && monitor == nil)
                .tint(monitor == nil ? nil : Color.red)
            }
            if !modifierOnly {
                Divider()
                DisclosureGroup("Edit keys", isExpanded: $editingKeys) {
                    manualKeys.padding(.top, 4)
                }
                .disabled(recording)
            }
        }
        .padding(12)
        .background(.background, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.primary.opacity(0.08)))
        .onReceive(NotificationCenter.default.publisher(for: .glideWillSuspend)) { _ in stop() }
        .onDisappear { stop() }
    }

    private var presets: some View {
        let selected = ShortcutPreset.matching(chord)
        return Menu(selected?.name ?? "Presets") {
            ForEach(ShortcutPreset.all) { preset in
                let title = "\(preset.name)   \(preset.chord.label)"
                Button {
                    save(preset.chord)
                    editingKeys = false
                } label: {
                    if selected?.id == preset.id {
                        Label(title, systemImage: "checkmark")
                    } else {
                        Text(title)
                    }
                }
            }
        }
        .accessibilityLabel("Shortcut presets")
        .accessibilityValue(selected?.name ?? "Custom")
    }

    private var manualKeys: some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Text("Key").fontWeight(.medium)
                Spacer()
                keyMenu.frame(minWidth: 120, alignment: .trailing)
                ForEach(ModifierKey.all.filter { $0.peer.isEmpty }) { function in
                    modifierButton(function, title: function.symbol)
                }
            }
            HStack(spacing: 8) {
                ForEach(ModifierKey.all.filter { !$0.right && !$0.peer.isEmpty }) { left in
                    VStack(spacing: 5) {
                        Text(left.display.name).font(.callout)
                        HStack(spacing: 2) {
                            modifierButton(left, title: "L")
                            if let right = ModifierKey.all.first(where: { $0.bit == left.peer }) {
                                modifierButton(right, title: "R")
                            }
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
            }
        }
    }

    private func modifierButton(_ key: ModifierKey, title: String) -> some View {
        Toggle(title, isOn: Binding(
            get: { chord.resolvedFlags.contains(key.bit) },
            set: { save(chord.setting(key, down: $0)) }
        ))
        .toggleStyle(.button)
        .controlSize(.small)
        .accessibilityLabel(key.name)
        .help(key.name)
        .disabled(chord.code == key.id)
    }

    private var keyMenu: some View {
        Menu(chord.keyName) {
            keyList(Self.commonKeys)
            Divider()
            Menu("Letters & symbols") { keyList(Self.characterKeys) }
            Menu("Function keys") { keyList(Self.functionKeys) }
            Menu("Modifiers") {
                ForEach(ModifierKey.all) { key in
                    Button(key.name) { save(KeyChord(key.id)) }
                }
            }
            Menu("Number pad") { keyList(Self.keypadKeys) }
        }
        .accessibilityLabel("Key")
        .accessibilityValue(chord.keyName)
    }

    static let commonKeys: [UInt16] = [36, 48, 49, 51, 53, 57, 76, 117, 123, 124, 125, 126, 115, 119, 116, 121, 114]
    static let functionKeys: [UInt16] = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 105, 107, 113, 106, 64, 79, 80, 90]
    static let keypadKeys: [UInt16] = [71, 65, 67, 69, 75, 78, 81, 82, 83, 84, 85, 86, 87, 88, 89, 91, 92]
    static let characterKeys = KeyChord.keys.keys
        .filter { !commonKeys.contains($0) && !functionKeys.contains($0) && !keypadKeys.contains($0) }
        .sorted { KeyChord.keys[$0, default: ""] < KeyChord.keys[$1, default: ""] }

    private func keyList(_ codes: [UInt16]) -> some View {
        ForEach(codes, id: \.self) { code in
            Button(KeyChord(code).keyName) { save(KeyChord(code, flags: chord.flags)) }
        }
    }

    private func start() {
        // A modifier by itself is committed on release, leaving time for a chord.
        var recorder = ShortcutRecorder()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown]) { event in
            let flags = CGEventFlags(rawValue: UInt64(event.modifierFlags.rawValue))
            if let result = recorder.receive(code: event.keyCode, flags: flags, type: event.type) {
                save(result)
                editingKeys = ShortcutPreset.matching(result) == nil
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
