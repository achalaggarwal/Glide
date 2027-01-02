import AppKit
import Combine
import Foundation
import GlideCore
import GlideMicIPC
import IOKit.hid
import OSLog

protocol MicrophoneHold: AnyObject {
    func start(_ destination: MicrophoneDestination, reloadBluetooth: Bool, event: @escaping (MicrophoneEvent) -> Void)
    func stop()
    func stopIfWaitingForAudio() -> Bool
    var retryStillValid: Bool { get }
}

extension MicrophoneHold {
    func stopIfWaitingForAudio() -> Bool { false }
    var retryStillValid: Bool { false }
}

enum MicrophoneDestination { case meter, virtualInput, dictation }

enum MicrophoneEvent: Equatable {
    case requested, pending(String), live, level(Double), released, failed(String)
    case dictationFrame([Int16], level: Double)
    case cleanup(Bool?)
}

/// Called on the main run loop. A new hold owns its own decoder, transport,
/// output and cancellation. Only the matching cleanup receipt can unblock a press.
final class SiriMicrophone: ObservableObject {
    enum Status: Equatable { case idle, starting, live, transcribing, failed(String) }
    @Published private(set) var status = Status.idle
    @Published private(set) var level: Double = 0
    @Published private(set) var testFrames = 0
    @Published private(set) var presses = 0
    @Published private(set) var requested = false
    private enum ReloadTest { case off, armed, spent }
    @Published private var reloadTest = ReloadTest.off
    var reloadArmed: Bool { reloadTest == .armed }
    var canRepeatReloadTest: Bool { reloadTest == .spent && current == nil }
    @Published private var pendingCleanup: UUID?
    private var deferredInput: RemoteIdentity?
    private enum Retry {
        case off, armed, detaching(until: TimeInterval)
    }
    private var retry = Retry.off
    private var detaching: Bool {
        if case .detaching = retry { return true }
        return false
    }
    private let uptime: () -> TimeInterval
    private let schedule: (TimeInterval, @escaping () -> Void) -> Void
    var cleanupPending: Bool { pendingCleanup != nil }
    @Published private(set) var cleanupFailure: String?
    var cleanupFailed: Bool { cleanupFailure != nil }
    @Published private var selected: RemoteIdentity?
    private enum ReloadChoice: String { case confirmed, off }
    @Published private var reloadChoices: [RemoteModel: ReloadChoice] = [:]
    private var selectedModel: RemoteModel? { selected.flatMap { RemoteModel(rawValue: $0.product) } }
    var reloadOnHold: Bool { selectedModel.flatMap { reloadChoices[$0] } == .confirmed }
    // Keep the existing A3592 key. Never import consent from a mapping,
    // the old A1513 experiment, another model or a one-off meter test.
    private static func reloadKey(_ model: RemoteModel) -> String {
        model.modelNumber.lowercased() + "ReloadOnVirtualInput"
    }
    private let preferences: UserDefaults?
    @Published private(set) var levels: [Double] = []
    static let waveformLength = 96

    func resetMeter() {
        reloadTest = .off
        presses = 0
        testFrames = 0
        requested = false
        levels = []
    }

    func remoteChanged(_ device: RemoteIdentity?) {
        guard selected != device else { return }
        reloadTest = .off
        stop()
        selected = device
    }

    /// Only a freshly confirmed meter can authorize one service reload cycle.
    /// This is never stored in app defaults or exported with a mapping.
    func armReloadTest() {
        guard current == nil, selectedModel != nil, !cleanupPending, !cleanupFailed else { return }
        if reloadTest == .spent {
            resetMeter()
            status = .idle
        }
        reloadTest = .armed
    }

    // Older builds removed the key for Off. Never infer reload consent
    // from an existing audio opt-in, even after switching audio off and on.
    func restoreReloadChoices(for enabled: [RemoteModel]) {
        for model in RemoteModel.allCases {
            if !enabled.contains(model) { clearReloadOnHold(for: model) }
            else if reloadChoices[model] == nil { saveReloadChoice(.off, for: model) }
        }
    }

    func willReloadOnEnable(for model: RemoteModel) -> Bool {
        selectedModel == model && reloadChoices[model] != .off && !cleanupFailed
    }

    // Only the explicit audio confirmation adopts the new default. Loading
    // settings or running a meter test must never opt a remote in.
    func confirmAudio(for model: RemoteModel) {
        guard willReloadOnEnable(for: model) else { return }
        setReloadOnHold(true)
    }

