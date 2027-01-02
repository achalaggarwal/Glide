import SwiftUI
import Security
import GlideCore
import GlideMicIPC
import UniformTypeIdentifiers

struct MicrophoneSetup {
    let id = UUID()
    var helperUnavailable = false
    static let download = URL(string: "https://github.com/achalaggarwal/Glide/releases/latest")!
    static let tools = URL(string: "https://developer.apple.com/download/all/?q=Additional%20Tools%20for%20Xcode")!
    private let installedRuntime = signedRuntimeAvailable(MicrophoneIPC.directory + "/Apple")
    private let externalRuntime = MicrophoneIPC.toolLocations.contains(where: signedRuntimeAvailable)
    private let helper = FileManager.default.isExecutableFile(atPath: MicrophoneIPC.directory + "/GlideMicHelper")
    let installer = MicrophoneInstaller.installer
    let uninstaller = MicrophoneInstaller.uninstaller
    static var hasComponents: Bool {
        [MicrophoneIPC.directory, MicrophoneIPC.driver, "/Library/LaunchDaemons/" + MicrophoneIPC.service + ".plist"]
            .contains { FileManager.default.fileExists(atPath: $0) }
    }
    let managed = hasComponents
    var installed: Bool { installedRuntime && helper }
    var packetLogger: Bool { installedRuntime || externalRuntime }
    let driver = GlideAudioOutput.available
    let matches = installedBuildMatches()
    let driverInstalled = FileManager.default.fileExists(atPath: MicrophoneIPC.driver)
    var canTest: Bool { installed && matches && !helperUnavailable }
    var step: MicrophoneSetupStep {
        .init(packetLogger: packetLogger, matchingHelper: canTest, driverInstalled: driverInstalled,
              input: driver, bundled: installer != nil)
    }
    var available: Bool { step == .ready }
    var diagnostic: String {
        if !installed { return packetLogger ? "Install audio helper" : "PacketLogger required" }
        if !matches { return "Reinstall audio helper for this build" }
        if helperUnavailable { return "XPC unavailable. \(MicrophoneAccess.unavailable)." }
        if driver && driverInstalled { return "Virtual microphone ready" }
        return driverInstalled ? "Virtual input not detected by Core Audio" : "Meter ready"
    }

    // An update can reuse the installed Apple runtime even after the
    // Additional Tools disk is ejected. The installer checks it again.
    private static func signedRuntimeAvailable(_ root: String) -> Bool {
        func signed(_ path: String, identifier: String, directory: Bool = false) -> Bool {
            let url = URL(fileURLWithPath: path, isDirectory: directory)
            var code: SecStaticCode?
            var requirement: SecRequirement?
            let rule = "identifier \"\(identifier)\" and anchor apple"
            guard url.resolvingSymlinksInPath().path == path,
                  SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
                  SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess,
                  let requirement else { return false }
            let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate)
            return SecStaticCodeCheckValidity(code, flags.union(.noNetworkAccess), requirement) == errSecSuccess
        }
        return signed(root + "/Resources/packetlogger", identifier: "com.apple.packetlogger")
            && signed(root + "/Frameworks/PacketDecoder.framework", identifier: "com.apple.PacketDecoder", directory: true)
    }

    // A local build changes the signature pinned in the installed launchd job.
    private static func installedBuildMatches() -> Bool {
        let path = "/Library/LaunchDaemons/" + MicrophoneIPC.service + ".plist"
        guard let data = FileManager.default.contents(atPath: path),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let arguments = plist["ProgramArguments"] as? [String],
              let hash = MicrophoneInstaller.clientHash else { return false }
        let pins = Array(arguments.dropFirst())
        guard arguments.first == MicrophoneIPC.directory + "/GlideMicHelper",
              MicrophoneIPC.clientRequirement(for: pins) != nil else { return false }
        return pins.contains(hash)
    }
}

private enum MicrophoneNotice {
    static let warning = "Each session runs system-wide Bluetooth diagnostics for up to a minute. Other devices’ traffic may be visible and Bluetooth connections may drop."

