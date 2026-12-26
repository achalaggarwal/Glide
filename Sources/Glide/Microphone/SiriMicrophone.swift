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

enum MicrophoneDestination { case meter, virtualInput }

enum MicrophoneEvent: Equatable {
    case requested, pending(String), live, level(Double), released, failed(String)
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
    enum Status: Equatable { case idle, starting, live, failed(String) }
    @Published private(set) var status = Status.idle
    @Published private(set) var level: Double = 0
    @Published private(set) var testFrames = 0
    @Published private(set) var presses = 0
    @Published private(set) var requested = false
    @Published private(set) var reloadArmed = false
    @Published private var pendingCleanup: UUID?
    private var deferredInput: RemoteIdentity?
    var cleanupPending: Bool { pendingCleanup != nil }
    @Published private(set) var cleanupFailed = false
    @Published private(set) var reloadOnHold = false
    // This Mac only. Never inherit consent from the A1513 experiment or a
    // portable settings file, and never infer it from a one-off meter test.
    private static let reloadKey = "a3592ReloadOnVirtualInput"
    private let preferences: UserDefaults?
    @Published private(set) var levels: [Double] = []
    static let waveformLength = 96

    func resetMeter() {
        reloadArmed = false
        presses = 0
        testFrames = 0
        requested = false
        levels = []
    }
    private var selected: RemoteIdentity?

    func remoteChanged(_ device: RemoteIdentity?) {
        if selected != device { reloadArmed = false; stop() }
        selected = device
    }

    /// Only a freshly confirmed meter can authorize one service reload cycle.
    /// This is never stored in app defaults or exported with a mapping.
    func armReloadTest() {
        guard current == nil, selected != nil, !cleanupPending, !cleanupFailed else { return }
        reloadArmed = true
    }

    func setReloadOnHold(_ enabled: Bool) {
        if enabled {
            guard selected?.product == RemoteModel.a3592.rawValue, current == nil,
                  !cleanupFailed, !cleanupPending else { return }
            preferences?.set("confirmed", forKey: Self.reloadKey)
        } else {
            deferredInput = nil
            preferences?.removeObject(forKey: Self.reloadKey)
        }
        reloadOnHold = enabled
    }

    private static let log = Logger(subsystem: "local.glide.remote", category: "Microphone")
    var onStreamLost: () -> Void = {}
    var onRelease: () -> Void = {}
    var onCleanupFailure: () -> Void = {}
    private let makeHold: () -> MicrophoneHold
    private let makeClickpad: (RemoteIdentity) -> MicrophoneHold
    private var current: MicrophoneHold?
    private var currentDestination: MicrophoneDestination?
    private var pendingMeterReason: String?
    private var levelExpiry: DispatchSourceTimer?

    convenience init() { self.init(preferences: .standard) { RemoteVoiceHold() } }

    init(preferences: UserDefaults? = nil,
         makeClickpad: @escaping (RemoteIdentity) -> MicrophoneHold = { RemoteVoiceHold(clickpad: $0) },
         makeHold: @escaping () -> MicrophoneHold) {
        self.preferences = preferences
        self.makeClickpad = makeClickpad
        self.makeHold = makeHold
        reloadOnHold = preferences?.string(forKey: Self.reloadKey) == "confirmed"
    }

    func edge(down: Bool, destination: MicrophoneDestination?, product: Int?) {
        // HID only sends transitions. An up, even with no active capture,
        // must cancel a down that arrived during the previous cleanup.
        deferredInput = nil
        guard down, let destination, let product else {
            if current != nil {
                if down { stop() } else { finishPress() }
            }
            return
        }
        guard current == nil else { return }
        let reload = selected?.product == product && (destination == .meter
            ? reloadArmed : product == RemoteModel.a3592.rawValue && reloadOnHold)
        reloadArmed = false
        guard !cleanupFailed else { status = .failed("Check Bluetooth diagnostic settings"); return }
        if cleanupPending {
            if destination == .virtualInput && reload { deferredInput = selected }
            return
        }
        let clickpad = product == RemoteModel.a3592.rawValue
        let hold: MicrophoneHold
        if clickpad {
            guard let selected, selected.product == product else { return }
            hold = makeClickpad(selected)
        } else if product == RemoteMode.voiceModel.rawValue {
            hold = makeHold()
        } else { return }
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
                    if let device = self.deferredInput, self.selected == device, self.reloadOnHold {
                        self.edge(down: true, destination: .virtualInput, product: device.product)
                    }
                    return
                }
                guard !self.cleanupFailed else { return }
                self.cleanupFailed = true
                self.reloadArmed = false
                self.setReloadOnHold(false)
                let release = self.selected?.product == RemoteModel.a1513.rawValue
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
            case .level(let value):
                guard destination.showsLevel else { return }
                self.testFrames += 1
                if self.levels.count == Self.waveformLength { self.levels.removeFirst() }
                self.levels.append(value)
                if self.status != .live { self.status = .live }
                if self.level != value { self.level = value }
                self.levelExpiry?.schedule(deadline: .now() + 0.15)
            case .failed(let message):
                // Before the A1513 accepts a stream request its normal HID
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

    /// Both HID button-up and an in-band release finish the same press.
    /// A tap cancelled before the stream request is not a failed capture.
    private func finishPress() {
        let emptyMeter = currentDestination == .meter && requested && testFrames == 0
        let reason = pendingMeterReason ?? "No audio received"
        stop()
        if emptyMeter { status = .failed(reason) }
    }