    func setReloadOnHold(_ enabled: Bool) {
        guard let model = selectedModel else { return }
        guard !enabled || (current == nil && !cleanupFailed && !cleanupPending) else { return }
        saveReloadChoice(enabled ? .confirmed : .off, for: model)
    }

    func clearReloadOnHold(for model: RemoteModel) {
        if reloadChoices[model] == .confirmed { saveReloadChoice(nil, for: model) }
    }

    private func saveReloadChoice(_ choice: ReloadChoice?, for model: RemoteModel) {
        if choice != .confirmed && deferredInput?.product == model.rawValue { deferredInput = nil }
        if choice != .confirmed && selectedModel == model { cancelRetry() }
        reloadChoices[model] = choice
        preferences?.set(choice?.rawValue, forKey: Self.reloadKey(model))
    }

    static let log = Logger(subsystem: "local.glide.remote", category: "Microphone")
    @Published private(set) var dictationSettings = DictationSettings()
    func updateDictationSettings(_ settings: DictationSettings) {
        guard let normalized = settings.normalized else { return }
        if let preferences { normalized.save(to: preferences) }
        dictationSettings = normalized
    }

    @Published private(set) var isDictating = false
    @Published private(set) var liveTranscript = ""
    var onTranscription: (String) -> Void = { _ in }
    var onStreamLost: () -> Void = {}
    var onRelease: () -> Void = {}
    var onCleanupFailure: () -> Void = {}
    var onCleanupFinished: (() -> Void)?
    private let makeHold: (RemoteIdentity) -> MicrophoneHold
    private var current: MicrophoneHold?
    private var currentDestination: MicrophoneDestination?
    private var pendingMeterReason: String?
    private var levelExpiry: DispatchSourceTimer?
    private let recognizer: DictationEngine
    private var dictation: DictationPress?

    convenience init() { self.init(preferences: .standard) { RemoteVoiceHold(remote: $0) } }

    init(preferences: UserDefaults? = nil, recognizer: DictationEngine = .local(),
         uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         schedule: @escaping (TimeInterval, @escaping () -> Void) -> Void = { delay, work in
             DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
         },
         makeHold: @escaping (RemoteIdentity) -> MicrophoneHold) {
        self.preferences = preferences
        if let preferences { dictationSettings = DictationSettings.load(from: preferences) }
        self.recognizer = recognizer
        self.uptime = uptime
        self.schedule = schedule
        self.makeHold = makeHold
        for model in RemoteModel.allCases {
            guard let stored = preferences?.object(forKey: Self.reloadKey(model)) else { continue }
            reloadChoices[model] = (stored as? String) == ReloadChoice.confirmed.rawValue ? .confirmed : .off
        }
    }

    func preloadDictation() {
        guard recognizer.available() else { return }
        recognizer.preload()
    }

    func edge(down: Bool, destination: MicrophoneDestination?, product: Int?) {
        // HID only sends transitions. An up, even with no active capture,
        // must cancel a down that arrived during the previous cleanup.
        deferredInput = nil
        if destination != nil || current != nil {
            Self.log.info("Siri \(down ? "down" : "up", privacy: .public)")
        }
        // Any edge ends the original physical hold's permission to retry.
        // A new virtual-input down can still wait for its own turn below.
        if detaching { stop() }
        guard down, let destination, let product else {
            if current != nil {
                if down { stop() }
                else { finishPress() }
            }
            return
        }
        guard current == nil, status != .transcribing, let selected, selected.product == product,
              let model = RemoteModel(rawValue: product) else { return }
        // A one-hold test cannot silently become an ordinary meter on the
        // next press. Leave its result visible until the next confirmation.
        if destination == .meter && reloadTest == .spent { return }
        let reload = destination == .meter ? reloadArmed : reloadOnHold
        reloadTest = destination == .meter && reload ? .spent : .off
        if let cleanupFailure { status = .failed(cleanupFailure); return }
        if cleanupPending {
            if destination == .virtualInput && reload { deferredInput = selected }
            return
        }
        let deadline = uptime() + 60
        if destination == .dictation {
            guard recognizer.available() else { status = .failed("TinyASR unavailable"); return }
            let press = DictationPress(target: recognizer.capture(), settings: dictationSettings,
                                       stream: recognizer.makeStream?(dictationSettings.keywords))
            dictation = press
            press.stream?.preview = { [weak self, weak press] draft in
                guard let self, let press, self.dictation === press, !press.finished else { return }
                press.draft = draft
                // TinyASR clears a partial just before delivering a commit.
                // Leave the last preview visible until its replacement arrives.
                if !draft.isEmpty { self.showPreview(press) }
            }
        }
        startCapture(destination, selected: selected, model: model, reload: reload, deadline: deadline)
    }