    static func warning(for remote: RemoteModel, reload: Bool) -> String {
        guard reload else { return warning }
        let retry = remote.hasClickpad ? " If no audio arrives, Glide tries once more while you hold Siri." : ""
        return "Glide reloads Bluetooth settings at the start and end of capture." + retry + " " + warning
    }
}

struct MicrophonePanel: View {
    @ObservedObject var model: GlideModel
    @ObservedObject var microphone: SiriMicrophone
    let color: Color
    let launch: MicrophoneLaunch
    @Binding var section: SectionTab
    @State private var setup = MicrophoneSetup()
    @State private var confirmation: Confirmation?
    @State private var showingDictationSettings = false
    @State private var choosingImage = false
    @State private var openingInstaller = false
    @State private var restart: AudioRestart.State = .idle
    @State private var offeredRestart = false
    @State private var audioGeneration = 0

    private enum Confirmation: Hashable, Identifiable {
        case restart, test(RemoteModel, reload: Bool), select(RemoteModel, MicrophoneMode)
        case reloadOnHold(RemoteModel), uninstall
        var id: Self { self }
    }

    private var mode: MicrophoneMode { MicrophoneMode(model.config, remote: model.remoteModel) }
    private var enabled: Bool { mode != .off }
    private var routeAvailable: Bool { model.dictating ? setup.canTest : setup.available }
    private var testing: Bool { model.mode == .testMicrophone }
    private var ready: Bool {
        model.remoteModel != nil && !model.paused && model.hidError == nil && model.settingsActive
    }

    private var canManage: Bool {
        !testing && canStartTest
    }

    private var canStartTest: Bool {
        !openingInstaller && !restart.busy && !microphone.cleanupPending &&
            microphone.status != .starting && microphone.status != .live && microphone.status != .transcribing
    }

    private var testStatus: String {
        if model.remoteModel == nil { return "Connect a Siri Remote" }
        if testing { return microphone.meterStatus }
        if enabled {
            switch microphone.status {
            case .failed(let message): return message
            case .starting: return "Waiting for audio…"
            case .live: return "Receiving audio"
            case .transcribing: return "Transcribing…"
            case .idle: break
            }
        }
        return mode == .rawAudio ? "Glide Microphone" : "Remote microphone"
    }

    private var monitoring: Bool {
        testing || (enabled && microphone.status == .live)
    }

