import SwiftUI
import Security
import GlideCore
import GlideMicIPC
import UniformTypeIdentifiers

struct MicrophoneSetup {
    static let download = URL(string: "https://github.com/achalaggarwal/Glide/releases/latest")!
    static let tools = URL(string: "https://developer.apple.com/download/all/?q=Additional%20Tools%20for%20Xcode")!
    private let installedRuntime = signedRuntimeAvailable(MicrophoneIPC.directory + "/Apple")
    private let externalRuntime = MicrophoneIPC.toolLocations.contains(where: signedRuntimeAvailable)
    private let helper = FileManager.default.isExecutableFile(atPath: MicrophoneIPC.directory + "/GlideMicHelper")
    let installer = MicrophoneInstaller.bundled
    var installed: Bool { installedRuntime && helper }
    var packetLogger: Bool { installedRuntime || externalRuntime }
    let driver = GlideAudioOutput.available
    let matches = installedBuildMatches()
    let driverInstalled = FileManager.default.fileExists(atPath: MicrophoneIPC.driver)
    var canTest: Bool { installed && matches }
    var step: MicrophoneSetupStep {
        .init(packetLogger: packetLogger, matchingHelper: canTest, driverInstalled: driverInstalled,
              input: driver, bundled: installer != nil)
    }
    var available: Bool { step == .ready }
    var diagnostic: String {
        if !installed { return packetLogger ? "Install audio helper" : "PacketLogger required" }
        if !matches { return "Reinstall audio helper for this build" }
        if driver { return "Virtual microphone ready" }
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
        var code: SecStaticCode?
        var details: CFDictionary?
        guard let data = FileManager.default.contents(atPath: path),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let arguments = plist["ProgramArguments"] as? [String],
              SecStaticCodeCreateWithPath(Bundle.main.bundleURL as CFURL, [], &code) == errSecSuccess, let code,
              SecCodeCopySigningInformation(code, [], &details) == errSecSuccess,
              let hash = (details as? [String: Any])?[kSecCodeInfoUnique as String] as? Data else { return false }
        let pins = Array(arguments.dropFirst())
        guard arguments.first == MicrophoneIPC.directory + "/GlideMicHelper",
              MicrophoneIPC.clientRequirement(for: pins) != nil else { return false }
        return pins.contains(hash.map { String(format: "%02x", $0) }.joined())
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

    static func confirmation(enable: @escaping () -> Void) -> Alert {
        Alert(title: Text("Unmute Glide Microphone while holding Siri?"),
              message: Text("Your Siri shortcuts stay active. Apps using Glide Microphone can hear you while you hold Siri on the A1513. Each hold runs system-wide Bluetooth diagnostics for up to a minute. Other devices’ traffic may be visible and Bluetooth connections may drop. Release Siri to mute."),
              primaryButton: .default(Text("Enable"), action: enable),
              secondaryButton: .cancel())
    }
}

struct MicrophonePanel: View {
    @ObservedObject var model: GlideModel
    @ObservedObject var microphone: SiriMicrophone
    let color: Color
    let launch: MicrophoneLaunch
    let showControls: () -> Void
    @State private var setup = MicrophoneSetup()
    @State private var confirmation: Confirmation?
    @State private var choosingImage = false
    @State private var openingInstaller = false
    @State private var restart: AudioRestart.State = .idle
    @State private var offeredRestart = false
    @State private var audioGeneration = 0
    @AppStorage(BluetoothReloadConsent.key) private var bluetoothReload = BluetoothReloadConsent.off
    @State private var siriHeld = false

    private enum Confirmation: String, Identifiable {
        case restart, test, enable, reloadBluetooth
        var id: String { rawValue }
    }

    private var enabled: Bool { model.config.microphoneEnabled == true }
    private var testing: Bool { model.mode == .testMicrophone }
    private var ready: Bool {
        model.remoteModel == RemoteMode.voiceModel && !model.paused && model.hidError == nil && model.windowVisible
    }

    private var testStatus: String {
        if model.remoteModel != RemoteMode.voiceModel { return "Connect \(RemoteMode.voiceModel.modelNumber)" }
        if !testing && enabled && microphone.status == .live { return "Receiving audio" }
        return testing ? microphone.meterStatus : "Remote microphone"
    }

    private var monitoring: Bool {
        testing || (enabled && microphone.status == .live)
    }

    private var canChangeReload: Bool {
        setup.canTest && !restart.busy &&
            BluetoothReloadConsent.canChange(siriHeld: siriHeld, status: microphone.status)
    }

    private var reloadSwitch: some View {
        let reload = Binding(get: { bluetoothReload == .confirmed }, set: { turnOn in
            guard canChangeReload else { return }
            if turnOn { confirmation = .reloadBluetooth } else { bluetoothReload = .off }
        })
        return MicrophoneSwitch(label: "Reload Bluetooth settings on each hold", enabled: reload, available: true)
            .disabled(!canChangeReload)
            .onReceive(model.activity.$held) { siriHeld = $0.contains(.siri) }
    }