    private func startCapture(_ destination: MicrophoneDestination, selected: RemoteIdentity, model: RemoteModel,
                              reload: Bool, deadline: TimeInterval, retried: Bool = false) {
        let clickpad = model.hasClickpad
        retry = !retried && clickpad && reload && destination != .meter ? .armed : .off
        let hold = makeHold(selected)
        current = hold
        let press = UUID()
        pendingCleanup = press
        currentDestination = destination
        testFrames = 0
        requested = false
        if !retried {
            status = .starting
            if destination == .dictation { isDictating = true }
        } else {
            // A new transport gets a fresh lease, never a fresh hold limit.
            schedule(max(0, deadline - uptime())) { [weak self] in
                guard let self, self.pendingCleanup == press, self.current != nil else { return }
                self.stop()
                self.status = .failed("One-minute hold limit reached")
            }
        }
        if destination == .meter {
            presses += 1
            levels = []
            Self.log.info("Started remote meter test")
        }
        if destination.showsLevel {
            // Drop the reading promptly on missing frames, even before the
            // longer transport timeout. Reuse a single timer for this hold.
            let timer = DispatchSource.makeTimerSource(queue: .main)
            timer.setEventHandler { [weak self, weak hold] in
                guard let self, let hold, self.current === hold else { return }
                self.level = 0
            }
            levelExpiry?.cancel()
            levelExpiry = timer
            timer.resume()
        }
        hold.start(destination, reloadBluetooth: reload) { [weak self, weak hold] event in
            guard let self else { return }
            // Cleanup completes after release, possibly after the hold has
            // deallocated. A failed cleanup blocks subsequent audio requests.
            if case .cleanup(let ok) = event {
                guard self.pendingCleanup == press else { return }
                self.pendingCleanup = nil
                defer { self.onCleanupFinished?() }
                if ok == true {
                    if case .detaching(let until) = self.retry {
                        guard let hold, self.current === hold, hold.retryStillValid, self.selected == selected,
                              self.reloadOnHold, self.uptime() < until else {
                            self.stop()
                            self.status = .failed("Remote stream stopped")
                            return
                        }
                        Self.log.info("No remote audio. Retrying guarded reload after confirmed cleanup")
                        self.startCapture(destination, selected: selected, model: model,
                                          reload: true, deadline: deadline, retried: true)
                        return
                    }
                    self.deliverIfReady()
                    if let device = self.deferredInput, self.selected == device, self.reloadOnHold {
                        self.edge(down: true, destination: .virtualInput, product: device.product)
                    }
                    return
                }
                guard !self.cleanupFailed else { return }
                let reason = ok == nil ? "Helper didn’t confirm cleanup" : "Check Bluetooth diagnostic settings"
                self.cleanupFailure = reason
                Self.log.error("Microphone paused: \(reason, privacy: .public)")
                self.reloadTest = .off
                self.saveReloadChoice(.off, for: model)
                let release = !clickpad && self.selected == selected
                    && self.currentDestination == .virtualInput && self.requested
                self.stop()
                self.status = .failed(reason)
                if release { self.onStreamLost() }
                self.onCleanupFailure()
                return
            }
            guard let hold, self.current === hold else { return }
            switch event {
            case .cleanup: break
            case .requested:
                guard !self.requested else { return }
                self.requested = true
                if case .armed = self.retry { self.watchForAudio(press: press, deadline: deadline) }
            case .pending(let reason):
                if destination == .meter && self.testFrames == 0 { self.pendingMeterReason = reason }
            case .live:
                guard !self.detaching else { self.stop(); return }
                self.retry = .off
                self.status = .live
            case .level(let value), .dictationFrame(_, let value):
                guard !self.detaching else { self.stop(); return }
                self.retry = .off
                if case .dictationFrame(let samples, _) = event {
                    guard destination == .dictation, let press = self.dictation else { return }
                    guard press.append(samples) else {
                        self.stop()
                        self.status = .failed("One-minute hold limit reached")
                        return
                    }
                    if press.stream != nil && press.samples.count >= 1_600 {
                        self.submit(press, final: false)
                        guard self.current === hold else { return }
                    }
                }
                guard destination.showsLevel else { return }
                self.testFrames += 1
                if self.levels.count == Self.waveformLength { self.levels.removeFirst() }
                self.levels.append(value)
                if self.status != .live { self.status = .live }
                if self.level != value { self.level = value }
                self.levelExpiry?.schedule(deadline: .now() + 0.15)
            case .failed(let message):
                // Before a first-generation stream starts its normal HID
                // release still works. A missing helper must not eat the key.
                let lostRelease = !clickpad && destination == .virtualInput && self.requested
                self.stop()
                self.status = .failed(message)
                Self.log.error("Remote capture failed: \(message, privacy: .public)")
                if lostRelease { self.onStreamLost() }
            case .released:
                self.finishPress()
                if !clickpad { self.onRelease() }
            }
        }
    }

