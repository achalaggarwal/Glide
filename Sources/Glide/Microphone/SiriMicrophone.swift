import Combine
import Foundation
import GlideCore
import GlideMicIPC
import IOKit.hid
import OSLog

protocol MicrophoneHold: AnyObject {
    func start(_ destination: MicrophoneDestination, reloadBluetooth: Bool, event: @escaping (MicrophoneEvent) -> Void)
    func stop()
}

enum MicrophoneDestination { case meter, virtualInput, dictation }

enum MicrophoneEvent: Equatable {
    case requested, pending(String), live, level(Double), released, failed(String)
    case dictationFrame([Int16], level: Double)
    case cleanup(Bool)
}

/// Once begin is sent, either mode can have enabled diagnostics, even if
/// prepared never arrives. Only an affirmative end reply proves cleanup.
final class CleanupReceipt {
    private let lock = NSLock()
    private var completion: ((Bool) -> Void)?

    private init(completion: @escaping (Bool) -> Void) {
        self.completion = completion
    }

    static func request(beginSent: Bool, timeout: DispatchTimeInterval = .seconds(3),
                        sendEnd: (CleanupReceipt) -> Void, completion: @escaping (Bool) -> Void) {
        guard beginSent else { completion(true); return }
        let receipt = CleanupReceipt(completion: completion)
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { receipt.finish(nil) }
        sendEnd(receipt)
    }

    func finish(_ result: Bool?) {
        let action = lock.withLock {
            defer { completion = nil }
            return completion
        }
        action?(result == true)
    }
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
    @Published private(set) var handsFree = false
    // Finish before the helper closes its independent 58–59 second
    // diagnostics window. Never cycle Bluetooth to extend a session.
    static let handsFreeSeconds = 55
    // Mapping delays can be as long as 1.5 seconds. A long shortcut
    // preference must never turn an ordinary mic hold into a toggle.
    static let maximumTapSeconds = 0.4
    private let uptime: () -> TimeInterval
    private var tapDeadline: TimeInterval?
    private var sessionDeadline: TimeInterval?
    private var sessionTimer: DispatchSourceTimer?
    private enum ReloadTest { case off, armed, spent }
    @Published private var reloadTest = ReloadTest.off
    var reloadArmed: Bool { reloadTest == .armed }
    var canRepeatReloadTest: Bool { reloadTest == .spent && current == nil }
    @Published private var pendingCleanup: UUID?
    private var deferredInput: RemoteIdentity?
    var cleanupPending: Bool { pendingCleanup != nil }
    @Published private(set) var cleanupFailed = false
    @Published private var selected: RemoteIdentity?
    @Published private var reloadModels = Set<RemoteModel>()
    private var selectedModel: RemoteModel? { selected.flatMap { RemoteModel(rawValue: $0.product) } }
    var reloadOnHold: Bool { selectedModel.map(reloadModels.contains) ?? false }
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

    func setReloadOnHold(_ enabled: Bool) {
        guard let model = selectedModel else { return }
        guard enabled else { clearReloadOnHold(for: model); return }
        guard current == nil, !cleanupFailed, !cleanupPending else { return }
        preferences?.set("confirmed", forKey: Self.reloadKey(model))
        reloadModels.insert(model)
    }

    func clearReloadOnHold(for model: RemoteModel) {
        if deferredInput?.product == model.rawValue { deferredInput = nil }
        guard reloadModels.contains(model) else { return }
        preferences?.removeObject(forKey: Self.reloadKey(model))
        reloadModels.remove(model)
    }

