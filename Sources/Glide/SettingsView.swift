import AppKit
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers
import GlideCore

enum SectionTab: String, CaseIterable {
    case buttons = "Buttons", pad = "Trackpad"
    case microphone = "Microphone"
    case transcriptions = "Transcriptions"
    case test = "Test"

    static func visible(includesDictation: Bool) -> [Self] {
        allCases.filter { includesDictation || $0 != .transcriptions }
    }

    static let initial = SectionTab.buttons
}

struct SettingsView: View {
    @ObservedObject var model: GlideModel
    @State private var section: SectionTab
    @State private var launch: MicrophoneLaunch
    let showHelp: () -> Void

    init(model: GlideModel, launch: MicrophoneLaunch = .controls, showHelp: @escaping () -> Void) {
        self.model = model
        self.showHelp = showHelp
        _section = State(initialValue: launch.section)
        _launch = State(initialValue: launch)
    }

    @State private var app = ""
    @State private var editor: Control?
    @State private var hover: Control?
    @State private var pairing = false
    @State private var confirmRemove = false
    @State private var loginItem = LaunchAtLogin()
    @State private var showClickpad = false
    @Environment(\.colorScheme) private var scheme
    private var color: Color { scheme == .dark ? Color(white: 0.19) : Color(white: 0.995) }

    private var hasTranscriptions: Bool { TinyASR.available || model.dictating }

