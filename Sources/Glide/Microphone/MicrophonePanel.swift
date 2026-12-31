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

struct MicrophoneSwitch: View {
    let label: String
    @Binding var enabled: Bool
    let available: Bool

    var body: some View {
        HStack {
            Text(label)
            Spacer()
            Toggle(label, isOn: $enabled)
                .labelsHidden().toggleStyle(.switch).controlSize(.small)
        }
        .disabled(!enabled && !available)
    }

    static let warning = "Each session runs system-wide Bluetooth diagnostics for up to a minute. Other devices’ traffic may be visible and Bluetooth connections may drop."

    static func warning(reload: Bool) -> String {
        reload ? "Glide reloads Bluetooth settings at the start and end of each session. " + warning : warning
    }

    static func confirmation(for remote: RemoteModel, reload: Bool, enable: @escaping () -> Void) -> Alert {
        Alert(title: Text("Unmute Glide Microphone while holding Siri?"),
              message: Text("Your Siri shortcut stays active and dictation pauses. Apps using Glide Microphone can hear you while you hold Siri on the \(remote.modelNumber). Release Siri to mute.\n\n\(warning(reload: reload))"),
              primaryButton: .default(Text("Enable"), action: enable),
              secondaryButton: .cancel())
    }
}

struct MicrophonePanel: View {
    @ObservedObject var model: GlideModel
    @ObservedObject var microphone: SiriMicrophone
    let color: Color
    let launch: MicrophoneLaunch
    let transcriptions: Bool
    let showSetup: () -> Void
    let showControls: () -> Void
    @State private var setup = MicrophoneSetup()
    @State private var confirmation: Confirmation?
    @State private var showingDictationSettings = false
    @State private var choosingImage = false
    @State private var openingInstaller = false
    @State private var restart: AudioRestart.State = .idle
    @State private var offeredRestart = false
    @State private var audioGeneration = 0

    private enum Confirmation: Hashable, Identifiable {
        case restart, test(RemoteModel, reload: Bool), enable(RemoteModel), dictate(RemoteModel)
        case handsFree(RemoteModel), reloadOnHold(RemoteModel), uninstall
        var id: Self { self }
    }

    private var enabled: Bool { model.config.microphoneEnabled(for: model.remoteModel) }
    private var routeAvailable: Bool { model.dictating ? setup.canTest : setup.available }
    private var offersTap: Bool { enabled && model.remoteModel?.hasClickpad == true }
    private var testing: Bool { model.mode == .testMicrophone }
    private var ready: Bool {
        model.remoteModel != nil && !model.paused && model.hidError == nil && model.windowVisible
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
        if !testing && enabled && microphone.status == .live { return "Receiving audio" }
        return testing ? microphone.meterStatus : "Remote microphone"
    }

    private var monitoring: Bool {
        testing || (enabled && microphone.status == .live)
    }

