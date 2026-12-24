import Combine
import Foundation
import GlideCore
import GlideMicIPC
import IOKit.hid
import OSLog

protocol MicrophoneHold: AnyObject {
    func start(_ destination: MicrophoneDestination, event: @escaping (MicrophoneEvent) -> Void)
    func stop()
}

enum MicrophoneDestination { case meter, virtualInput }

enum MicrophoneEvent: Equatable {
    case requested, pending(String), live, level(Double), released, failed(String), cleanupFailed
}

/// Called on the main run loop. A new hold owns its own decoder, transport,
/// output and cancellation. A late callback can never re-arm a subsequent press.
final class SiriMicrophone: ObservableObject {
    enum Status: Equatable { case idle, starting, live, failed(String) }
    @Published private(set) var status = Status.idle
    @Published private(set) var level: Double = 0
    @Published private(set) var testFrames = 0
    @Published private(set) var presses = 0
    @Published private(set) var requested = false
    @Published private(set) var levels: [Double] = []
    static let waveformLength = 96

    func resetMeter() {
        presses = 0
        testFrames = 0
        requested = false
        levels = []
    }
    private static let log = Logger(subsystem: "local.glide.remote", category: "A1513")
    var onStreamLost: () -> Void = {}
    var onRelease: () -> Void = {}
    var onCleanupFailure: () -> Void = {}
    private var cleanupFailed = false
    private let makeHold: () -> MicrophoneHold
    private var current: MicrophoneHold?
    private var currentDestination: MicrophoneDestination?
    private var meterDiagnosis: String?
    private var levelExpiry: DispatchSourceTimer?

    convenience init() { self.init { RemoteVoiceHold() } }

    init(makeHold: @escaping () -> MicrophoneHold) {
        self.makeHold = makeHold
    }