    var body: some View {
        HStack(spacing: 0) {
            ZStack(alignment: .bottom) {
                RemoteView(activity: model.activity, highlight: editor, hasClickpad: model.hasClickpad,
                           menuRing: model.remoteModel == .a1962, hover: $hover) { input in
                    if model.testing { section = .buttons }
                    showClickpad = input == .click || input.isRing
                    edit(input)
                }
                .frame(width: 235, height: 566)
                .offset(y: model.product == nil ? -5 : 7)
                if model.product == nil {
                    Picker("Siri Remote generation", selection: $model.previewGeneration) {
                        ForEach(RemoteGeneration.allCases, id: \.self) { generation in
                            Text(generation.name).tag(generation)
                        }
                    }
                    .labelsHidden().pickerStyle(.menu).controlSize(.small)
                    .frame(width: 207).padding(.bottom, 13)
                }
            }
            .background(LinearGradient(colors: scheme == .dark
                ? [Color(white: 0.23), Color(white: 0.13)]
                : [Color(red: 0.93, green: 0.94, blue: 0.955), Color(red: 0.835, green: 0.85, blue: 0.88)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing))

            VStack(alignment: .leading, spacing: 0) {
                header
                Picker("Section", selection: $section) {
                    ForEach(SectionTab.visible(includesDictation: hasTranscriptions), id: \.self) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden().pickerStyle(.segmented).controlSize(hasTranscriptions ? .regular : .large)
                .padding(.top, 19).padding(.bottom, 14)
                switch section {
                case .buttons:
                    profile
                    if model.hasClickpad {
                        mappings(showClickpad ? Control.clickpad : Control.clickpadRemoteButtons)
                    } else {
                        mappings(Control.touchSurfaceButtons)
                    }
                case .pad: trackpad
                case .microphone, .transcriptions:
                    MicrophonePanel(model: model, microphone: model.microphone, color: color, launch: launch,
                                    transcriptions: section == .transcriptions,
                                    showSetup: { section = .microphone }, showControls: { section = .buttons })
                        .id(section)
                case .test: TestPanel(model: model, activity: model.activity)
                }
                Spacer(minLength: 0)
                footer
            }
            .overlay(alignment: .bottom) {
                if section != .transcriptions && model.dictating {
                    LiveTranscriptOverlay(microphone: model.microphone)
                }
            }
            .padding(.horizontal, 28)
            .padding(.vertical, 24)
            .frame(width: 487, height: 566)
        }
        .frame(width: 722, height: 566)
        .background(Color(nsColor: .windowBackgroundColor))
        .ignoresSafeArea()
        .onChange(of: section) { _, selection in
            hover = nil
            if selection != .microphone { launch = .controls }
            if (selection == .test) != model.testing { model.testing = selection == .test }
        }
        .onChange(of: hasTranscriptions) { _, visible in
            if !visible && section == .transcriptions { section = .microphone }
        }
        .onChange(of: model.testing) { _, testing in
            if !testing && section == .test { section = .buttons }
        }
        .onChange(of: model.hasClickpad) { _, _ in
            hover = nil
            showClickpad = false
        }
        .sheet(item: $editor) { input in
            AssignmentEditor(model: model, input: input, app: app) { section = .microphone }
        }
        .sheet(isPresented: $pairing) {
            PairRemoteView(model: model, testButtons: { section = .test }) {
                openSettings("com.apple.BluetoothSettings")
            }
        }
        .alert("Remove \(model.config.apps[app] ?? "app") mappings?", isPresented: $confirmRemove) {
            Button("Remove", role: .destructive) {
                model.config.removeApp(app)
                app = ""
            }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Glide", isPresented: Binding(get: { model.issue != nil }, set: { if !$0 { model.issue = nil } })) {
            Button("OK") { model.issue = nil }
        } message: { Text(model.issue ?? "") }
    }

    private var header: some View {
        HStack(spacing: 9) {
            Text(GlideApp.title).font(.system(size: 25, weight: .semibold, design: .rounded))
            Spacer()
            Circle().fill(model.paused || model.hidError != nil ? .orange : model.product == nil ? Color.secondary.opacity(0.5) : .green)
                .frame(width: 7, height: 7)
            Text(model.status).foregroundStyle(.secondary)
            if let battery = model.battery {
                HStack(spacing: 5) {
                    Image(systemName: battery.symbol)
                        .foregroundStyle(battery.charging ? Color.green : battery.percent <= 15 ? .red : .secondary)
                    Text("\(battery.percent)%").monospacedDigit()
                }
                .padding(.leading, 4)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Remote battery")
                .accessibilityValue(battery.label)
            }
            if model.paused {
                Button("Resume") { model.paused = false }
            } else if model.hidError != nil {
                Button("Retry") { model.restart() }
            } else if model.product == nil {
                Button("Pair…") { pairing = true }
            }
        }.frame(height: 33)
    }

    private var profile: some View {
        HStack {
            Menu {
                Button("All Apps") { app = "" }
                ForEach(model.config.apps.keys.sorted(), id: \.self) { id in
                    Button(model.config.apps[id] ?? id) { app = id }
                }
                Divider()
                Button("Add App…", action: addApp)
                if !app.isEmpty { Button("Remove App…", role: .destructive) { confirmRemove = true } }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "square.grid.2x2")
                    Text(model.config.apps[app] ?? "All Apps").lineLimit(1).fontWeight(.medium)
                    Image(systemName: "chevron.down").font(.caption.weight(.semibold))
                }.contentShape(Rectangle())
            }.menuStyle(.borderlessButton).menuIndicator(.hidden)
            Button(action: addApp) { Image(systemName: "plus").padding(4) }
                .buttonStyle(.plain).accessibilityLabel("Add App")
            Spacer()
            if model.hasClickpad && section == .buttons {
                Picker("Button group", selection: $showClickpad) {
                    Text("Remote").tag(false)
                    Text("Clickpad").tag(true)
                }.labelsHidden().pickerStyle(.segmented).fixedSize()
            }
        }.frame(height: 25).padding(.bottom, 10)
    }