    private func watchForAudio(press: UUID, deadline: TimeInterval) {
        let due = uptime() + 1.5
        schedule(1.5) { [weak self] in
            guard let self, self.pendingCleanup == press, case .armed = self.retry,
                  let hold = self.current, self.reloadOnHold, self.status == .starting else { return }
            let now = self.uptime()
            guard now < min(due + 1, deadline) else { return }
            // Keep the original press alive. Its matching end reply alone
            // can start a new transport, after the helper's reader has exited.
            self.retry = .detaching(until: min(now + 3, deadline))
            if !hold.stopIfWaitingForAudio() { self.retry = .off }
        }
    }

    private func cancelRetry() {
        if detaching { stop() }
        else { retry = .off }
    }

    private func showPreview(_ press: DictationPress) {
        let preview = press.preview
        if !preview.isEmpty, preview != liveTranscript { liveTranscript = preview }
    }

    private func submit(_ press: DictationPress, final: Bool) {
        let samples = press.samples
        press.samples = []
        let complete: (Result<String, Error>) -> Void = { [weak self, weak press] result in
            guard let self, let press, self.dictation === press, !press.finished else { return }
            switch result {
            case .failure:
                self.stop()
                self.status = .failed("Transcription failed")
            case .success(let text):
                press.commit(text, final: final)
                self.showPreview(press)
                if final { self.deliverIfReady() }
            }
        }
        if let stream = press.stream {
            stream.submit(samples, final: final, completion: complete)
        } else {
            recognizer.transcribe(samples, press.settings.keywords, complete)
        }
    }

    /// Either HID button-up or an in-band release ends capture. Keep the
    /// same dictation and its visible text while the final words arrive.
    private func finishPress() {
        let reason = pendingMeterReason ?? "No audio received"
        guard let press = dictation, press.received > 0 else {
            let empty = dictation != nil || (currentDestination == .meter && requested && testFrames == 0)
            stop()
            if empty && !cleanupFailed { status = .failed(reason) }
            return
        }
        status = .transcribing
        stopCapture()
        guard dictation === press, !cleanupFailed else { return }
        submit(press, final: true)
    }

    // Final recognition and diagnostic cleanup run in parallel. Neither
    // alone can authorize a paste, and partial words never enter history.
    private func deliverIfReady() {
        guard current == nil, !cleanupPending, !cleanupFailed, let press = dictation, press.finished else { return }
        let text = press.text
        guard !text.isEmpty else {
            endDictation()
            status = .failed("No speech detected")
            return
        }
        onTranscription(text)
        guard dictation === press else { return }
        let finish: (Bool) -> Void = { [weak self, weak press] sent in
            guard let self, let press, self.dictation === press else { return }
            Self.log.info("Transcription complete, paste sent: \(sent, privacy: .public)")
            self.endDictation()
            self.status = sent ? .idle : .failed("Paste unavailable")
        }
        guard let target = press.target else { finish(false); return }
        target.insert(text, trailingSpace: press.settings.trailingSpace, active: { [weak self, weak press] in
            guard let press, press.target != nil else { return false }
            return self?.dictation === press
        }, completion: finish)
    }