    var body: some View {
        VStack(spacing: 14) {
            if section == .transcriptions {
                dictationControls
                TranscriptionList(history: model.transcriptions)
                    .background(color, in: RoundedRectangle(cornerRadius: 13))
                    .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(.primary.opacity(0.08)))
                    .padding(.bottom, 14)
            } else {
                microphoneControls
            }
        }
        .padding(.top, 5)
        .disabled(openingInstaller)
        .fileImporter(isPresented: $choosingImage, allowedContentTypes: [.diskImage]) { result in
            guard case .success(let url) = result else { return }
            guard url.pathExtension.lowercased() == "dmg", NSWorkspace.shared.open(url) else {
                model.issue = "Open the Additional Tools for Xcode .dmg from Apple."
                return
            }
        }
        .onDisappear { model.endMicrophoneTest() }
        .onChange(of: model.remoteModel) { _, _ in
            if confirmation != .restart && confirmation != .uninstall { confirmation = nil }
        }
        .task(id: model.settingsActive ? setup.id : nil) {
            // A matching launch daemon plist does not establish a live service.
            // Ignore replies from a previous refresh or a now-active hold.
            let id = setup.id
            guard model.settingsActive, setup.installed, setup.matches, canManage else { return }
            let reachable: Bool = await withCheckedContinuation { continuation in
                MicrophoneAccess.probe { continuation.resume(returning: $0) }
            }
            guard !Task.isCancelled, setup.id == id, model.settingsActive, canManage else { return }
            setup.helperUnavailable = !reachable
            guard reachable else {
                if confirmation != .uninstall { confirmation = nil }
                return
            }

            // Give Core Audio a chance to publish the new device before
            // offering the interruption. Never run a restart on appearance.
            guard launch == .resume, setup.step == .waitForInput, !offeredRestart,
                  !TinyASR.available || mode == .rawAudio else { return }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            guard !Task.isCancelled, setup.id == id, model.settingsActive, NSApp.isActive, !offeredRestart,
                  confirmation == nil, !restart.busy else { return }
            if GlideAudioOutput.available { refreshSetup(); return }
            if canRestart && !model.dictating {
                offeredRestart = true
                confirmation = .restart
            }
        }
        .task(id: model.settingsActive ? audioGeneration : nil) {
            guard model.settingsActive else { return }
            for await _ in GlideAudioOutput.deviceChanges() {
                guard !Task.isCancelled, model.settingsActive else { return }
                if setup.driver != GlideAudioOutput.available { refreshSetup() }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refreshSetup() }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in
            if !setup.canTest { refreshSetup() }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in
            if !setup.canTest { refreshSetup() }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)) { event in
            if let app = event.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
               app.bundleIdentifier == "com.apple.installer" { refreshSetup() }
        }
        .alert(item: $confirmation, content: alert)
    }

    @ViewBuilder private var microphoneControls: some View {
        if setup.canTest || enabled {
            modeControls
        }
        if setup.canTest && (setup.available || setup.step == .waitForInput) {
            card {
                HStack {
                    Label(testStatus, systemImage: "waveform")
                        .fontWeight(.medium)
                        .foregroundStyle(monitoring && microphone.status == .live ? Color.green : .primary)
                    Spacer(minLength: 4)
                    if testing {
                        if microphone.canRepeatReloadTest, let remote = model.remoteModel {
                            Button("Test Again…") { confirmation = .test(remote, reload: true) }
                                .disabled(!ready || !canStartTest || microphone.cleanupFailed)
                        }
                        Button("Stop Test") { model.endMicrophoneTest() }
                    } else {
                        Group {
                            Button("Test with Reload…") {
                                if let remote = model.remoteModel { confirmation = .test(remote, reload: true) }
                            }
                            Button("Test…") {
                                if let remote = model.remoteModel { confirmation = .test(remote, reload: false) }
                            }
                        }
                        .disabled(!ready || !canManage || microphone.cleanupFailed)
                    }
                }
                RemoteWaveform(levels: monitoring ? microphone.levels : []).frame(height: 52)
                RemoteLevelMeter(level: monitoring ? microphone.level : 0)
            }
        }
        if setup.step == .getTools || setup.step == .install || setup.step == .repair {
            card {
                HStack {
                    if setup.helperUnavailable {
                        Label("Audio helper unavailable", systemImage: "exclamationmark.triangle")
                    } else {
                        Label(model.remoteModel.map { "Set Up Microphone · \($0.modelNumber)" } ?? "Set Up Microphone",
                              systemImage: "mic")
                    }
                    Spacer()
                    if setup.helperUnavailable {
                        Button("Check Again") { refreshSetup() }.disabled(!canManage)
                    }
                }
                .fontWeight(.medium)
                Divider()
                if setup.step == .getTools {
                    HStack {
                        Label("Apple PacketLogger", systemImage: "shippingbox")
                        Spacer()
                        Button("Open Disk Image…") { choosingImage = true }
                    }
                    HStack {
                        Link("Download Additional Tools for Xcode ↗", destination: MicrophoneSetup.tools)
                        Spacer()
                        Button("Check Again") { refreshSetup() }
                    }
                } else if setup.step == .install {
                    HStack {
                        Label("PacketLogger", systemImage: "checkmark.circle")
                        Spacer()
                        let action = setup.managed ? "Quit & Update…" : "Quit & Install…"
                        Button(setup.helperUnavailable ? "Quit & Reinstall…" : action) { openInstaller(.install) }
                            .disabled(!canManage)
                            .buttonStyle(.borderedProminent)
                    }
                } else {
                    Link("Download Glide Again", destination: MicrophoneSetup.download)
                }
            }
        }
        if setup.managed || launch != .controls {
            HStack {
                let canReinstall = setup.canTest && setup.installer != nil && setup.step != .install
                if canReinstall || (setup.managed && setup.uninstaller != nil) {
                    Menu("Manage Microphone") {
                        if canReinstall {
                            Button("Quit & Reinstall…") { openInstaller(.install) }
                        }
                        if setup.managed, setup.uninstaller != nil {
                            Button("Uninstall…", role: .destructive) { confirmation = .uninstall }
                                .accessibilityLabel("Uninstall Glide Microphone and PacketLogger")
                        }
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .disabled(!canManage)
                }
                Spacer()
                if launch != .controls {
                    Button(setup.available || (setup.canTest && model.dictating) ? "Done" : "Use Controls Only") { section = .buttons }
                        .disabled(openingInstaller || restart.busy)
                }
            }
        }
    }

    private func refreshSetup() {
        guard model.settingsActive else { return }
        setup = MicrophoneSetup()
        if !setup.canTest { model.endMicrophoneTest() }
        if setup.available {
            restart = .idle
            if confirmation == .restart { confirmation = nil }
        }
    }

    private var dictationControls: some View {
        HStack {
            if model.dictating && setup.canTest {
                Label(dictationStatus, systemImage: "text.cursor")
            } else {
                Button("Microphone…", systemImage: "mic") { section = .microphone }
            }
            Spacer(minLength: 8)
            Button("TinyASR Settings", systemImage: "slider.horizontal.3") {
                showingDictationSettings = true
            }
            .disabled(!canManage || !TinyASR.available)
            .sheet(isPresented: $showingDictationSettings) {
                DictationSettingsView(settings: microphone.dictationSettings,
                                      save: microphone.updateDictationSettings)
            }
        }
    }

    private var modeControls: some View {
        card {
            HStack(spacing: 14) {
                Label("Hold Siri", systemImage: "mic").fontWeight(.medium)
                Spacer(minLength: 0)
                Picker("Hold Siri", selection: Binding(get: { mode }, set: selectMode)) {
                    ForEach(MicrophoneMode.allCases, id: \.self) { choice in
                        if choice != .transcribe || TinyASR.available || model.dictating {
                            Text(choice.rawValue).tag(choice).disabled(!canSelect(choice))
                        }
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .disabled(!canManage || model.remoteModel == nil)
            }
            if enabled, let remote = model.remoteModel {
                Divider()
                let reload = Binding(get: { microphone.reloadOnHold }, set: { value in
                    guard model.remoteModel == remote else { return }
                    if value { confirmation = .reloadOnHold(remote) }
                    else { microphone.setReloadOnHold(false) }
                })
                HStack {
                    Label("Reload Bluetooth settings on hold", systemImage: "arrow.clockwise")
                    Spacer()
                    Toggle("Reload Bluetooth settings on hold", isOn: reload)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                        .disabled(!canManage || (!reload.wrappedValue && (!routeAvailable || !ready || microphone.cleanupFailed)))
                }
            }
            if setup.step == .waitForInput {
                HStack {
                    Text(virtualInputName)
                    Spacer()
                    if restart.busy {
                        ProgressView().controlSize(.small)
                    } else if restart == .unavailable {
                        Button("Check Again") { refreshSetup() }
                    } else {
                        Button("Restart Audio…") {
                            offeredRestart = true
                            confirmation = .restart
                        }
                        .disabled(!canRestart)
                    }
                }
            }
        }
    }

    private func canSelect(_ choice: MicrophoneMode) -> Bool {
        guard choice != .off else { return true }
        return ready && !microphone.cleanupFailed &&
            choice.available(virtualInput: setup.available, helper: setup.canTest,
                             tinyASR: TinyASR.available, trusted: model.trusted)
    }

    private func selectMode(_ choice: MicrophoneMode) {
        guard let remote = model.remoteModel, mode != choice, canManage, canSelect(choice) else { return }
        if choice == .off {
            section = choice.apply(to: &model.config, for: remote)
        } else {
            confirmation = .select(remote, choice)
        }
    }

    private var virtualInputName: String {
        switch restart {
        case .idle: "Activate Glide Microphone"
        case .requesting: "Restarting Mac audio…"
        case .checking: "Checking Glide Microphone…"
        case .unavailable: "Check after your next Mac restart"
        }
    }

    private var dictationStatus: String {
        if !TinyASR.available { return "TinyASR unavailable" }
        if !model.trusted { return "Accessibility required" }
        if !ready { return "Paused" }
        switch microphone.status {
        case .idle: return "Ready"
        case .transcribing: return "Transcribing…"
        case .starting: return "Waiting for audio…"
        case .live: return "Live"
        case .failed(let message): return message
        }
    }

    private func card<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 14, content: content)
            .padding(16)
            .background(color, in: RoundedRectangle(cornerRadius: 13))
            .overlay(RoundedRectangle(cornerRadius: 13).strokeBorder(.primary.opacity(0.08)))
    }

    private var canRestart: Bool {
        AudioRestart.allowed(step: setup.step, busy: restart.busy || restart == .unavailable,
                             testing: testing, active: microphone.cleanupPending || microphone.cleanupFailed
                                || microphone.requested || microphone.status == .live
                                || microphone.status == .starting)
    }

    private func restartIfNeeded() {
        refreshSetup()
        guard canRestart, model.settingsActive else { return }
        restart = .requesting
        Task { @MainActor in
            guard model.settingsActive else { restart = .idle; return }
            if !GlideAudioOutput.available {
                _ = await AudioRestart().request()
            }
            restart = .checking
            audioGeneration += 1
            _ = await AudioRestart.waitForInput(available: { GlideAudioOutput.available },
                                                active: { model.settingsActive })
            guard model.settingsActive else { restart = .idle; return }
            refreshSetup()
            if setup.step == .waitForInput { restart = .unavailable }
        }
    }

    private func openInstaller(_ action: MicrophoneInstaller.Action) {
        guard model.settingsActive else { return }
        refreshSetup()
        guard canManage else { return }
        let installer: MicrophoneInstaller?
        switch action {
        case .install:
            guard setup.packetLogger else { return }
            installer = setup.installer
        case .uninstall:
            guard setup.managed else { return }
            installer = setup.uninstaller
        }
        guard let installer, let package = try? installer.stage() else {
            model.issue = "Couldn’t verify the microphone package. Open a fresh copy of Glide."
            return
        }
        openingInstaller = true
        let app = URL(fileURLWithPath: "/System/Library/CoreServices/Installer.app")
        Task { @MainActor in
            do {
                _ = try await NSWorkspace.shared.open([package], withApplicationAt: app, configuration: .init())
                MicrophoneLaunch.installerOpened(action: action)
                NSApp.terminate(nil)
            } catch {
                try? FileManager.default.removeItem(at: package.deletingLastPathComponent())
                openingInstaller = false
                model.issue = "Couldn’t open macOS Installer."
            }
        }
    }

    private func alert(_ confirmation: Confirmation) -> Alert {
        switch confirmation {
        case .uninstall:
            return Alert(title: Text("Uninstall Glide Microphone?"),
                         message: Text("This removes Glide’s copy of PacketLogger, the audio helper and the virtual input for all users. Glide, your shortcuts and the original Apple tools stay in place."),
                         primaryButton: .destructive(Text("Quit & Uninstall…")) { openInstaller(.uninstall) },
                         secondaryButton: .cancel())
        case .restart:
            return Alert(title: Text("Restart Mac audio?"),
                         message: Text("Glide Microphone is installed. Restarting audio briefly interrupts calls, playback and recordings in all apps. You can also wait until your next Mac restart."),
                         primaryButton: .destructive(Text("Restart Audio"), action: restartIfNeeded),
                         secondaryButton: .cancel(Text("Later")))
        case .test(let remote, let reload):
            let title = reload ? "Reload Bluetooth settings for one hold?" : "Test the \(remote.modelNumber) microphone?"
            let scope = reload ? "Glide will ask the running Bluetooth service to reload settings at the start and end of your next \(remote.modelNumber) Siri hold. " : ""
            let message = "\(scope)\(MicrophoneNotice.warning) Audio stays in memory. Your Siri shortcut and virtual input pause during the test."
            return Alert(title: Text(title),
                         message: Text(message),
                         primaryButton: .default(Text(reload ? "Test Once" : "Start Test")) {
                             guard model.remoteModel == remote, ready, canStartTest, setup.canTest,
                                   !testing || (reload && microphone.canRepeatReloadTest),
                                   !microphone.cleanupFailed, !model.activity.held.contains(.siri) else { return }
                             model.mode = .testMicrophone
                             if reload { microphone.armReloadTest() }
                         }, secondaryButton: .cancel())
        case .reloadOnHold(let remote):
            let output = model.dictating ? "Glide will dictate locally." : "Apps using Glide Microphone can hear you during capture."
            return Alert(title: Text("Reload Bluetooth settings for each \(remote.modelNumber) session?"),
                         message: Text("\(output) \(MicrophoneNotice.warning(for: remote, reload: true))"),
                         primaryButton: .destructive(Text("Enable")) {
                             guard model.remoteModel == remote, enabled, ready, routeAvailable,
                                   canManage, !model.activity.held.contains(.siri) else { return }
                             microphone.setReloadOnHold(true)
                         }, secondaryButton: .cancel())
        case .select(let remote, let choice):
            let reload = enabled ? microphone.reloadOnHold : microphone.willReloadOnEnable(for: remote)
            let warning = MicrophoneNotice.warning(for: remote, reload: reload)
            let transcribe = choice == .transcribe
            let title = transcribe ? "Transcribe in English with TinyASR?" : "Send raw audio to Glide Microphone?"
            let effect = transcribe
                ? "Release Siri to paste. Glide replaces the clipboard and saves the text in Transcriptions on this Mac. Your Siri shortcut and virtual microphone pause."
                : "Apps using Glide Microphone can hear you while you hold Siri. Your Siri shortcut stays active. Release Siri to mute."
            return Alert(title: Text(title),
                         message: Text("\(remote.modelNumber) · \(effect)\n\n\(warning)"),
                         primaryButton: .default(Text(choice.rawValue)) {
                             guard model.remoteModel == remote, canManage, canSelect(choice),
                                   !model.activity.held.contains(.siri) else { return }
                             if !enabled { microphone.confirmAudio(for: remote) }
                             section = choice.apply(to: &model.config, for: remote)
                         }, secondaryButton: .cancel())
        }
    }
}