    private func addApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.prompt = "Add"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard let id = Bundle(url: url)?.bundleIdentifier else { model.issue = "This app has no bundle identifier."; return }
        model.config.addApp(id: id, name: url.deletingPathExtension().lastPathComponent)
        app = id
    }

    private func edit(_ input: Control) {
        if input == .siri && model.dictating { section = .transcriptions }
        else if input == .siri && model.handsFreeEnabled { section = .microphone }
        else { editor = input }
    }

    private func mappings(_ inputs: [Control]) -> some View {
        VStack(spacing: 0) {
            ForEach(inputs) { input in
                let value = model.assignment(input, app: app)
                let audio = input == .siri && (model.dictating || model.handsFreeEnabled)
                let audioName = model.dictating ? "Dictate in English" : "Glide Microphone"
                Button { edit(input) } label: {
                    HStack(spacing: 11) {
                        Image(systemName: input.symbol(hasClickpad: model.hasClickpad)).frame(width: 20).foregroundStyle(.secondary)
                        Text(input.label(hasClickpad: model.hasClickpad)).fontWeight(.medium)
                        Spacer(minLength: 8)
                        if !audio && !app.isEmpty && model.config.customized(input, app: app) {
                            Circle().fill(Color.accentColor).frame(width: 5, height: 5)
                        }
                        Text(audio ? audioName : value.press.label)
                            .foregroundStyle(!audio && value.press == .none ? .tertiary : .secondary)
                            .lineLimit(1).truncationMode(.middle).layoutPriority(-1)
                        if !audio && input == .siri && model.config.microphoneEnabled(for: model.remoteModel) {
                            Image(systemName: "mic.fill").foregroundStyle(.secondary)
                                .accessibilityLabel("Unmute Glide Microphone while held")
                        }
                        if !audio && value.hold != .none {
                            Image(systemName: "timer").foregroundStyle(.secondary).help("Hold for " + value.hold.label)
                        }
                        Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 14)
                    .frame(height: inputs.count > 7 ? 39 : 45)
                    .background(hover == input ? Color.accentColor.opacity(0.08) : .clear)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain).onHover { hover = $0 ? input : nil }
                if input != inputs.last { Divider().padding(.leading, 45) }
            }
        }
        .background(color, in: RoundedRectangle(cornerRadius: 13))
        .clipShape(RoundedRectangle(cornerRadius: 13))
        .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(.primary.opacity(0.08)))
    }

    private var trackpad: some View {
        VStack(alignment: .leading, spacing: 14) {
            Picker("Mode", selection: $model.config.pad.mode) {
                ForEach(PadMode.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
            }.padding(.top, 5)
            if model.config.pad.mode == .swipes {
                profile.padding(.bottom, -10)
                mappings(Control.swipes)
            } else if model.config.pad.mode != .off {
                VStack(alignment: .leading, spacing: 14) {
                    if model.config.pad.mode == .pointer {
                        Toggle("Tap to click", isOn: $model.config.pad.tapToClick)
                            .toggleStyle(.checkbox).controlSize(.regular)
                        Divider()
                        slider("Pointer speed", $model.config.pad.tracking)
                        Divider()
                    }
                    slider("Scroll speed", $model.config.pad.scrolling)
                    if model.config.pad.mode == .pointer {
                        Divider()
                        switchRow(model.hasClickpad ? "Circular scrolling" : "Scroll along right edge", $model.config.pad.edgeScroll)
                    }
                    switchRow("Natural scrolling", $model.config.pad.natural)
                }
                .toggleStyle(.switch).controlSize(.small).padding(16)
                .background(color, in: RoundedRectangle(cornerRadius: 13))
                .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(.primary.opacity(0.08)))
            }
            if model.product != nil && !model.paused && model.trusted && !model.touchReady {
                Button("Reconnect Trackpad") { model.restart() }
            }
        }
    }

    private func switchRow(_ label: String, _ value: Binding<Bool>) -> some View {
        HStack {
            Text(label)
            Spacer()
            Toggle(label, isOn: value).labelsHidden()
        }
    }

    private func slider(_ name: String, _ value: Binding<Double>) -> some View {
        HStack {
            Text(name).frame(width: 110, alignment: .leading)
            Slider(value: value, in: 0.2...3, step: 0.1).accessibilityLabel(name)
            Text(value.wrappedValue.formatted(.number.precision(.fractionLength(1))) + "×")
                .monospacedDigit().frame(width: 38, alignment: .trailing)
        }.frame(height: 28)
    }

    private var needsAccessibility: Bool {
        if section == .microphone && !TinyASR.available { return false }
        return !model.trusted
    }

    private var footer: some View {
        HStack(spacing: 12) {
            if needsAccessibility {
                Button("Allow Accessibility…") {
                    let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
                    if !AXIsProcessTrustedWithOptions(options) { openSettings("com.apple.preference.security?Privacy_Accessibility") }
                }.buttonStyle(.borderedProminent)
            } else if model.hidError == kIOReturnNotPermitted || model.hidError == kIOReturnNotPrivileged {
                Button("Input Monitoring…") { openSettings("com.apple.preference.security?Privacy_ListenEvent") }
            } else if section == .buttons {
                Menu {
                    ForEach([0.25, 0.4, 0.6, 0.8, 1], id: \.self) { delay in
                        Button("\(Int(delay * 1000)) ms") { model.config.holdSeconds = delay }
                    }
                } label: {
                    Label("Hold \(Int(model.config.holdSeconds * 1000)) ms", systemImage: "timer")
                }.menuStyle(.borderlessButton).fixedSize()
            } else if section == .pad {
                Button("Restore Trackpad Defaults") { model.config.pad = PadOptions() }.buttonStyle(.link)
            }
            Spacer(minLength: 0)
            Toggle("Launch at Login", isOn: Binding(get: { loginItem.isEnabled }, set: changeLoginItem))
                .toggleStyle(.checkbox)
                .fixedSize()
                .onAppear { loginItem.refresh() }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    loginItem.refresh()
                }
            Button(action: showHelp) {
                Image(systemName: "questionmark.circle").font(.system(size: 17)).frame(width: 26, height: 26)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Glide Help")
            .help("Glide Help")
            .keyboardShortcut("?", modifiers: .command)
            Menu {
                Button(model.paused ? "Resume" : "Pause") { model.paused.toggle() }
                Button("Reconnect") { model.restart() }
                Button("Bluetooth Settings…") { openSettings("com.apple.BluetoothSettings") }
                Divider()
                Button("Quit " + GlideApp.title) { NSApp.terminate(nil) }
            } label: {
                Image(systemName: "ellipsis.circle").font(.system(size: 17)).frame(width: 26, height: 26)
            }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().accessibilityLabel("Glide menu")
        }.frame(height: 32)
    }

    private func changeLoginItem(_ enabled: Bool) {
        do {
            try loginItem.setEnabled(enabled)
        } catch LaunchAtLogin.ChangeError.requiresApproval {
            SMAppService.openSystemSettingsLoginItems()
        } catch LaunchAtLogin.ChangeError.unchanged {
            model.issue = "macOS didn’t change Glide’s login setting."
        } catch {
            model.issue = "Couldn’t change Launch at Login. " + error.localizedDescription
        }
    }

    private func openSettings(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:" + pane) { NSWorkspace.shared.open(url) }
    }
}