    func stop() {
        deferredInput = nil
        let hold = current
        current = nil
        hold?.stop()
        if currentDestination == .meter {
            Self.log.info("Meter stopped with \(self.testFrames, privacy: .public) decoded frames")
        }
        if currentDestination == .virtualInput {
            Self.log.info("Virtual microphone muted after \(self.testFrames, privacy: .public) decoded frames")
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
    private var meter = VoiceLevel()

    init?(_ destination: MicrophoneDestination, remote: RemoteModel = .a1513,
          makeOutput: () -> GlideAudioOutput? = { GlideAudioOutput() }) {
        switch remote {
        case .a1513:
            guard let decoder = SpeexDecoder() else { return nil }
            decode = decoder.decode
        case .a3592:
            guard let decoder = RemoteOpusDecoder() else { return nil }
            decode = { packet in
                guard ClickpadVoicePacket.opusLength.contains(packet.count), packet.first == 0xB8 else { return nil }
                return decoder.decode(packet)
            }
        default: return nil
        }
        switch destination {
        case .meter: output = nil
        case .virtualInput:
            guard let device = makeOutput() else { return nil }
            output = device
        }
    }

    func process(_ frame: Data) -> MicrophoneEvent? {
        guard let samples = decode(frame) else { return nil }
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
    private let clickpad: RemoteIdentity?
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

    init(clickpad: RemoteIdentity? = nil) {
        self.clickpad = clickpad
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
            if let clickpad = self.clickpad {
                guard let id = clickpad.identifier, let endpoint = ClickpadMicrophone.find(),
                      endpoint.identifier == id else {
                    self.finish(.failed("No matching A3592 microphone")); return
                }
                self.clickpadAudio = endpoint.device
            } else {
                guard let device = Self.voiceDevice() else {
                    self.finish(.failed("No A1513 control interface")); return
                }
                let result = IOHIDDeviceOpen(device, 0)
                guard result == kIOReturnSuccess else {
                    self.finish(.failed(String(format: "Mic access error %08x", result))); return
                }
                self.device = device
            }
            let model: RemoteModel = self.clickpad == nil ? .a1513 : .a3592
            guard self.active, let audio = RemoteVoiceStream(destination, remote: model) else {
                self.finish(.failed(destination == .meter ? "Decoder unavailable" : "Glide Microphone unavailable"))
                return
            }
            self.lock.withLock { self.audio = audio }
            guard self.active else { return }
            self.isMeter = destination == .meter
            guard let client = self.client else { self.finish(.failed("Audio helper unavailable")); return }
            let reload = reloadBluetooth && (self.isMeter || self.clickpad != nil)
            guard self.active else { return }
            self.beginSent = true
            client.begin(meter: self.isMeter, clickpad: self.clickpad != nil, reloadBluetooth: reload)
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
        else if now - lastFrame > (live ? 1 : (clickpad == nil ? 3 : 10)) {
            finish(.failed(live ? "Remote stream stopped" : waiting))
        }
        else { client?.renew() }
    }

    func prepared() {
        Self.queue.async {
            guard self.active, !self.started else { return }
            if let microphone = self.clickpadAudio {
                // The gen-3 input-enable command is experimental on A3592.
                // Only address the matching microphone, never management,
                // radio, IR, buttons or the digitizer.
                self.inputRequestDeclined = !self.enableClickpadInput(microphone)
            } else {
                let result = self.stream(true)
                guard result == kIOReturnSuccess else {
                    self.finish(.failed(String(format: "Mic request failed %08x", result))); return
                }
            }
            guard self.active else { return }
            self.started = true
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
            } else {
                self.updateWaiting(self.inputRequestDeclined && reason == "No A3592 audio"
                    ? "Mic input request declined" : reason)
            }
        }
    }

    // Preserve the last observation for early release without presenting
    // a failure while PacketLogger is still starting.
    private func updateWaiting(_ message: String) {
        guard waiting != message else { return }
        waiting = message
        if isMeter && clickpad != nil {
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
            self.audio?.stop()
            self.lock.withLock { self.audio = nil }
            if self.started && self.clickpad == nil { _ = self.stream(false) }
            if let device = self.device { IOHIDDeviceClose(device, 0) }
            self.device = nil
            self.clickpadAudio = nil
        }
    }

    private func enableClickpadInput(_ microphone: IOHIDDevice) -> Bool {
        guard let elements = IOHIDDeviceCopyMatchingElements(microphone, nil, 0) as? [IOHIDElement],
              elements.contains(where: {
                  IOHIDElementGetType($0) == kIOHIDElementTypeFeature &&
                  IOHIDElementGetReportID($0) == 0xFF &&
                  IOHIDElementGetReportSize($0) == UInt32(ClickpadVoicePacket.maxPayload * 8) && IOHIDElementGetReportCount($0) == 1
              }), IOHIDDeviceOpen(microphone, 0) == kIOReturnSuccess else { return false }
        defer { IOHIDDeviceClose(microphone, 0) }
        guard active else { return false }
        var enable: UInt8 = 0xAF
        return IOHIDDeviceSetReport(microphone, kIOHIDReportTypeFeature, 0xFF, &enable, 1) == kIOReturnSuccess
    }

    private static func voiceDevice() -> IOHIDDevice? {
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOHIDManagerOptions.independentDevices.rawValue)
        let matches = RemoteReport.vendors.map {
            [kIOHIDVendorIDKey: $0, kIOHIDProductIDKey: 0x0266,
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