extension SiriMicrophone {
    var meterStatus: String {
        switch status {
        case .transcribing: return "Transcribing…"
        case .starting: return requested ? "Waiting for audio…" : "Siri pressed"
        case .live: return "Receiving audio"
        case .failed(let message): return message
        case .idle:
            if reloadArmed { return "Hold Siri to test reload" }
            if cleanupPending { return "Checking cleanup…" }
            if testFrames > 0 { return String(format: "%.2f s received", Double(testFrames) / 50) }
            if canRepeatReloadTest { return "Test ended" }
            return "Hold Siri and speak"
        }
    }
}

/// Recent 20 ms RMS levels. The trace stays visible after release, while the
/// instantaneous level meter returns to zero. Neither view retains samples.
struct RemoteWaveform: View {
    let levels: [Double]

    var body: some View {
        Canvas { context, size in
            let count = SiriMicrophone.waveformLength
            let step = size.width / CGFloat(count)
            for index in 0..<count {
                let position = index - (count - levels.count)
                let level = position >= 0 ? levels[position] : 0
                let height = max(2, CGFloat(level) * size.height)
                let rect = CGRect(x: CGFloat(index) * step + 0.6, y: (size.height - height) / 2,
                                  width: step - 1.2, height: height)
                context.fill(Path(roundedRect: rect, cornerRadius: 1.5),
                             with: .color(position >= 0 ? .accentColor : .primary.opacity(0.22)))
            }
        }
        .accessibilityHidden(true)
    }
}

struct RemoteLevelMeter: View {
    let level: Double

    var body: some View {
        Canvas { context, size in
            let count = 36
            let gap: CGFloat = 3
            let width = (size.width + gap) / CGFloat(count)
            for i in 0..<count {
                let rect = CGRect(x: CGFloat(i) * width, y: 0, width: width - gap, height: size.height)
                let color: Color = i >= 34 ? .red : i >= 29 ? .orange : .green
                let lit = Double(i) < level * Double(count)
                context.fill(Path(roundedRect: rect, cornerRadius: 2.5),
                             with: .color(lit ? color : .primary.opacity(0.12)))
            }
        }
        .frame(height: 20)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Remote input level")
        .accessibilityValue(level.formatted(.percent.precision(.fractionLength(0))))
    }
}