    private static let log = Logger(subsystem: "local.glide.remote", category: "Microphone")
    var onStreamLost: () -> Void = {}
    var onRelease: () -> Void = {}
    var onCleanupFailure: () -> Void = {}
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
         makeHold: @escaping (RemoteIdentity) -> MicrophoneHold) {
        self.preferences = preferences
        self.recognizer = recognizer
        self.uptime = uptime
        self.makeHold = makeHold
        reloadModels = Set(RemoteModel.allCases.filter {
            preferences?.string(forKey: Self.reloadKey($0)) == "confirmed"
        })
    }

    func edge(down: Bool, destination: MicrophoneDestination?, product: Int?, tapThreshold: TimeInterval? = nil) {
        // HID only sends transitions. An up, even with no active capture,
        // must cancel a down that arrived during the previous cleanup.
        deferredInput = nil
        if handsFree {
            if down { stopHandsFree() }
            return
        }
        let now = uptime()
        guard down, let destination, let product else {
            if current != nil {
                if down { stop() }
                else if let tapDeadline, now < tapDeadline, tapThreshold != nil,
                        destination == currentDestination, product == selected?.product {
                    continueAfterTap()
                } else { finishPress() }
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
        guard !cleanupFailed else { status = .failed("Check Bluetooth diagnostic settings"); return }
        if cleanupPending {
            if destination == .virtualInput && reload && tapThreshold == nil { deferredInput = selected }
            return
        }
        if destination == .dictation {
            guard recognizer.available() else { status = .failed("TinyASR unavailable"); return }
            guard let target = recognizer.capture() else { status = .failed("Focus an editable text field"); return }
            dictation = DictationPress(target: target)
        }
        let clickpad = model.hasClickpad
        if clickpad, destination != .meter, let tapThreshold, tapThreshold > 0 {
            tapDeadline = now + min(tapThreshold, Self.maximumTapSeconds)
            sessionDeadline = now + Double(Self.handsFreeSeconds)
        }
        let hold = makeHold(selected)
        current = hold
        let press = UUID()
        pendingCleanup = press
        currentDestination = destination
        testFrames = 0
        requested = false
        status = .starting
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
                if ok {
                    self.deliverIfReady()
                    if let device = self.deferredInput, self.selected == device, self.reloadOnHold {
                        self.edge(down: true, destination: .virtualInput, product: device.product)
                    }
                    return
                }
                guard !self.cleanupFailed else { return }
                self.cleanupFailed = true
                self.reloadTest = .off
                self.clearReloadOnHold(for: model)
                let release = !clickpad && self.selected == selected
                    && self.currentDestination == .virtualInput && self.requested
                self.stop()
                self.status = .failed("Check Bluetooth diagnostic settings")
                if release { self.onStreamLost() }
                self.onCleanupFailure()
                return
            }
            guard let hold, self.current === hold else { return }
            switch event {
            case .cleanup: break
            case .requested:
                self.requested = true
            case .pending(let reason):
                if destination == .meter && self.testFrames == 0 { self.pendingMeterReason = reason }
            case .live: self.status = .live
            case .level(let value), .dictationFrame(_, let value):
                if case .dictationFrame(let samples, _) = event {
                    guard destination == .dictation, let press = self.dictation else { return }
                    guard press.append(samples) else {
                        self.stop()
                        self.status = .failed("One-minute hold limit reached")
                        return
                    }
                    if self.handsFree && press.samples.count >= 1_600 {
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

    private func continueAfterTap() {
        tapDeadline = nil
        if let press = dictation {
            guard press.target.isCurrent, let stream = recognizer.makeStream?() else {
                stop()
                status = .failed("Can’t start continuous dictation")
                return
            }
            press.stream = stream
        }
        handsFree = true
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + 0.5, repeating: 0.5)
        timer.setEventHandler { [weak self] in self?.checkHandsFree() }
        sessionTimer = timer
        timer.resume()
    }

    func checkHandsFree() {
        guard handsFree, let sessionDeadline else { return }
        if let press = dictation, !press.target.isCurrent {
            stop()
            status = .failed("Text field changed")
        } else if uptime() >= sessionDeadline { stopHandsFree() }
    }

    func stopHandsFree() {
        if handsFree { finishPress() }
    }

    /// Stream only settled phrases. Anything returned after Stop waits for
    /// cleanup alongside the final words. Never type a speculative partial.
    private func submit(_ press: DictationPress, final: Bool) {
        guard let stream = press.stream else { return }
        let samples = press.samples
        press.samples = []
        stream.submit(samples, final: final) { [weak self, weak press] result in
            guard let self, let press, self.dictation === press else { return }
            switch result {
            case .failure:
                self.stop()
                self.status = .failed("Transcription failed")
            case .success(let text):
                if self.handsFree {
                    if !text.isEmpty && !press.insert(text) {
                        self.stop()
                        self.status = .failed("Couldn’t insert text")
                    }
                } else {
                    if !text.isEmpty {
                        if !press.pendingText.isEmpty { press.pendingText += " " }
                        press.pendingText += text
                    }
                    if final {
                        press.result = .success(press.pendingText)
                        self.deliverIfReady()
                    }
                }
            }
        }
    }

    /// Both HID button-up and an in-band release finish the same press.
    /// A tap cancelled before the stream request is not a failed capture.
    private func finishPress() {
        let press = dictation
        let emptyMeter = currentDestination == .meter && requested && testFrames == 0
        let reason = pendingMeterReason ?? "No audio received"
        stop()
        guard !cleanupFailed else { return }
        if emptyMeter { status = .failed(reason) }
        guard let press else { return }
        guard press.received > 0 else { status = .failed(reason); return }
        guard press.target.isCurrent else { status = .failed("Text field changed"); return }
        dictation = press
        status = .transcribing
        if press.stream != nil {
            submit(press, final: true)
            return
        }
        recognizer.transcribe(press.samples) { [weak self, weak press] result in
            guard let self, let press, self.dictation === press else { return }
            press.result = result
            self.deliverIfReady()
        }
        press.samples = []
    }

    // Recognition and helper cleanup run concurrently. Both must succeed
    // for this exact press before we touch the original field.
    private func deliverIfReady() {
        guard !cleanupPending, !cleanupFailed, let press = dictation, let result = press.result else { return }
        dictation = nil
        switch result {
        case .failure: status = .failed("Transcription failed")
        case .success(let text):
            if text.isEmpty { status = press.didInsert ? .idle : .failed("No speech detected") }
            else { status = press.insert(text) ? .idle : .failed("Couldn’t insert text") }
        }
    }

    func cancelDictation() {
        if dictation != nil { stop() }
    }

    func stop() {
        sessionTimer?.cancel()
        sessionTimer = nil
        sessionDeadline = nil
        tapDeadline = nil
        if handsFree { handsFree = false }
        dictation = nil
        deferredInput = nil
        let hold = current
        current = nil
        hold?.stop()
        if currentDestination == .meter {
            Self.log.info("Meter stopped with \(self.testFrames, privacy: .public) decoded frames")
        }
        if currentDestination == .virtualInput || currentDestination == .dictation {
            if currentDestination == .virtualInput {
                Self.log.info("Virtual microphone muted after \(self.testFrames, privacy: .public) decoded frames")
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
        if status != .idle { status = .idle }
    }

    deinit { sessionTimer?.cancel(); current?.stop() }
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

/// Keep device discovery, HAL setup, HID and decoding off the
/// button/trackpad run loop. Serialize teardown before any subsequent start.
private final class RemoteVoiceHold: NSObject, MicrophoneHold, MicrophoneEvents {
    private static let queue = DispatchQueue(label: "Glide.Speech", qos: .userInitiated)
    private let connection = NSXPCConnection(machServiceName: MicrophoneIPC.service, options: .privileged)
    private let lock = NSLock()
    private var cancelled = false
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

    init(remote: RemoteIdentity) {
        self.remote = remote
        super.init()
    }

    func start(_ destination: MicrophoneDestination, reloadBluetooth: Bool, event: @escaping (MicrophoneEvent) -> Void) {
        report = event
        connection.remoteObjectInterface = NSXPCInterface(with: MicrophoneRequest.self)
        connection.exportedInterface = NSXPCInterface(with: MicrophoneEvents.self)
        connection.exportedObject = self
        connection.interruptionHandler = { [weak self] in
            // A replacement helper cannot acknowledge this session.
            self?.connection.invalidate()
            self?.failed("Microphone helper interrupted")
        }
        connection.invalidationHandler = { [weak self] in self?.failed("Reinstall the audio helper") }
        connection.resume()
        Self.queue.async { [self] in
            guard self.active else { return }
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
            guard self.active, !self.started else { return }
            if let microphone = self.clickpadAudio {
                // Only address the matching microphone, never management,
                // radio, IR, buttons or the digitizer.
                self.inputRequestDeclined = !self.enableClickpadInput(microphone)
            } else if self.device != nil {
                let result = self.stream(true)
                guard result == kIOReturnSuccess else {
                    self.finish(.failed(String(format: "Mic request failed %08x", result))); return
                }
            }
            // A release can race the synchronous A1513 start report. Remember
            // its success so the queued teardown still sends the stop report.
            self.started = true
            guard self.active else { return }
            self.updateWaiting(self.inputRequestDeclined ? "Mic input request declined" : "No Bluetooth audio")
            self.lastFrame = ProcessInfo.processInfo.systemUptime
            DispatchQueue.main.async { self.report?(.requested) }
        }
    }

    func pending(_ reason: String) {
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
        if isMeter {
            DispatchQueue.main.async { [weak self] in self?.report?(.pending(message)) }
        }
    }

    func speech(_ frame: Data) {
        Self.queue.async { [self] in
            guard self.active, self.started else { return }
            guard let event = self.audio?.process(frame) else {
                self.updateWaiting("Audio decoding failed")
                return
            }
            guard self.active else { return }
            self.lastFrame = ProcessInfo.processInfo.systemUptime
            if self.live && event == .live { return }
            self.live = true
            DispatchQueue.main.async { [weak self] in self?.report?(event) }
        }
    }

    func released() { Self.queue.async { self.finish(.released) } }
    func failed(_ message: String) { Self.queue.async { self.finish(.failed(message)) } }

    private func finish(_ event: MicrophoneEvent) {
        guard active else { return }
        stop()
        DispatchQueue.main.async { self.report?(event) }
    }

    func stop() {
        let first = lock.withLock {
            if cancelled { return false }
            cancelled = true
            audio?.mute()
            return true
        }
        guard first else { return }
        Self.queue.async {
            self.heartbeat?.cancel()
            // Request diagnostic cleanup before potentially blocking HAL teardown.
            // The output buffer is already muted and cannot be reused.
            let connection = self.connection
            let report = self.report
            CleanupReceipt.request(beginSent: self.beginSent) { receipt in
                let proxy = connection.remoteObjectProxyWithErrorHandler { _ in receipt.finish(nil) }
                guard let helper = proxy as? MicrophoneRequest else { receipt.finish(nil); return }
                helper.end { receipt.finish($0) }
            } completion: { success in
                DispatchQueue.main.async { report?(.cleanup(success)) }
                connection.invalidate()
            }
            if self.started && self.device != nil { _ = self.stream(false) }
            if let device = self.device { IOHIDDeviceClose(device, 0) }
            self.device = nil
            self.clickpadAudio = nil
            self.audio?.stop()
            self.lock.withLock { self.audio = nil }
        }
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