    func cancelDictation() {
        // Returning to the original app must never restore a cancelled Paste.
        // The user can still retrieve the completed hold in Transcriptions.
        let target = dictation?.target
        dictation?.target = nil
        if dictation != nil { cancelRetry() }
        target?.cancel()
    }

    private func endDictation() {
        let target = dictation?.target
        dictation = nil
        target?.cancel()
        if isDictating { isDictating = false }
        if !liveTranscript.isEmpty { liveTranscript = "" }
    }

    func stop() {
        endDictation()
        if status != .idle { status = .idle }
        stopCapture()
    }

    private func stopCapture() {
        deferredInput = nil
        let hold = detaching ? nil : current
        retry = .off
        current = nil
        hold?.stop()
        if currentDestination == .meter {
            Self.log.info("Meter stopped with \(self.testFrames, privacy: .public) decoded frames")
        }
        if currentDestination == .virtualInput || currentDestination == .dictation {
            if currentDestination == .virtualInput {
                Self.log.info("Virtual microphone muted after \(self.testFrames, privacy: .public) decoded frames")
            } else {
                Self.log.info("Dictation stopped after \(self.testFrames, privacy: .public) decoded frames")
            }
            levels = []
            testFrames = 0
            requested = false
        }
        currentDestination = nil
        pendingMeterReason = nil
        levelExpiry?.cancel()
        levelExpiry = nil
        if level != 0 { level = 0 }
    }

    deinit { current?.stop() }
}

private extension MicrophoneDestination {
    var showsLevel: Bool {
        true
    }
}

/// Per-press audio path. The local test consumes decoded PCM here, before
/// any resampling, and never opens the virtual device.
final class RemoteVoiceStream {
    private let decode: (Data) -> [Int16]?
    private let output: GlideAudioOutput?
    private let destination: MicrophoneDestination
    private var meter = VoiceLevel()

    init?(_ destination: MicrophoneDestination, remote: RemoteModel = .a1513,
          makeOutput: () -> GlideAudioOutput? = { GlideAudioOutput() }) {
        self.destination = destination
        switch remote {
        case .a1513:
            guard let decoder = SpeexDecoder() else { return nil }
            decode = decoder.decode
        case .a2540, .a2854, .a3592:
            guard let decoder = RemoteOpusDecoder() else { return nil }
            decode = { packet in
                guard ClickpadVoicePacket.opusLength.contains(packet.count), packet.first == 0xB8 else { return nil }
                return decoder.decode(packet)
            }
        case .a1962:
            // The white-ring model normally sends Opus inside a first-gen
            // report. Also accept verified Speex reports. Never switch codec
            // on a malformed frame or feed a rejected frame to another decoder.
            guard let opus = RemoteOpusDecoder(), let speex = SpeexDecoder() else { return nil }
            var usesOpus: Bool?
            decode = { packet in
                let isOpus = packet.first == 0xB8
                guard usesOpus == nil || usesOpus == isOpus else { return nil }
                guard !isOpus || (2...94).contains(packet.count) else { return nil }
                guard let samples = isOpus ? opus.decode(packet) : speex.decode(packet) else { return nil }
                usesOpus = isOpus
                return samples
            }
        }
        switch destination {
        case .meter, .dictation: output = nil
        case .virtualInput:
            guard let device = makeOutput() else { return nil }
            output = device
        }
    }

    func process(_ frame: Data) -> MicrophoneEvent? {
        guard let samples = decode(frame) else { return nil }
        if destination == .dictation { return .dictationFrame(samples, level: meter.update(samples)) }
        guard let output else { return .level(meter.update(samples)) }
        output.write(samples)
        return MicrophoneDestination.virtualInput.showsLevel ? .level(meter.update(samples)) : .live
    }

    func mute() { output?.mute() }
    func stop() { output?.stop() }
}

/// A helper renewal reports the absence of frames every 400 ms. An error,
/// unsupported packet, or even one undecodable voice frame vetoes the retry.
struct ClickpadFeed {
    private(set) var eligible = true
    private var lastReport: TimeInterval?

    mutating func cancel() { eligible = false }

    mutating func pending(_ reason: String, product: Int, at now: TimeInterval) {
        guard let model = ClickpadMicrophone.modelNumber(for: product),
              reason == "No PacketLogger output" || reason == "No incoming packets" ||
              reason == "No \(model) match" || reason == "No \(model) audio" else {
            cancel()
            return
        }
        lastReport = now
    }