    var body: some View {
        VStack(spacing: 14) {
            if transcriptions {
                dictationControls
                TranscriptionList(history: model.transcriptions, liveText: microphone.liveTranscript)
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
        .task(id: model.windowVisible ? setup.id : nil) {
            // A matching launch daemon plist does not establish a live service.
            // Ignore replies from a previous refresh or a now-active hold.
            let id = setup.id
            guard model.windowVisible, setup.installed, setup.matches, canManage else { return }
            let reachable: Bool = await withCheckedContinuation { continuation in
                MicrophoneAccess.probe { continuation.resume(returning: $0) }
            }
            guard !Task.isCancelled, setup.id == id, model.windowVisible, canManage else { return }
            setup.helperUnavailable = !reachable
            guard reachable else {
                if confirmation != .uninstall { confirmation = nil }
                return
            }

            // Give Core Audio a chance to publish the new device before
            // offering the interruption. Never run a restart on appearance.
            guard launch == .resume, setup.step == .waitForInput, !offeredRestart, !model.dictating else { return }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            guard !Task.isCancelled, setup.id == id, model.windowVisible, NSApp.isActive, !offeredRestart,
                  confirmation == nil, !restart.busy else { return }
            if GlideAudioOutput.available { refreshSetup(); return }
            if canRestart && !model.dictating {
                offeredRestart = true
                confirmation = .restart
            }
        }
        .task(id: audioGeneration) {
            for await _ in GlideAudioOutput.deviceChanges() {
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
        if setup.canTest && (setup.available || setup.step == .waitForInput) {
            card {
                HStack {
                    Label(testStatus, systemImage: monitoring ? "waveform" : "mic")
                        .fontWeight(.medium)
                        .foregroundStyle(monitoring && microphone.status == .live ? Color.green : .primary)
                    Spacer(minLength: 4)
                    if microphone.handsFree {
                        Button("Stop", action: microphone.stopHandsFree)
                            .buttonStyle(.borderedProminent)
                    } else if testing {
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
                            .buttonStyle(.borderedProminent)
                        }
                        .disabled(!ready || !canManage || microphone.cleanupFailed)
                    }
                }
                RemoteWaveform(levels: monitoring ? microphone.levels : []).frame(height: offersTap ? 48 : 70)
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
        if setup.available || setup.step == .waitForInput || (enabled && !model.dictating) {
            virtualInput
        }
        if setup.managed || launch != .controls {
            HStack {
                if setup.managed, setup.uninstaller != nil {
                    Button("Uninstall…", role: .destructive) { confirmation = .uninstall }
                        .disabled(!canManage)
                        .accessibilityLabel("Uninstall Glide Microphone and PacketLogger")
                }
                if setup.canTest, setup.installer != nil, setup.step != .install {
                    Button("Quit & Reinstall…") { openInstaller(.install) }
                        .disabled(!canManage)
                }
                Spacer()
                if launch != .controls {
                    Button(setup.available ? "Done" : "Use Controls Only", action: showControls)
                        .disabled(openingInstaller || restart.busy)
                }
            }
        }
    }

    private func refreshSetup() {
        setup = MicrophoneSetup()
        if !setup.canTest { model.endMicrophoneTest() }
        if setup.available {
            restart = .idle
            if confirmation == .restart { confirmation = nil }
        }
    }

    private var dictationControls: some View {
        card {
            HStack {
                Label("TinyASR", systemImage: "text.cursor").fontWeight(.medium)
                Button("TinyASR Settings", systemImage: "slider.horizontal.3") {
                    showingDictationSettings = true
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("TinyASR Settings")
                .disabled(!canManage)
                .sheet(isPresented: $showingDictationSettings) {
                    DictationSettingsView(settings: microphone.dictationSettings,
                                          save: microphone.updateDictationSettings)
                }
                Spacer()
                if model.dictating && microphone.handsFree {
                    Button("Stop", action: microphone.stopHandsFree)
                } else if !setup.canTest {
                    Button("Set Up Microphone…", action: showSetup)
                } else if model.dictating {
                    Text(virtualStatus).foregroundStyle(.secondary)
                }
            }
            if let remote = model.remoteModel {
                Divider()
                let dictate = Binding(get: { model.dictating }, set: { value in
                    guard model.remoteModel == remote else { return }
                    if value { confirmation = .dictate(remote) }
                    else if model.dictating { model.config.setMicrophoneEnabled(false, for: remote) }
                })
                MicrophoneSwitch(label: "Dictate in English", enabled: dictate,
                                 available: TinyASR.available && model.trusted && setup.canTest && ready && !microphone.cleanupFailed)
                    .disabled(!canManage)
                if model.dictating { sessionOptions(remote) }
            }
        }
    }

    private var virtualInput: some View {
        card {
            HStack {
                Label(virtualInputName, systemImage: "mic").fontWeight(.medium)
                Spacer()
                if setup.available {
                    Text(model.dictating ? "Muted" : virtualStatus).foregroundStyle(.secondary)
                } else if setup.step == .waitForInput {
                    if restart.busy {
                        ProgressView().controlSize(.small)
                    } else if restart == .unavailable {
                        Button("Check Again") { refreshSetup() }
                    } else {
                        Button("Restart Audio…") {
                            offeredRestart = true
                            confirmation = .restart
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(!canRestart)
                    }
                }
            }
            if let remote = model.remoteModel, setup.available || (enabled && !model.dictating) {
                Divider()
                let unmute = Binding(get: { enabled && !model.dictating }, set: { value in
                    guard model.remoteModel == remote else { return }
                    if value { confirmation = .enable(remote) }
                    else if !model.dictating { model.config.setMicrophoneEnabled(false, for: remote) }
                })
                MicrophoneSwitch(label: "Unmute while holding Siri", enabled: unmute,
                                 available: setup.available && ready && !microphone.cleanupFailed)
                    .disabled(!canManage)
                if enabled && !model.dictating { sessionOptions(remote) }
            }
        }
    }

    @ViewBuilder private func sessionOptions(_ remote: RemoteModel) -> some View {
        if offersTap {
            let toggle = Binding(get: { model.handsFreeEnabled }, set: { value in
                guard model.remoteModel == remote else { return }
                if value { confirmation = .handsFree(remote) }
                else { model.config.setHandsFreeEnabled(false, for: remote) }
            })
            MicrophoneSwitch(label: "Tap to toggle (up to \(SiriMicrophone.handsFreeSeconds)s)",
                             enabled: toggle, available: routeAvailable && ready && canManage && !microphone.cleanupFailed)
                .disabled(testing)
        }
        let reload = Binding(get: { microphone.reloadOnHold }, set: { value in
            guard model.remoteModel == remote else { return }
            if value { confirmation = .reloadOnHold(remote) }
            else { microphone.setReloadOnHold(false) }
        })
        MicrophoneSwitch(label: model.handsFreeEnabled ? "Reload Bluetooth settings on start" : "Reload Bluetooth settings on hold", enabled: reload,
                         available: routeAvailable && ready && !microphone.cleanupFailed)
            .disabled(!canManage)
    }

    private var virtualInputName: String {
        if setup.available { return "Glide Microphone" }
        if setup.step == .waitForInput {
            switch restart {
            case .idle: return "Activate Glide Microphone"
            case .requesting: return "Restarting Mac audio…"
            case .checking: return "Checking Glide Microphone…"
            case .unavailable: return "Check after your next Mac restart"
            }
        }
        return "Virtual microphone"
    }

    private var virtualStatus: String {
        // The system input remains published and supplies silence even when
        // the button option is off or the local meter is in use.
        if !enabled || testing || !ready { return "Muted" }
        if model.dictating && !TinyASR.available { return "TinyASR unavailable" }
        if model.dictating && !model.trusted { return "Accessibility required" }
        switch microphone.status {
        case .idle: return model.dictating ? "Ready" : "Muted"
        case .transcribing: return "Transcribing…"
        case .starting: return "Waiting for audio…"
        case .live: return "Live"
        case .failed(let message): return message
        }
    }

    private func card<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: offersTap ? 10 : 14, content: content)
            .padding(offersTap ? 13 : 16)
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
        guard canRestart, model.windowVisible else { return }
        restart = .requesting
        Task { @MainActor in
            if !GlideAudioOutput.available {
                _ = await AudioRestart().request()
            }
            restart = .checking
            audioGeneration += 1
            _ = await AudioRestart.waitForInput { GlideAudioOutput.available }
            refreshSetup()
            if setup.step == .waitForInput { restart = .unavailable }
        }
    }

    private func openInstaller(_ action: MicrophoneInstaller.Action) {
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
            let message = "\(scope)\(MicrophoneSwitch.warning) Audio stays in memory. Your Siri shortcut and virtual input pause during the test."
            return Alert(title: Text(title),
                         message: Text(message),
                         primaryButton: .default(Text(reload ? "Test Once" : "Start Test")) {
                             guard model.remoteModel == remote, ready, canStartTest, setup.canTest,
                                   !testing || (reload && microphone.canRepeatReloadTest),
                                   !microphone.cleanupFailed, !model.activity.held.contains(.siri) else { return }
                             model.mode = .testMicrophone
                             if reload { microphone.armReloadTest() }
                         }, secondaryButton: .cancel())
        case .handsFree(let remote):
            let output = model.dictating
                ? "At each pause, Glide replaces the clipboard and pastes the finished phrase."
                : "Apps using Glide Microphone can hear you until you stop."
            return Alert(title: Text("Keep the \(remote.modelNumber) mic on after a tap?"),
                         message: Text("Tap Siri to start or stop. Your Siri shortcut pauses. \(output)\n\nSome remotes report a hold as a tap. Check the menu bar mic and stop there if needed. Capture ends after \(SiriMicrophone.handsFreeSeconds) seconds or sooner if audio stops.\n\nSystem-wide Bluetooth diagnostics can expose other devices’ traffic or interrupt connections."),
                         primaryButton: .default(Text("Enable")) {
                             guard model.remoteModel == remote, enabled, ready, routeAvailable, canManage,
                                   !microphone.cleanupFailed, !model.activity.held.contains(.siri) else { return }
                             model.config.setHandsFreeEnabled(true, for: remote)
                         }, secondaryButton: .cancel())
        case .reloadOnHold(let remote):
            let output = model.dictating ? "Glide will dictate locally." : "Apps using Glide Microphone can hear you during capture."
            return Alert(title: Text("Reload Bluetooth settings for each \(remote.modelNumber) session?"),
                         message: Text("Glide will ask the Bluetooth service to reload settings when capture starts and ends. \(output) \(MicrophoneSwitch.warning)"),
                         primaryButton: .destructive(Text("Enable")) {
                             guard model.remoteModel == remote, enabled, ready, routeAvailable,
                                   canManage, !model.activity.held.contains(.siri) else { return }
                             microphone.setReloadOnHold(true)
                         }, secondaryButton: .cancel())
        case .dictate(let remote):
            let reload = enabled ? microphone.reloadOnHold : microphone.willReloadOnEnable(for: remote)
            return Alert(title: Text("Dictate with TinyASR on \(remote.modelNumber)?"),
                         message: Text("Release Siri to copy and paste your words. This replaces the clipboard. Glide saves the text in Transcriptions on this Mac. Your Siri shortcut and virtual microphone pause.\n\n\(MicrophoneSwitch.warning(reload: reload))"),
                         primaryButton: .default(Text("Enable")) {
                             guard model.remoteModel == remote, ready, canManage, setup.canTest, model.trusted,
                                   TinyASR.available, !microphone.cleanupFailed, !model.activity.held.contains(.siri) else { return }
                             if !enabled { microphone.confirmAudio(for: remote) }
                             model.config.enableDictation(for: remote)
                         }, secondaryButton: .cancel())
        case .enable(let remote):
            let reload = enabled ? microphone.reloadOnHold : microphone.willReloadOnEnable(for: remote)
            return MicrophoneSwitch.confirmation(for: remote, reload: reload) {
                guard model.remoteModel == remote, ready, canManage, setup.available,
                      !microphone.cleanupFailed, !model.activity.held.contains(.siri) else { return }
                if !enabled { microphone.confirmAudio(for: remote) }
                model.config.setMicrophoneEnabled(true, for: remote)
            }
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
