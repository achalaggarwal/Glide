import Darwin
import Foundation
import GlideMicIPC
import OSLog

/// An opt-in microphone hold owns just one key. Refuse a Mac that is already
/// configured for diagnostics. Never replace another writer's settings.
struct MeterDiagnostics {
    enum Result: UInt8 {
        case ready, busy, unavailable, cleanupFailed, expired, reloadUnavailable
        case serviceMissing, unsafeState, unverifiedService, unsupported, recentStart

        var message: String {
            switch self {
            case .busy: return "Bluetooth diagnostics in use"
            case .cleanupFailed: return "Check Bluetooth diagnostic settings"
            case .expired: return "One-minute hold limit reached"
            case .reloadUnavailable: return "Bluetooth reload unavailable"
            case .serviceMissing: return "Bluetooth service not identified"
            case .unsafeState: return "Bluetooth service not ready"
            case .recentStart: return "Bluetooth started less than 30s ago"
            case .unverifiedService: return "Bluetooth identity unverified"
            case .unsupported: return "Guarded reload unsupported"
            default: return "Bluetooth diagnostics unavailable"
            }
        }
    }

    static let key = "HCITraces"
    static let live: [String: Bool] = [
        "StackDebugEnabled": true, "HCILiveTraces": true, "HCIFileTraces": false
    ]
    let read: () -> [String: Any]?
    let write: ([String: Bool]?) -> Bool

    func run(pin: (() throws -> BluetoothReload?)? = nil, mayActivate: () -> Bool = { true },
             whileHeld: () -> Result) -> Result {
        guard let initial = read() else { return .unavailable }
        guard initial.isEmpty else { return .busy }
        let target: BluetoothReload?
        do { target = try pin?() }
        catch BluetoothReload.Refusal.service { return .serviceMissing }
        catch BluetoothReload.Refusal.state { return .unsafeState }
        catch BluetoothReload.Refusal.recentStart { return .recentStart }
        catch BluetoothReload.Refusal.identity { return .unverifiedService }
        catch BluetoothReload.Refusal.unsupported { return .unsupported }
        catch { return .reloadUnavailable }
        if pin != nil && target == nil { return .reloadUnavailable }
        // Signature and process checks can take time. A different writer
        // may have claimed the diagnostics preference in the meantime.
        if target != nil {
            guard let current = read() else { return .unavailable }
            guard current.isEmpty else { return .busy }
        }

        // The client can release or disconnect while the service is verified.
        guard mayActivate() else { return .unavailable }
        // Even a failed synchronization may have written the preference.
        let applied = write(Self.live)
        let readback = read()
        var result = Result.unavailable
        var refreshOnExit = false
        if applied, let state = readback, state.count == 1, ownsSetting(in: state), mayActivate() {
            if let target {
                refreshOnExit = target.reload()
                result = refreshOnExit ? whileHeld() : .reloadUnavailable
            } else {
                result = whileHeld()
            }
        }
        guard let state = read() else { return .cleanupFailed }
        if state[Self.key] != nil {
            // If our value was already absent or replaced on readback, a
            // matching key that appears later may belong to another writer.
            if let readback, !ownsSetting(in: readback) { return .cleanupFailed }
            guard ownsSetting(in: state), write(nil) else { return .cleanupFailed }
        }
        guard let final = read(), final[Self.key] == nil else { return .cleanupFailed }
        if refreshOnExit && (!final.isEmpty || target?.reload() != true) { return .cleanupFailed }
        return result
    }

    private func ownsSetting(in state: [String: Any]) -> Bool {
        guard let values = state[Self.key] as? [String: NSNumber],
              values.count == Self.live.count else { return false }
        return values.allSatisfy {
            CFGetTypeID($0.value) == CFBooleanGetTypeID() && Self.live[$0.key] == $0.value.boolValue
        }
    }

    static let system: MeterDiagnostics = {
        let domain = "com.apple.MobileBluetooth.debug" as CFString
        let user = kCFPreferencesAnyUser
        let host = kCFPreferencesAnyHost
        return MeterDiagnostics(read: {
            var info = stat()
            if lstat("/Library/Preferences/com.apple.MobileBluetooth.debug.plist", &info) == 0 {
                guard info.st_uid == 0, info.st_mode & S_IFMT == S_IFREG,
                      info.st_nlink == 1, info.st_mode & 0o022 == 0 else { return nil }
            } else if errno != ENOENT { return nil }
            guard CFPreferencesSynchronize(domain, user, host) else { return nil }
            return CFPreferencesCopyMultiple(nil, domain, user, host) as? [String: Any]
        }, write: { value in
            // The optional refresh is separate and requires verified readback.
            CFPreferencesSetValue(key as CFString, value as CFDictionary?, domain, user, host)
            return CFPreferencesSynchronize(domain, user, host)
        })
    }()
}

/// Closing the pipe lets the child remove its preference and reload Bluetooth.
/// During setup we must close immediately. Once a guarded reload has a reader,
/// let that reader detach first. Never depend on the capture queue for expiry.
final class DiagnosticsLifetime {
    let pipe = Pipe()
    private enum State { case setup, reading, stopping, closed, timedOut }
    private let lock = NSLock()
    private var state = State.setup
    private let grace: DispatchTimeInterval

    init(grace: DispatchTimeInterval = .milliseconds(300)) { self.grace = grace }

    var closedCleanly: Bool { lock.withLock { state == .closed } }

    func beginReading() -> Bool {
        lock.withLock {
            guard state == .setup else { return false }
            state = .reading
            return true
        }
    }