    func canRetry(at now: TimeInterval) -> Bool {
        guard eligible, let lastReport else { return false }
        return now >= lastReport && now - lastReport <= 0.8
    }
}

/// Keep device discovery, HAL setup, HID and decoding off the
/// button/trackpad run loop. Serialize teardown before any subsequent start.
final class RemoteVoiceHold: NSObject, MicrophoneHold, MicrophoneEvents {
    private static let queue = DispatchQueue(label: "Glide.Speech", qos: .userInitiated)
    private let connection: NSXPCConnection
    private let lock = NSLock()
    private var cancelled = false
    private var feed = ClickpadFeed()
    var retryStillValid: Bool { lock.withLock { feed.eligible } }
    private var active: Bool { lock.withLock { !cancelled } }
    private var heartbeat: DispatchSourceTimer?
    private var report: ((MicrophoneEvent) -> Void)?
    private let remote: RemoteIdentity
    private var device: IOHIDDevice?
    private var clickpadAudio: IOHIDDevice?
    private var audio: RemoteVoiceStream?
    private var started = false
    private var isMeter = false
    private var live = false
    private var waiting = "Audio helper timed out"
    private var inputRequestDeclined = false
    private var beginSent = false
    private var lastFrame: TimeInterval = 0
    private let began = ProcessInfo.processInfo.systemUptime
    private var client: MicrophoneRequest? { connection.remoteObjectProxy as? MicrophoneRequest }

    init(remote: RemoteIdentity,
         connection: NSXPCConnection = NSXPCConnection(machServiceName: MicrophoneIPC.service, options: .privileged)) {
        self.connection = connection
        self.remote = remote
        super.init()
    }

    func start(_ destination: MicrophoneDestination, reloadBluetooth: Bool, event: @escaping (MicrophoneEvent) -> Void) {
        // AppKit can run only its modal loop during Quit. Deliver every
        // event in the same order there as on the serial speech queue, so
        // cleanup cannot overtake the last audio frame, release or failure.
        report = { value in
            RunLoop.main.perform(inModes: [.common, .modalPanel]) { event(value) }
        }
        connection.remoteObjectInterface = NSXPCInterface(with: MicrophoneRequest.self)
        connection.exportedInterface = NSXPCInterface(with: MicrophoneEvents.self)
        connection.exportedObject = self
        connection.interruptionHandler = { [weak self] in
            // A replacement helper cannot acknowledge this session.
            self?.failed("Microphone helper interrupted")
            self?.connection.invalidate()
        }
        connection.invalidationHandler = { [weak self] in
            if let self { self.lock.withLock { if !self.cancelled { self.feed.cancel() } } }
            Self.queue.async { [weak self] in
                guard let self else { return }
                self.finish(.failed(self.beginSent ? "Microphone helper interrupted" : MicrophoneAccess.unavailable))
            }
        }
        connection.resume()
        // Creating a proxy does not contact launchd or authenticate the app.
        // Do both on this connection before opening HAL or requesting capture.
        MicrophoneAccess.check(connection) { [weak self] allowed in
            Self.queue.async { [weak self] in
                guard let self, self.active else { return }
                guard allowed else { self.finish(.failed(MicrophoneAccess.unavailable)); return }
                self.begin(destination, reloadBluetooth: reloadBluetooth)
            }
        }
    }