    var body: some View {
        VStack(spacing: 14) {
            if setup.canTest {
                card {
                    HStack {
                        Label(testStatus, systemImage: monitoring ? "waveform" : "mic")
                            .fontWeight(.medium)
                            .foregroundStyle(monitoring && microphone.status == .live ? Color.green : .primary)
                        Spacer(minLength: 4)
                        if testing {
                            Button("Stop Test") { model.endMicrophoneTest() }
                        } else {
                            Button("Test…") { confirmation = .test }
                                .buttonStyle(.borderedProminent)
                                .disabled(!ready || restart.busy)
                        }
                    }
                    RemoteWaveform(levels: monitoring ? microphone.levels : []).frame(height: 58)
                    RemoteLevelMeter(level: monitoring ? microphone.level : 0)
                    reloadSwitch
                }
            }
            if setup.step == .getTools || setup.step == .install || setup.step == .repair {
                card {
                    HStack {
                        Label("Set Up Microphone · A1513", systemImage: "mic").fontWeight(.medium)
                        Spacer()
                    }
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
                            Label("Audio helper and virtual microphone", systemImage: "shippingbox")
                            Spacer()
                        }
                        HStack {
                            Spacer()
                            Button("Quit & Install…", action: openInstaller)
                                .disabled(openingInstaller)
                                .buttonStyle(.borderedProminent)
                        }
                    } else {
                        Link("Download Glide Again", destination: MicrophoneSetup.download)
                    }
                }
            }
            if setup.available || setup.step == .waitForInput || enabled { virtualInput }
            if launch != .controls {
                HStack {
                    Spacer()
                    Button(setup.available ? "Done" : "Use Controls Only", action: showControls)
                        .disabled(openingInstaller || restart.busy)
                }
            }
        }
        .padding(.top, 5)
        .fileImporter(isPresented: $choosingImage, allowedContentTypes: [.diskImage]) { result in
            guard case .success(let url) = result else { return }
            guard url.pathExtension.lowercased() == "dmg", NSWorkspace.shared.open(url) else {
                model.issue = "Open the Additional Tools for Xcode .dmg from Apple."
                return
            }
        }
        .onDisappear { model.endMicrophoneTest() }
        .task(id: setup.step) {
            // Give Core Audio a chance to publish the new device before
            // offering the interruption. Never run a restart on appearance.
            guard launch == .resume, setup.step == .waitForInput, !offeredRestart else { return }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            guard !Task.isCancelled, model.windowVisible, NSApp.isActive, !offeredRestart,
                  confirmation == nil, !restart.busy else { return }
            refreshSetup()
            if canRestart {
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

    private func refreshSetup() {
        setup = MicrophoneSetup()
        if !setup.canTest { model.endMicrophoneTest() }
        if setup.available {
            restart = .idle
            if confirmation == .restart { confirmation = nil }
        }
    }

    private var virtualInput: some View {
        card {
            HStack {
                Label(virtualInputName,
                      systemImage: "mic")
                    .fontWeight(.medium)
                Spacer()
                if setup.available {
                    Text(virtualStatus).foregroundStyle(.secondary)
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
            if setup.available || enabled {
                Divider()
                let unmute = Binding(get: { enabled }, set: {
                    if $0 { confirmation = .enable } else { model.config.microphoneEnabled = false }
                })
                MicrophoneSwitch(label: "Unmute while holding Siri", enabled: unmute, available: setup.available)
                    .disabled(testing)
            }
        }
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
        switch microphone.status {
        case .idle: return "Muted"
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
                             testing: testing, active: microphone.requested || microphone.status == .live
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

    private func openInstaller() {
        refreshSetup()
        guard setup.step == .install, !openingInstaller, let installer = setup.installer,
              let package = try? installer.stage() else {
            model.issue = "Couldn’t verify the microphone installer. Download Glide again."
            return
        }
        openingInstaller = true
        let app = URL(fileURLWithPath: "/System/Library/CoreServices/Installer.app")
        NSWorkspace.shared.open([package], withApplicationAt: app, configuration: .init()) { opened, error in
            DispatchQueue.main.async {
                if opened != nil && error == nil {
                    MicrophoneLaunch.installerOpened()
                    NSApp.terminate(nil)
                } else {
                    try? FileManager.default.removeItem(at: package.deletingLastPathComponent())
                    openingInstaller = false
                    model.issue = "Couldn’t open macOS Installer."
                }
            }
        }
    }

    private func alert(_ confirmation: Confirmation) -> Alert {
        switch confirmation {
        case .reloadBluetooth:
            return Alert(title: Text("Reload Bluetooth settings on every microphone hold?"),
                         message: Text("Glide will reload Bluetooth settings at the start and end of each Siri microphone hold, including tests. Bluetooth devices may disconnect. System-wide live diagnostics can expose other devices’ traffic. No profile is required."),
                         primaryButton: .destructive(Text("Enable")) {
                             if canChangeReload && model.windowVisible { bluetoothReload = .confirmed }
                         }, secondaryButton: .cancel())
        case .restart:
            return Alert(title: Text("Restart Mac audio?"),
                         message: Text("Glide Microphone is installed. Restarting audio briefly interrupts calls, playback and recordings in all apps. You can also wait until your next Mac restart."),
                         primaryButton: .destructive(Text("Restart Audio"), action: restartIfNeeded),
                         secondaryButton: .cancel(Text("Later")))
        case .test:
            let message = "Each Siri hold runs system-wide Bluetooth diagnostics for up to a minute. Other devices’ traffic may be visible and Bluetooth connections may drop. Audio stays in memory. Your Siri shortcut and virtual input pause during the test."
            return Alert(title: Text("Test the remote microphone?"),
                         message: Text(message),
                         primaryButton: .default(Text("Start Test")) {
                             if ready && setup.canTest { model.mode = .testMicrophone }
                         }, secondaryButton: .cancel())
        case .enable:
            return MicrophoneSwitch.confirmation { model.config.microphoneEnabled = true }
        }
    }
}

extension SiriMicrophone {
    var meterStatus: String {
        switch status {
        case .starting: return requested ? "Waiting for audio…" : "Siri pressed"
        case .live: return "Receiving audio"
        case .failed(let message): return message
        case .idle:
            if testFrames > 0 { return String(format: "%.2f s received", Double(testFrames) / 50) }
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