    func cancel() {
        lock.withLock {
            switch state {
            case .setup: closePipe()
            case .reading:
                state = .stopping
                DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + grace) {
                    self.lock.withLock {
                        guard self.state == .stopping else { return }
                        self.closePipe(timedOut: true)
                    }
                }
            case .stopping, .closed, .timedOut: break
            }
        }
    }

    func readerExited() {
        lock.withLock {
            if state == .reading || state == .stopping { closePipe() }
        }
    }

    private func closePipe(timedOut: Bool = false) {
        state = timedOut ? .timedOut : .closed
        try? pipe.fileHandleForWriting.close()
    }
}

/// The child owns setup AND cleanup. Its private pipe closes on normal stop,
/// XPC loss or parent exit. Even if the parent hangs it has its own deadline.
/// No packet data, user-supplied arguments or paths cross these pipes.
final class MeterWindow {
    static let limitSeconds = 59
    static let argument = "--meter-window"
    static let reloadArgument = "--meter-window-reload"
    private let task = Process()
    private let lifetime: DiagnosticsLifetime
    private let reloadBluetooth: Bool
    private let status = Pipe()
    private var running = false

    init(lifetime: DiagnosticsLifetime, reloadBluetooth: Bool) {
        self.lifetime = lifetime
        self.reloadBluetooth = reloadBluetooth
    }

    // Whichever remote requested the reload, detach PacketLogger before the
    // diagnostics child switches off tracing on the same Bluetooth service.
    var readerLifetime: DiagnosticsLifetime? { reloadBluetooth ? lifetime : nil }

    func start(onEnd: @escaping (String) -> Void) -> String? {
        task.executableURL = URL(fileURLWithPath: MicrophoneIPC.directory + "/GlideMicHelper")
        task.arguments = [reloadBluetooth ? Self.reloadArgument : Self.argument]
        task.environment = ["PATH": "/usr/bin:/bin", "LC_ALL": "C"]
        task.currentDirectoryURL = URL(fileURLWithPath: "/")
        task.standardInput = lifetime.pipe
        task.standardOutput = status
        task.standardError = FileHandle.nullDevice
        task.terminationHandler = { process in
            let result = MeterDiagnostics.Result(rawValue: UInt8(clamping: process.terminationStatus))
            if result != .ready || process.terminationReason != .exit {
                onEnd((result ?? .unavailable).message)
            }
        }
        do { try task.run() } catch { return MeterDiagnostics.Result.unavailable.message }
        running = true
        var descriptor = pollfd(fd: status.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
        var byte: UInt8 = 0
        guard poll(&descriptor, 1, 1500) > 0, read(descriptor.fd, &byte, 1) == 1,
              let result = MeterDiagnostics.Result(rawValue: byte) else {
            return MeterDiagnostics.Result.unavailable.message
        }
        return result == .ready ? nil : result.message
    }

    @discardableResult
    func stop() -> Bool {
        guard running else { return true }
        running = false
        lifetime.cancel()
        // Serialize cleanup before accepting another Siri press.
        task.waitUntilExit()
        if !lifetime.closedCleanly {
            Logger(subsystem: MicrophoneIPC.service, category: "Meter").error("PacketLogger exit timed out before Bluetooth cleanup")
            return false
        }
        if task.terminationReason != .exit ||
            MeterDiagnostics.Result(rawValue: UInt8(clamping: task.terminationStatus)) == nil ||
            task.terminationStatus == Int32(MeterDiagnostics.Result.cleanupFailed.rawValue) {
            Logger(subsystem: MicrophoneIPC.service, category: "Meter").error("Bluetooth diagnostic cleanup failed")
            return false
        }
        return true
    }

    deinit { stop() }

    static func runChild(reloadBluetooth: Bool) -> Never {
        // A fixed, root-only child of this helper. Do not run interactively.
        var info = stat()
        // If the parent dies while we announce readiness, write must return
        // an error so the child can still remove the temporary preference.
        guard getppid() > 1, fstat(STDIN_FILENO, &info) == 0, info.st_mode & S_IFMT == S_IFIFO,
              fstat(STDOUT_FILENO, &info) == 0, info.st_mode & S_IFMT == S_IFIFO,
              fcntl(STDOUT_FILENO, F_SETNOSIGPIPE, 1) == 0 else {
            exit(Int32(MeterDiagnostics.Result.unavailable.rawValue))
        }
        let deadline = DispatchTime.now() + .seconds(limitSeconds)
        var announced = false
        let result = MeterDiagnostics.system.run(pin: reloadBluetooth ? BluetoothReload.pin : nil, mayActivate: {
            mayActivate(descriptor: STDIN_FILENO, deadline: deadline)
        }) {
            var byte = MeterDiagnostics.Result.ready.rawValue
            announced = true
            guard write(STDOUT_FILENO, &byte, 1) == 1 else { return .unavailable }
            return waitForEnd(descriptor: STDIN_FILENO, deadline: deadline)
        }
        if !announced {
            var byte = result.rawValue
            _ = write(STDOUT_FILENO, &byte, 1)
        }
        exit(Int32(result.rawValue))
    }

    static func mayActivate(descriptor: Int32, deadline: DispatchTime) -> Bool {
        var input = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
        return deadline > .now() && poll(&input, 1, 0) == 0
    }

    static func waitForEnd(descriptor: Int32, deadline: DispatchTime) -> MeterDiagnostics.Result {
        var input = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
        let now = DispatchTime.now()
        guard deadline > now else { return .expired }
        let ms = (deadline.uptimeNanoseconds - now.uptimeNanoseconds) / 1_000_000
        switch poll(&input, 1, Int32(clamping: ms)) {
        case 0: return .expired
        case 1 where input.revents & Int16(POLLHUP) != 0: return .ready
        default: return .unavailable
        }
    }
}