    private func begin(_ destination: MicrophoneDestination, reloadBluetooth: Bool) {
        guard let model = RemoteModel(rawValue: remote.product) else {
            self.finish(.failed("Unsupported microphone")); return
        }
        if model.hasClickpad {
            guard let id = remote.identifier, let endpoint = ClickpadMicrophone.find(product: remote.product),
                  endpoint.identifier == id else {
                self.finish(.failed("No matching \(model.modelNumber) microphone")); return
            }
            self.clickpadAudio = endpoint.device
        } else if model == .a1513 {
            // Only the A1513 requires a 0x98 start/stop command. The
            // A1962 sends its voice reports during the physical hold.
            guard let device = Self.voiceDevice() else {
                self.finish(.failed("No A1513 control interface")); return
            }
            let result = IOHIDDeviceOpen(device, 0)
            guard result == kIOReturnSuccess else {
                self.finish(.failed(String(format: "Mic access error %08x", result))); return
            }
            self.device = device
        }
        guard self.active, let audio = RemoteVoiceStream(destination, remote: model) else {
            self.finish(.failed(destination == .virtualInput ? "Glide Microphone unavailable" : "Decoder unavailable"))
            return
        }
        self.lock.withLock { self.audio = audio }
        guard self.active else { return }
        self.isMeter = destination == .meter
        guard let client = self.client else { self.finish(.failed("Audio helper unavailable")); return }
        guard self.active else { return }
        self.beginSent = true
        client.begin(meter: self.isMeter, product: model.rawValue, reloadBluetooth: reloadBluetooth)
        self.lastFrame = ProcessInfo.processInfo.systemUptime
        // Renewal requires a responsive main loop receiving HID release
        // events. An app crash or hang also expires the helper's lease.
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 0.4, repeating: 0.4)
        timer.setEventHandler { [weak self] in
            Self.queue.async { [weak self] in self?.tick() }
        }
        self.heartbeat = timer
        timer.resume()
    }

    private func tick() {
        guard active else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if MicrophoneIPC.usesLiveDiagnostics(meter: isMeter) && now - began >= 60 {
            finish(.failed("One-minute hold limit reached"))
        }
        else if now - began >= 300 { finish(.failed("Five-minute limit reached")) }
        // A cold PacketLogger launch can take several seconds. Only wait
        // while Siri is physically held. Never pre-warm with an idle capture.
        else if now - lastFrame > (live ? 1 : (clickpadAudio == nil ? 3 : 10)) {
            finish(.failed(live ? "Remote stream stopped" : waiting))
        }
        else { client?.renew() }
    }

    func prepared() {
        Self.queue.async {
            guard self.active, self.beginSent, !self.started else { return }
            if let microphone = self.clickpadAudio {
                // Only address the matching microphone, never management,
                // radio, IR, buttons or the digitizer.
                self.inputRequestDeclined = !self.enableClickpadInput(microphone)
                if self.inputRequestDeclined { self.lock.withLock { self.feed.cancel() } }
            } else if self.device != nil {
                let result = self.stream(true)
                guard result == kIOReturnSuccess else {
                    self.finish(.failed(String(format: "Mic request failed %08x", result))); return
                }
            }
            // A release can race the synchronous A1513 start report. Remember
            // its success so the queued teardown still sends the stop report.
            self.started = true
            SiriMicrophone.log.info("Audio helper prepared")
            guard self.active else { return }
            self.updateWaiting(self.inputRequestDeclined ? "Mic input request declined" : "No Bluetooth audio")
            self.lastFrame = ProcessInfo.processInfo.systemUptime
            self.report?(.requested)
        }
    }

    func pending(_ reason: String) {
        lock.withLock { feed.pending(reason, product: remote.product, at: ProcessInfo.processInfo.systemUptime) }
        Self.queue.async {
            guard self.active, self.started, !self.live else { return }
            if self.inputRequestDeclined && reason == "No PacketLogger output" {
                self.updateWaiting("No feed · Mic request declined")
            } else if self.inputRequestDeclined, let model = RemoteModel(rawValue: self.remote.product),
                      reason == "No \(model.modelNumber) audio" {
                self.updateWaiting("Mic input request declined")
            } else { self.updateWaiting(reason) }
        }
    }

    // Preserve the last observation for early release without presenting
    // a failure while PacketLogger is still starting.
    private func updateWaiting(_ message: String) {
        guard waiting != message else { return }
        waiting = message
        if isMeter { report?(.pending(message)) }
    }

    func speech(_ frame: Data) {
        // Mark receipt before queueing the decoder. The watchdog must never
        // mistake a queued frame or a silent Opus packet for a missing stream.
        lock.withLock { feed.cancel() }
        Self.queue.async { [self] in
            guard self.active, self.started else { return }
            guard let event = self.audio?.process(frame) else {
                self.updateWaiting("Audio decoding failed")
                return
            }
            guard self.active else { return }
            self.lastFrame = ProcessInfo.processInfo.systemUptime
            if !self.live { SiriMicrophone.log.info("First decoded frame") }
            if self.live && event == .live { return }
            self.live = true
            self.report?(event)
        }
    }

    func released() {
        lock.withLock { feed.cancel() }
        Self.queue.async { self.finish(.released) }
    }

    func failed(_ message: String) {
        lock.withLock { feed.cancel() }
        Self.queue.async { self.finish(.failed(message)) }
    }

    private func finish(_ event: MicrophoneEvent) {
        guard active else { return }
        stop()
        report?(event)
    }

    func stop() { _ = stop(waitingOnly: false) }

    func stopIfWaitingForAudio() -> Bool { stop(waitingOnly: true) }

    private func stop(waitingOnly: Bool) -> Bool {
        let first = lock.withLock {
            if cancelled { return false }
            if waitingOnly && !feed.canRetry(at: ProcessInfo.processInfo.systemUptime) { return false }
            cancelled = true
            audio?.mute()
            return true
        }
        guard first else { return false }
        Self.queue.async {
            self.heartbeat?.cancel()
            // Request diagnostic cleanup before potentially blocking HAL teardown.
            // The output buffer is already muted and cannot be reused.
            let connection = self.connection
            let report = self.report
            if self.live {
                let elapsed = Int(((self.lastFrame - self.began) * 1000).rounded())
                SiriMicrophone.log.info("Last decoded frame at \(elapsed, privacy: .public) ms from press")
            }
            let sent = self.beginSent
            HelperReply.cleanup(beginSent: sent) { receipt in
                let proxy = connection.remoteObjectProxyWithErrorHandler { _ in receipt.finish(nil) }
                guard let helper = proxy as? MicrophoneRequest else { receipt.finish(nil); return }
                helper.end { receipt.finish($0) }
            } completion: { success in
                if sent && success == true { SiriMicrophone.log.info("Helper confirmed cleanup") }
                connection.invalidate()
                // A fast helper can reply while this queue is still closing
                // HID or HAL. Publish completion only after both have finished.
                Self.queue.async { report?(.cleanup(success)) }
            }
            if self.started && self.device != nil { _ = self.stream(false) }
            if let device = self.device { IOHIDDeviceClose(device, 0) }
            self.device = nil
            self.clickpadAudio = nil
            self.audio?.stop()
            self.lock.withLock { self.audio = nil }
        }
        return true
    }

    private func enableClickpadInput(_ microphone: IOHIDDevice) -> Bool {
        guard ClickpadMicrophone.hasInputEnableReport(microphone),
              IOHIDDeviceOpen(microphone, 0) == kIOReturnSuccess else { return false }
        defer { IOHIDDeviceClose(microphone, 0) }
        guard active else { return false }
        var enable: UInt8 = 0xAF
        return IOHIDDeviceSetReport(microphone, kIOHIDReportTypeFeature, 0xFF, &enable, 1) == kIOReturnSuccess
    }

    private static func voiceDevice() -> IOHIDDevice? {
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOHIDManagerOptions.independentDevices.rawValue)
        let matches = RemoteReport.vendors.map {
            [kIOHIDVendorIDKey: $0, kIOHIDProductIDKey: RemoteModel.a1513.rawValue,
             kIOHIDPrimaryUsagePageKey: 0xff00, kIOHIDPrimaryUsageKey: 0x0b]
        }
        IOHIDManagerSetDeviceMatchingMultiple(manager, matches as CFArray)
        guard let devices = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> else { return nil }
        // An attached charging cable can add a second management collection.
        let wireless = devices.filter {
            let transport = IOHIDDeviceGetProperty($0, kIOHIDTransportKey as CFString) as? String
            return transport?.uppercased() != "USB"
        }
        return wireless.count == 1 ? wireless.first : nil
    }

    private func stream(_ enabled: Bool) -> IOReturn {
        guard let device else { return kIOReturnNoDevice }
        var report: [UInt8] = [0x98, enabled ? 1 : 0]
        return IOHIDDeviceSetReport(device, kIOHIDReportTypeFeature, 0x98, &report, 2)
    }
}

extension ClickpadMicrophone {
    // A 99-byte Opus notification and the HID feature used to request
    // input are separate reports. Inspect the latter before writing to it.
    static func hasInputEnableReport(_ device: IOHIDDevice) -> Bool {
        guard let elements = IOHIDDeviceCopyMatchingElements(device, nil, 0) as? [IOHIDElement] else { return false }
        return elements.contains {
            IOHIDElementGetType($0) == kIOHIDElementTypeFeature &&
            IOHIDElementGetReportID($0) == 0xFF &&
            IOHIDElementGetReportSize($0) == UInt32(ClickpadVoicePacket.maxPayload * 8) &&
            IOHIDElementGetReportCount($0) == 1
        }
    }
}