    func edge(down: Bool, destination: MicrophoneDestination?, product: Int?) {
        guard down, let destination, product == RemoteMode.voiceModel.rawValue else {
            if current != nil {
                if down { stop() } else { finishPress() }
            }
            return
        }
        guard current == nil else { return }
        guard !cleanupFailed else { status = .failed("Check Bluetooth diagnostic settings"); return }
        let hold = makeHold()
        current = hold
        currentDestination = destination
        testFrames = 0
        requested = false
        status = .starting
        if destination == .meter {
            presses += 1
            levels = []
            Self.log.info("Started A1513 meter test")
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
        hold.start(destination) { [weak self, weak hold] event in
            guard let self else { return }
            // Cleanup completes after a button-up. A failure is global to
            // the current app session, even if the next hold already began.
            if event == .cleanupFailed && !self.cleanupFailed {
                self.cleanupFailed = true
                let lostRelease = self.currentDestination == .virtualInput && self.requested
                self.stop()
                self.status = .failed("Check Bluetooth diagnostic settings")
                if lostRelease { self.onStreamLost() }
                self.onCleanupFailure()
                return
            }
            guard let hold, self.current === hold else { return }
            switch event {
            case .cleanupFailed: break
            case .requested:
                self.requested = true
            case .pending(let reason):
                if destination == .meter && self.requested && self.testFrames == 0 {
                    self.meterDiagnosis = reason
                }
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
                let lostRelease = destination == .virtualInput && self.requested
                self.stop()
                self.status = .failed(message)
                Self.log.error("Remote capture failed: \(message, privacy: .public)")
                if lostRelease { self.onStreamLost() }
            case .released:
                self.finishPress()
                self.onRelease()
            }
        }
    }

    /// Both HID button-up and an in-band release finish the same press.
    /// A tap cancelled before the stream request is not a failed capture.
    private func finishPress() {
        // Release can beat the three-second timeout. Keep the last diagnosis
        // for this press without delaying mute or surfacing a transient error.
        let emptyMeter = currentDestination == .meter && requested && testFrames == 0
        let diagnosis = meterDiagnosis ?? "No audio received"
        stop()
        if emptyMeter { status = .failed(diagnosis) }
    }

    func stop() {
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
        meterDiagnosis = nil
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

    init?(_ destination: MicrophoneDestination, makeOutput: () -> GlideAudioOutput? = { GlideAudioOutput() }) {
        guard let decoder = SpeexDecoder() else { return nil }
        decode = decoder.decode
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

/// Keep device discovery, HAL setup, the HID feature write and Speex off the
/// button/trackpad run loop. Serialize teardown before any subsequent start.
private final class RemoteVoiceHold: NSObject, MicrophoneHold, MicrophoneEvents {
    private static let queue = DispatchQueue(label: "Glide.Speech", qos: .userInitiated)
    private let connection = NSXPCConnection(machServiceName: MicrophoneIPC.service, options: .privileged)
    private let lock = NSLock()
    private var cancelled = false
    private var active: Bool { lock.withLock { !cancelled } }
    private var heartbeat: DispatchSourceTimer?
    private var report: ((MicrophoneEvent) -> Void)?
    private var device: IOHIDDevice?
    private var audio: RemoteVoiceStream?
    private var started = false
    private var isMeter = false
    private var live = false
    private var waiting = "Audio helper timed out"
    private var lastFrame: TimeInterval = 0
    private let began = ProcessInfo.processInfo.systemUptime
    private var client: MicrophoneRequest? { connection.remoteObjectProxy as? MicrophoneRequest }

    func start(_ destination: MicrophoneDestination, event: @escaping (MicrophoneEvent) -> Void) {
        report = event
        connection.remoteObjectInterface = NSXPCInterface(with: MicrophoneRequest.self)
        connection.exportedInterface = NSXPCInterface(with: MicrophoneEvents.self)
        connection.exportedObject = self
        connection.interruptionHandler = { [weak self] in self?.failed("Microphone helper interrupted") }
        connection.invalidationHandler = { [weak self] in self?.failed("Reinstall the audio helper") }
        connection.resume()
        Self.queue.async { [self] in
            guard self.active else { return }
            guard let device = Self.voiceDevice() else {
                self.finish(.failed("No A1513 control interface")); return
            }
            let result = IOHIDDeviceOpen(device, 0)
            guard result == kIOReturnSuccess else {
                self.finish(.failed(String(format: "Mic access error %08x", result))); return
            }
            self.device = device
            guard self.active, let audio = RemoteVoiceStream(destination) else {
                self.finish(.failed(destination == .meter ? "Decoder unavailable" : "Glide Microphone unavailable"))
                return
            }
            self.lock.withLock { self.audio = audio }
            guard self.active else { return }
            self.isMeter = destination == .meter
            self.client?.begin(meter: self.isMeter, reloadBluetooth: BluetoothReloadConsent.enabled)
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
        else if now - lastFrame > (live ? 1 : 3) { finish(.failed(live ? "Remote stream stopped" : waiting)) }
        else { client?.renew() }
    }

    func prepared() {
        Self.queue.async {
            guard self.active, !self.started else { return }
            let result = self.stream(true)
            guard result == kIOReturnSuccess else {
                self.finish(.failed(String(format: "Mic request failed %08x", result))); return
            }
            self.started = true
            self.waiting = "No Bluetooth audio"
            self.lastFrame = ProcessInfo.processInfo.systemUptime
            DispatchQueue.main.async { self.report?(.requested) }
        }
    }

    func pending(_ reason: String) {
        Self.queue.async {
            guard self.active, self.started, !self.live else { return }
            self.updateDiagnosis(reason)
        }
    }

    private func updateDiagnosis(_ reason: String) {
        waiting = reason
        if isMeter && !live {
            DispatchQueue.main.async { [weak self] in self?.report?(.pending(reason)) }
        }
    }

    func speech(_ frame: Data) {
        Self.queue.async { [self] in
            guard self.active, self.started else { return }
            guard let event = self.audio?.process(frame) else {
                self.updateDiagnosis("Audio decoding failed")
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
            self.audio?.stop()
            self.lock.withLock { self.audio = nil }
            let connection = self.connection
            let report = self.report
            let proxy = connection.remoteObjectProxyWithErrorHandler { _ in connection.invalidate() }
            if let helper = proxy as? MicrophoneRequest {
                helper.end { cleaned in
                    if !cleaned { DispatchQueue.main.async { report?(.cleanupFailed) } }
                    connection.invalidate()
                }
                Self.queue.asyncAfter(deadline: .now() + 2) { connection.invalidate() }
            } else { connection.invalidate() }
            if self.started { _ = self.stream(false) }
            if let device = self.device { IOHIDDeviceClose(device, 0) }
            self.device = nil
        }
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
