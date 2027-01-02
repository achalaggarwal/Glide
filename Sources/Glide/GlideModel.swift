import AppKit
import GlideCore

extension Notification.Name {
    static let glideWillSuspend = Notification.Name("local.glide.remote.willSuspend")
}

final class RemoteActivity: ObservableObject {
    @Published var held: Set<Control> = []
    @Published var contact: CGPoint?
}

enum RemoteMode {
    case normal, testButtons, testMicrophone
    static let voiceModel = RemoteModel.a1513

    func microphoneDestination(enabled: Bool, trusted: Bool, remote: RemoteModel? = Self.voiceModel,
                               dictate: Bool = false) -> MicrophoneDestination? {
        guard remote != nil else { return nil }
        switch self {
        case .testMicrophone: return .meter
        case .testButtons: return nil
        case .normal:
            guard enabled else { return nil }
            if dictate { return trusted ? .dictation : nil }
            return .virtualInput
        }
    }

    func sendsMapping(for input: Control, remote: RemoteModel? = Self.voiceModel,
                      dictate: Bool = false) -> Bool {
        // Only local dictation and the meter replace the saved Siri shortcut.
        self != .testButtons && !(input == .siri && remote != nil && (self == .testMicrophone || dictate))
    }
}

/// All mutable input state lives on the main run loop. No preference reads,
/// process launches or frontmost-app lookups are needed to translate a frame.
final class GlideModel: ObservableObject {
    @Published var config = Configuration() {
        didSet {
            if oldValue.pad != config.pad { touch.cancelStroke() }
            let routeChanged = oldValue.dictates(for: remoteModel) != config.dictates(for: remoteModel)
            if mode == .normal, routeChanged {
                cancelSiriMapping()
                microphone.stop()
            }
            let previous = oldValue.enabledMicrophoneModels
            // Switching from dictation to raw audio can make the remote
            // eligible for capture even when Accessibility is unavailable.
            if routeChanged || previous != config.enabledMicrophoneModels {
                for model in previous where !config.microphoneEnabled(for: model) {
                    microphone.clearReloadOnHold(for: model)
                }
                let enabled = config.microphoneEnabled(for: remoteModel)
                if running && (!trusted || (!enabled && hasAudioOptIn)) {
                    restart()
                } else {
                    reader.voiceSelection = voiceSelection
                    if !enabled && mode == .normal {
                        if remoteModel?.hasClickpad == false && microphone.requested { cancelSiriMapping() }
                        microphone.stop()
                    }
                }
            }
            guard oldValue != config, canSave else { return }
            do {
                let folder = settingsURL.deletingLastPathComponent()
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let encoder = JSONEncoder()
                encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
                try encoder.encode(config).write(to: settingsURL, options: .atomic)
            } catch { issue = error.localizedDescription }
        }
    }
    @Published private(set) var product: Int?
    @Published var previewGeneration: RemoteGeneration = .first
    var remoteModel: RemoteModel? { product.flatMap(RemoteModel.init(rawValue:)) }
    var dictating: Bool { config.dictates(for: remoteModel) }
    func assignment(_ input: Control, app: String) -> Assignment {
        return config.assignment(input, app: app, remote: remoteModel)
    }
    var hasClickpad: Bool { (remoteModel?.generation ?? previewGeneration).hasClickpad }
    @Published private(set) var battery: RemoteBattery?
    @Published private(set) var trusted = false
    @Published private(set) var touchReady = false
    @Published private(set) var hidError: IOReturn?
    @Published var issue: String?
    var microphone = SiriMicrophone()
    private(set) lazy var transcriptions = TranscriptionHistory(
        directory: settingsURL.deletingLastPathComponent().appending(path: "Transcriptions"))
    private var running = false
    @Published var paused = false {
        didSet {
            if paused { endMicrophoneTest() }
            restart()
        }
    }
    private var meterModel: RemoteModel?
    @Published var mode = RemoteMode.normal {
        didSet {
            guard mode != oldValue else { return }
            meterModel = mode == .testMicrophone ? remoteModel : nil
            cancel()
            microphone.resetMeter()
            // Tests can read the remote without permission to send keystrokes.
            // Defer reclaiming it until any HID disconnection callback returns.
            if !trusted && !paused && (mode == .normal || oldValue == .normal) {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.running else { return }
                    self.restart()
                }
            }
        }
    }
    var testing: Bool {
        get { mode == .testButtons }
        set { mode = newValue ? .testButtons : .normal }
    }
    func endMicrophoneTest() {
        if mode == .testMicrophone { mode = .normal }
    }
    @Published var lastInput: Control?
    var editing = false {
        didSet {
            endMicrophoneTest()
            cancel()
        }
    }
    @Published var windowVisible = false {
        didSet {
            if !windowVisible {
                endMicrophoneTest()
                if testing { testing = false }
                activity.contact = nil
                activity.held = []
            }
        }
    }
    let activity = RemoteActivity()
    enum Suspension { case sleep, inactiveSession, quitting }
    @Published private var suspensions: Set<Suspension> = []
    var suspended: Bool { !suspensions.isEmpty }
    var quitting: Bool { suspensions.contains(.quitting) }
    var settingsActive: Bool { windowVisible && !suspended }
    private var seenRemote = false
    private let settingsURL: URL
    private var canSave = false
    private let reader = RemoteReader()
    private var batteryMonitor: RemoteBatteryMonitor?
    private let pad = TouchReader()
    private let output = MacOutput()
    private var frontApp = ""
    private var buttons = ButtonEngine()
    private var touch = TouchEngine()
    private var deadline: DispatchWorkItem?
    private var retry: DispatchWorkItem?
    private var now: Double { ProcessInfo.processInfo.systemUptime }
    // A dictation-only opt-in cannot claim a remote without permission
    // to insert text. Virtual microphone users can still work without it.
    private var activeAudioModels: [RemoteModel] {
        config.enabledMicrophoneModels.filter { !config.dictates(for: $0) || (trusted && TinyASR.available) }
    }
    private var hasAudioOptIn: Bool { !activeAudioModels.isEmpty }
    private var voiceSelection: RemoteReader.VoiceSelection {
        .init(enabled: activeAudioModels, trusted: trusted, mode: mode, testing: meterModel)
    }

    private var capturing: Bool {
        return !paused && (trusted || mode != .normal || hasAudioOptIn)
    }
    private var canSend: Bool { !paused && !editing && !testing && !suspended && trusted }

    var status: String {
        if paused { return "Paused" }
        if hidError == kIOReturnExclusiveAccess { return "Remote in use" }
        if hidError == kIOReturnNotPermitted || hidError == kIOReturnNotPrivileged { return "Input access needed" }
        if hidError != nil { return "Retrying…" }
        return remoteModel?.name ?? (seenRemote ? "Waiting for remote" : "Disconnected")
    }

    init(settingsURL: URL? = nil) {
        self.settingsURL = settingsURL ?? URL.applicationSupportDirectory.appending(path: GlideApp.title + "/settings.json")
        if FileManager.default.fileExists(atPath: self.settingsURL.path) {
            do {
                let saved = try JSONDecoder().decode(Configuration.self, from: Data(contentsOf: self.settingsURL))
                guard (0.18...1.5).contains(saved.holdSeconds),
                      (0.2...3).contains(saved.pad.tracking),
                      (0.2...3).contains(saved.pad.scrolling) else { throw CocoaError(.fileReadCorruptFile) }
                config = saved
            } catch {
                issue = "Couldn’t read settings.json. Saving is disabled until you fix the file and reopen Glide."
                return
            }
        }
        canSave = true
    }

    func start() {
        microphone.restoreReloadChoices(for: config.enabledMicrophoneModels)
        trusted = AXIsProcessTrusted()
        frontApp = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
        reader.onConnection = { [weak self] id, error in
            guard let self else { return }
            self.cancel()
            if id == nil || id != self.meterModel?.rawValue || error != nil { self.endMicrophoneTest() }
            self.microphone.remoteChanged(self.reader.selectedRemote)
            self.stopTouch()
            self.product = id
            if let model = self.remoteModel { self.previewGeneration = model.generation }
            self.observeBattery(self.reader.selectedRemote)
            if id != nil { self.seenRemote = true }
            self.hidError = error
            if let id, self.capturing, error == nil { self.startTouch(product: id) }
        }
        reader.onEdge = { [weak self] control, down in self?.edge(control, down: down) }
        microphone.onTranscription = { [weak self] in self?.transcriptions.record($0) }
        microphone.onRelease = { [weak self] in self?.reader.voiceReleased() }
        microphone.onStreamLost = { [weak self] in self?.cancelSiriMapping() }
        microphone.onCleanupFailure = { [weak self] in
            guard let reason = self?.microphone.cleanupFailure else { return }
            self?.issue = "Microphone paused. \(reason). Verify Bluetooth diagnostics before testing again."
        }
        output.onError = { [weak self] in self?.issue = $0 }
        pad.onFrame = { [weak self] in self?.sample($0, $1, $2, $3) }
        restart()
    }

    private func observeBattery(_ device: RemoteIdentity?) {
        batteryMonitor = nil
        if battery != nil { battery = nil }
        guard let device else { return }
        batteryMonitor = RemoteBatteryMonitor(device: device) { [weak self] level in
            guard let self, self.battery != level else { return }
            self.battery = level
        }
    }

    func changedApplication(_ notification: Notification) {
        microphone.cancelDictation()
        if let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
            frontApp = app.bundleIdentifier ?? ""
        }
    }

    func checkAccess() {
        guard !suspended else { return }
        let access = AXIsProcessTrusted()
        if access != trusted {
            trusted = access
            restart()
        } else if let product, capturing, hidError == nil, touchReady, !pad.connected {
            stopTouch()
            touch = TouchEngine()
            activity.contact = nil
            startTouch(product: product)
        }
    }

    func suspend(_ reason: Suspension = .sleep) {
        guard !quitting, suspensions.insert(reason).inserted else { return }
        ClipboardWriter.shared.cancel()
        NotificationCenter.default.post(name: .glideWillSuspend, object: nil)
        endMicrophoneTest()
        stop()
    }

    func resume(_ reason: Suspension = .sleep) {
        // Wake and session activation can arrive in either order.
        guard !quitting, suspensions.remove(reason) != nil, !suspended else { return }
        restart()
    }

    func restart() {
        guard !suspended else { return }
        stop()
        running = true
        reader.voiceSelection = voiceSelection
        reader.start(capture: capturing)
    }

    func stop() {
        running = false
        cancel()
        observeBattery(nil)
        stopTouch()
        reader.stop()
        product = nil
        hidError = nil
    }

    private func startTouch(product: Int, attempt: Int = 0) {
        if !trusted && mode == .normal { return }
        guard self.product == product, capturing, hidError == nil, pad.available else { return }
        retry?.cancel()
        retry = nil
        // The multitouch service often appears after the consumer control.
        if pad.start(product: product) { touchReady = true; return }
        let delays = [0.08, 0.16, 0.32, 0.64, 1.0, 2.0, 5.0]
        let work = DispatchWorkItem { [weak self] in self?.startTouch(product: product, attempt: attempt + 1) }
        retry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delays[min(attempt, delays.count - 1)], execute: work)
    }

    private func stopTouch() {
        retry?.cancel()
        retry = nil
        pad.stop()
        touchReady = false
    }

    private func cancel() {
        microphone.stop()
        deadline?.cancel()
        deadline = nil
        _ = buttons.cancel()
        output.releaseAll()
        touch = TouchEngine()
        activity.held = []
        activity.contact = nil
        lastInput = nil
    }

    private func cancelSiriMapping() {
        // An interrupted stream can lose the in-band button-up. Release
        // an active modifier without triggering a deferred shortcut.
        send(buttons.cancel(.siri))
        scheduleDeadline()
    }

    private func edge(_ input: Control, down: Bool) {
        let time = now
        if input == .siri {
            let active = !paused && !editing && !suspended && hidError == nil
                && (mode != .testMicrophone || windowVisible)
            let destination = active
                ? mode.microphoneDestination(enabled: config.microphoneEnabled(for: remoteModel), trusted: trusted,
                                             remote: remoteModel, dictate: dictating)
                : nil
            microphone.edge(down: down, destination: destination, product: product)
        }
        let sendMapping = canSend && mode.sendsMapping(for: input, remote: remoteModel, dictate: dictating)
        if input == .click || input.isRing {
            touch.click(down, at: time, input: input)
        }
        if sendMapping {
            let changes = down
                ? buttons.down(input, assignment(input, app: frontApp), at: time, holdSeconds: config.holdSeconds)
                : buttons.up(input, at: time)
            send(changes)
            scheduleDeadline()
        }
        if windowVisible {
            if down { activity.held.insert(input) } else { activity.held.remove(input) }
        }
        if testing && down { lastInput = input }
        if down, !touchReady, let product, retry != nil {
            DispatchQueue.main.async { [weak self] in
                if self?.retry != nil { self?.startTouch(product: product) }
            }
        }
    }

    private func scheduleDeadline() {
        deadline?.cancel()
        deadline = nil
        guard let time = buttons.nextDeadline else { return }
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.canSend else { return }
            self.send(self.buttons.advance(to: self.now))
            self.scheduleDeadline()
        }
        deadline = item
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0, time - now), execute: item)
    }

    private func send(_ effects: [Effect]) {
        for effect in effects {
            switch effect {
            case .begin(.toggleMode): config.pad.mode = config.pad.mode == .pointer ? .scroll : .pointer
            case .begin(let action): output.begin(action)
            case .end(let action): output.end(action)
            case .repeatPress(let action): output.repeatPress(action)
            }
        }
    }

    private func sample(_ x: Double, _ y: Double, _ count: Int, _ time: Double) {
        if !editing, let effect = touch.sample(x: x, y: y, count: count, at: time, options: config.pad,
                                               circularScroll: remoteModel?.hasClickpad == true) {
            switch effect {
            case .move(let dx, let dy): if canSend { output.move(dx: dx, dy: dy) }
            case .scroll(let dx, let dy): if canSend { output.scroll(dx: dx, dy: dy) }
            case .tap: if canSend { send([.begin(.mouse(.left)), .end(.mouse(.left))]) }
            case .swipe(let input):
                if testing { lastInput = input }
                if canSend {
                    let action = config.assignment(input, app: frontApp).press
                    send([.begin(action), .end(action)])
                }
            }
        }
        if windowVisible { activity.contact = count > 0 ? CGPoint(x: x, y: 1 - y) : nil }
    }
}
