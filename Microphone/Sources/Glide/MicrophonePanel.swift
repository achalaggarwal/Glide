import SwiftUI
import Security
import GlideMicIPC
import UniformTypeIdentifiers

struct MicrophoneSetup {
    private static let folder = Bundle.main.bundleURL.deletingLastPathComponent()
    static let installer = folder.appendingPathComponent("Glide.pkg")
    static let tools = URL(string: "https://developer.apple.com/download/all/?q=Additional%20Tools%20for%20Xcode")!
    private let installedRuntime = signedRuntimeAvailable(MicrophoneIPC.directory + "/Apple")
    private let externalRuntime = MicrophoneIPC.toolLocations.contains(where: signedRuntimeAvailable)
    private let helper = FileManager.default.isExecutableFile(atPath: MicrophoneIPC.directory + "/GlideMicHelper")
    let driverPackage = FileManager.default.fileExists(atPath: MicrophoneSetup.installer.path)
    var installed: Bool { installedRuntime && helper }
    var packetLogger: Bool { installedRuntime || externalRuntime }
    let driver = GlideAudioOutput.available
    let matches = installedBuildMatches()
    let driverInstalled = FileManager.default.fileExists(atPath: MicrophoneIPC.driver)
    var canTest: Bool { installed && matches }
    var available: Bool { canTest && driver }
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
        return arguments.last == hash.map { String(format: "%02x", $0) }.joined()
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
    @State private var setup = MicrophoneSetup()
    @State private var confirmation: Confirmation?
    @State private var choosingImage = false

    private enum Confirmation: String, Identifiable {
        case helper, test, enable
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

    var body: some View {
        VStack(spacing: 14) {
            card {
                HStack {
                    Label(testStatus, systemImage: monitoring ? "waveform" : "mic")
                        .fontWeight(.medium)
                        .foregroundStyle(monitoring && microphone.status == .live ? Color.green : .primary)
                    Spacer(minLength: 4)
                    if testing {
                        Button("Stop Test") { model.endMicrophoneTest() }
                    } else if setup.canTest {
                        Button("Test…") { confirmation = .test }
                            .buttonStyle(.borderedProminent)
                            .disabled(!ready)
                    } else {
                        if setup.driverPackage && setup.packetLogger {
                            Button("Install Glide…") { confirmation = .helper }
                                .buttonStyle(.borderedProminent)
                        } else if setup.packetLogger {
                            Text("Reinstall Glide.pkg")
                        }
                    }
                }
                RemoteWaveform(levels: monitoring ? microphone.levels : [])
                    .frame(height: setup.driverPackage || setup.driverInstalled ? 90 : 130)
                RemoteLevelMeter(level: monitoring ? microphone.level : 0)
            }

            if !setup.packetLogger {
                card {
                    HStack {
                        Label("Apple PacketLogger", systemImage: "shippingbox")
                        Spacer()
                        Button("Open Disk Image…") { choosingImage = true }
                    }
                    HStack {
                        Link("Download Additional Tools for Xcode ↗", destination: MicrophoneSetup.tools)
                        Spacer()
                    }
                }
            }

            if setup.canTest || enabled { virtualInput }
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
        .task {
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
                } else if setup.canTest && setup.driverInstalled {
                    Button("Check Again") { refreshSetup() }
                        .help("The driver is installed. Core Audio hasn’t detected the input yet.")
                } else if setup.driverPackage {
                    Button("Reinstall Glide…") { confirmation = .helper }
                        .disabled(testing)
                } else {
                    Text("Reinstall the driver")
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
        if setup.canTest && setup.driverInstalled { return "Virtual microphone unavailable" }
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

    private func openInstaller(_ url: URL) {
        if !NSWorkspace.shared.open(url) {
            model.issue = "Couldn’t open \(url.lastPathComponent)."
        }
    }

    private func alert(_ confirmation: Confirmation) -> Alert {
        switch confirmation {
        case .helper:
            return Alert(title: Text("Install Glide with microphone support?"),
                         message: Text("Glide.pkg installs Glide, its audio helper and a virtual microphone. It reuses your local PacketLogger tools. Administrator approval is required. Microphone access starts off."),
                         primaryButton: .default(Text("Open Installer")) { openInstaller(MicrophoneSetup.installer) },
                         secondaryButton: .cancel())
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
