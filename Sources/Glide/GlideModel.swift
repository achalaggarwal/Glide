import AppKit
import GlideCore

final class RemoteActivity: ObservableObject {
    @Published var held: Set<Control> = []
    @Published var contact: CGPoint?
}

/// All mutable input state lives on the main run loop. No preference reads,
/// process launches or frontmost-app lookups are needed to translate a frame.
final class GlideModel: ObservableObject {
    @Published var config = Configuration() {
        didSet {
            if oldValue.pad != config.pad { touch.cancelStroke() }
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
    var hasClickpad: Bool { (remoteModel?.generation ?? previewGeneration).hasClickpad }
    @Published private(set) var battery: RemoteBattery?
    @Published private(set) var trusted = false
    @Published private(set) var touchReady = false
    @Published private(set) var hidError: IOReturn?
    @Published var issue: String?
    @Published var paused = false { didSet { restart() } }
    @Published var testing = false {
        didSet {
            guard testing != oldValue else { return }
            if trusted || paused { cancel() } else { restart() }
        }
    }
    @Published var lastInput: Control?
    var editing = false { didSet { cancel() } }
    var windowVisible = false {
        didSet {
            if !windowVisible {
                if testing { testing = false }
                activity.contact = nil
                activity.held = []
            }
        }
    }
    let activity = RemoteActivity()
    private var suspended = false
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
    private var capturing: Bool { !paused && (trusted || testing) }
    private var canSend: Bool { !paused && !editing && !testing && !suspended && trusted }

    var status: String {
        if paused { return "Paused" }
        if hidError == kIOReturnExclusiveAccess { return "Remote in use" }
        if hidError == kIOReturnNotPermitted || hidError == kIOReturnNotPrivileged { return "Input access needed" }
        if hidError != nil { return "Retrying…" }
        return remoteModel?.name ?? (seenRemote ? "Waiting for remote" : "Disconnected")
    }

    init(settingsURL: URL? = nil) {
        self.settingsURL = settingsURL ?? URL.applicationSupportDirectory
            .appending(path: "Glide/settings.json")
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
        trusted = AXIsProcessTrusted()
        frontApp = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
        reader.onConnection = { [weak self] id, error in
            guard let self else { return }
            self.cancel()
            self.stopTouch()
            self.product = id
            if let model = self.remoteModel { self.previewGeneration = model.generation }
            self.observeBattery(self.reader.selectedRemote)
            if id != nil { self.seenRemote = true }
            self.hidError = error
            if let id, self.capturing, error == nil { self.startTouch(product: id) }
        }
        reader.onEdge = { [weak self] control, down in self?.edge(control, down: down) }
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

    func suspend() {
        suspended = true
        stop()
    }

    func resume() {
        suspended = false
        restart()
    }

    func restart() {
        guard !suspended else { return }
        stop()
        reader.start(capture: capturing)
    }

    func stop() {
        cancel()
        observeBattery(nil)
        stopTouch()
        reader.stop()
        product = nil
        hidError = nil
    }

    private func startTouch(product: Int, attempt: Int = 0) {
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
        deadline?.cancel()
        deadline = nil
        _ = buttons.cancel()
        output.releaseAll()
        touch = TouchEngine()
        activity.held = []
        activity.contact = nil
        lastInput = nil
    }

    private func edge(_ input: Control, down: Bool) {
        let time = now
        if input == .click || input.isRing {
            touch.click(down, at: time, input: input)
        }
        if canSend {
            let changes = down
                ? buttons.down(input, config.assignment(input, app: frontApp), at: time, holdSeconds: config.holdSeconds)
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