private struct TestPanel: View {
    @ObservedObject var model: GlideModel
    @ObservedObject var activity: RemoteActivity
    var body: some View {
        VStack(spacing: 16) {
            HStack {
                Label("Buttons", systemImage: model.product != nil && model.hidError == nil && !model.paused ? "checkmark.circle.fill" : "circle")
                Spacer()
                Label("Trackpad", systemImage: model.touchReady ? "checkmark.circle.fill" : "circle")
                Spacer()
                Label("Output off", systemImage: "pause.fill")
            }.foregroundStyle(.secondary)
            ZStack {
                Canvas { context, size in
                    for x in stride(from: 12.0, to: size.width, by: 16) {
                        for y in stride(from: 12.0, to: size.height, by: 16) {
                            context.fill(Path(ellipseIn: CGRect(x: x, y: y, width: 2, height: 2)),
                                         with: .color(.secondary.opacity(0.34)))
                        }
                    }
                }
                if let p = activity.contact {
                    GeometryReader { proxy in
                        Circle().fill(Color.accentColor).frame(width: 22, height: 22)
                            .position(x: 12 + p.x * (proxy.size.width - 24), y: 12 + p.y * (proxy.size.height - 24))
                    }
                }
            }.frame(height: 252).background(.background, in: RoundedRectangle(cornerRadius: 14))
            if let last = model.lastInput {
                Label(last.label(hasClickpad: model.hasClickpad), systemImage: last.symbol(hasClickpad: model.hasClickpad))
                    .font(.title2.weight(.medium))
            }
        }.padding(.top, 10)
    }
}
