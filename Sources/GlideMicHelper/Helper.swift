import Darwin
import Foundation
import GlideMicIPC
import Security

extension RemoteSpeech.Stats {
    // Only a fixed diagnosis may cross XPC. Do not expose trace lines or
    // counts of other devices' activity to the client.
    func waitingForAudio(for model: String) -> String {
        if frames > 0 { return "Audio decoding failed" }
        if voiceReports > 0 { return "Unexpected \(model) audio" }
        if startRequests > 0 { return "\(model) sent no audio" }
        if received > 0 { return "No \(model) stream" }
        return "No Bluetooth audio"
    }
}

/// Installed separately, started on demand by launchd. Only the exact
/// packaged Glide client in the foreground login session can use the service.
@main
private final class Helper: NSObject, NSXPCListenerDelegate {
    static func main() {
        guard geteuid() == 0 else { return }
        let arguments = Array(CommandLine.arguments.dropFirst())
        if arguments == [MeterWindow.argument] { MeterWindow.runChild(reloadBluetooth: false) }
        if arguments == [MeterWindow.reloadArgument] { MeterWindow.runChild(reloadBluetooth: true) }
        guard let requirement = MicrophoneIPC.clientRequirement(for: arguments) else { return }
        let listener = NSXPCListener(machServiceName: MicrophoneIPC.service)
        listener.setConnectionCodeSigningRequirement(requirement)
        let delegate = Helper()
        listener.delegate = delegate
        listener.resume()
        withExtendedLifetime((delegate, listener)) { dispatchMain() }
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        let client = MicrophoneClient(uid: connection.effectiveUserIdentifier)
        guard client.authorized else { return false }
        let session = CaptureSession(connection, client: client)
        connection.exportedInterface = NSXPCInterface(with: MicrophoneRequest.self)
        connection.exportedObject = session
        connection.remoteObjectInterface = NSXPCInterface(with: MicrophoneEvents.self)
        connection.interruptionHandler = { session.disconnected() }
        connection.invalidationHandler = { session.disconnected() }
        connection.resume()
        return true
    }
}

/// The XPC callbacks can end a hold while the capture queue is still
/// validating the Apple runtime. Recheck this client before each setup step.
final class MicrophoneClient {
    enum Request { case hold, restart }
    private let uid: uid_t
    private let consoleUser: () -> uid_t?
    private let lock = NSLock()
    private var request: Request?
    private var closed = false
    private var lifetime: DiagnosticsLifetime?

    init(uid: uid_t, consoleUser: @escaping () -> uid_t? = {
        var info = stat()
        return stat("/dev/console", &info) == 0 ? info.st_uid : nil
    }) {
        self.uid = uid
        self.consoleUser = consoleUser
    }

    var authorized: Bool {
        uid != 0 && uid == consoleUser() && lock.withLock { !closed }
    }

    func claim(_ next: Request) -> Bool {
        lock.withLock {
            guard !closed, request == nil else { return false }
            request = next
            return true
        }
    }

    // A fresh connection after an XPC interruption cannot acknowledge
    // cleanup for a hold that started on a previous connection.
    var receivedHold: Bool { lock.withLock { request == .hold } }
    var isClosed: Bool { lock.withLock { closed } }

    // Release and XPC loss must reach the child even while the parent is
    // blocked waiting for the child's startup handshake.
    func beginDiagnostics() -> DiagnosticsLifetime? {
        lock.withLock {
            guard request == .hold, !closed, lifetime == nil else { return nil }
            let window = DiagnosticsLifetime()
            lifetime = window
            return window
        }
    }

    func close() {
        lock.withLock {
            closed = true
            lifetime?.cancel()
            lifetime = nil
        }
    }
}

private final class CaptureSession: NSObject, MicrophoneRequest {
    private static let queue = DispatchQueue(label: "Glide.Mic", qos: .userInitiated, autoreleaseFrequency: .workItem)
    private static weak var active: CaptureSession?
    private static var cleanupFailed = false
    private static var audioRestart = AudioRestart.system
    private let connection: NSXPCConnection
    private let client: MicrophoneClient
    private var receiver: MicrophoneEvents? {
        guard !client.isClosed else { return nil }
        return connection.remoteObjectProxy as? MicrophoneEvents
    }
    private var finished = false
    private let readers = PacketLoggerReaders(queue: CaptureSession.queue)
    private let shutdown = DispatchGroup()
    private var errorReader: DispatchSourceRead?
    private var startup = PacketLoggerStartup()
    private var lease: DispatchSourceTimer?
    private var process: Process?
    private var meterWindow: MeterWindow?
    private var sawOutput = false
    private typealias Parser = RemoteSpeech
    private var parser = Parser()
    private var firstGenerationModel = "A1513"
    private var clickpad: ClickpadHelperStream?
    private var cancelRemoteMonitor: (() -> Void)?

    init(_ connection: NSXPCConnection, client: MicrophoneClient) {
        self.connection = connection
        self.client = client
    }

    func checkAccess(reply: @escaping (Bool) -> Void) {
        reply(client.authorized)
    }

    func restartAudio(reply: @escaping (Bool) -> Void) {
        guard client.claim(.restart) else { reply(false); return }
        // Serialize with capture and its cleanup. Never queue a restart behind
        // a stalled operation and deliver it long after the user confirmed.
        let deadline = DispatchTime.now() + 3
        Self.queue.async {
            defer { self.stop(notifying: true) }
            guard !self.finished, !Self.cleanupFailed else { reply(false); return }
            let result = Self.audioRestart.request(captureActive: Self.active != nil) {
                DispatchTime.now() < deadline && self.client.authorized
            }
            reply(result)
        }
    }

    func begin(meter: Bool, product: Int, reloadBluetooth: Bool) {
        guard client.claim(.hold) else { return }
        Self.queue.async { self.start(meter: meter, product: product, reloadBluetooth: reloadBluetooth) }
    }
    func disconnected() {
        client.close()
        Self.queue.async { self.stop() }
    }
    func end(reply: @escaping (Bool) -> Void) {
        client.close()
        Self.queue.async {
            self.stop(notifying: true)
            // A disconnection or failure may have already started teardown.
            self.shutdown.notify(queue: Self.queue) {
                reply(self.client.receivedHold && !Self.cleanupFailed)
            }
        }
    }
    func renew() {
        Self.queue.async {
            guard !self.finished, self.client.receivedHold else { self.stop(); return }
            guard self.checkClient() else { return }
            if !self.sawOutput {
                self.receiver?.pending(self.startup.message)
            } else if let clickpad = self.clickpad {
                if clickpad.frames == 0 { self.receiver?.pending(clickpad.waitingForAudio) }
            } else if self.parser.stats.frames == 0 {
                self.receiver?.pending(self.parser.stats.waitingForAudio(for: self.firstGenerationModel))
            }
            self.lease?.schedule(deadline: .now() + 1.5)
        }
    }

    private func checkClient() -> Bool {
        guard client.authorized else { fail("Microphone unavailable"); return false }
        return true
    }

    private func start(meter: Bool, product: Int, reloadBluetooth: Bool) {
        guard !finished, checkClient() else { return }
        guard !Self.cleanupFailed else { fail(MeterDiagnostics.Result.cleanupFailed.message); return }
        let clickpadModel = ClickpadMicrophone.modelNumber(for: product)
        guard product == 0x0266 || product == 0x026D || clickpadModel != nil else { fail("Unsupported microphone"); return }
        guard Self.active == nil else { fail("Microphone in use"); return }
        Self.active = self
        if let clickpadModel {
            guard let endpoint = ClickpadMicrophone.find(product: product),
                  let selected = ClickpadHelperStream(address: endpoint.address, product: product, soleRemote: endpoint.soleRemote)
            else { fail("No unique \(clickpadModel) microphone"); return }
            clickpad = selected
            cancelRemoteMonitor = endpoint.monitorSoleRemote(on: Self.queue) { [weak self] in
                self?.clickpad?.requireAddress()
            }
        } else if product == 0x026D {
            guard let remote = SoleRemote.whiteRingRemote() else {
                fail("Connect only one first-generation remote"); return
            }
            firstGenerationModel = "A1962"
            parser = Parser(product: product)
            cancelRemoteMonitor = remote.monitor(on: Self.queue) { [weak self] in
                self?.fail("A1962 microphone source changed")
            }
        }
        let tool = URL(fileURLWithPath: MicrophoneIPC.logger)
        let framework = URL(fileURLWithPath: MicrophoneIPC.decoder, isDirectory: true)
        guard Self.validAppleCode(tool, identifier: "com.apple.packetlogger"),
              Self.validAppleCode(framework, identifier: "com.apple.PacketDecoder") else {
            fail("Reinstall the audio helper"); return
        }
        if MicrophoneIPC.usesLiveDiagnostics(meter: meter) {
            guard checkClient(), let lifetime = client.beginDiagnostics() else { return }
            let window = MeterWindow(lifetime: lifetime, reloadBluetooth: reloadBluetooth)
            meterWindow = window
            if window.readerLifetime != nil {
                // Stop the reader ahead of the child's independent hard deadline.
                Self.queue.asyncAfter(deadline: .now() + .seconds(MeterWindow.limitSeconds - 1)) { [weak self] in
                    self?.fail(MeterDiagnostics.Result.expired.message)
                }
            }
            if let error = window.start(onEnd: { [weak self] message in
                Self.queue.async { [weak self] in self?.fail(message) }
            }) {
                fail(error); return
            }
        }

        guard checkClient() else { return }
        let task = Process()
        task.executableURL = tool
        task.arguments = PacketLoggerTerminal.arguments
        let errors = Pipe()
        let errorFile = errors.fileHandleForReading
        let errorFD = errorFile.fileDescriptor
        guard fcntl(errorFD, F_SETFL, O_NONBLOCK) == 0 else { fail("PacketLogger failed to start"); return }
        task.standardError = errors
        task.terminationHandler = { [weak self] _ in
            Self.queue.async { [weak self] in self?.fail("PacketLogger stopped") }
        }
        let descriptor: Int32
        do { descriptor = try PacketLoggerTerminal.start(task, stopBeforeCleanup: meterWindow?.readerLifetime) }
        catch { fail("PacketLogger failed to start"); return }
        process = task
        guard checkClient() else { close(descriptor); return }
        errorReader = readers.add(errorFD, onClose: { try? errorFile.close() }) { [weak self] in
            self?.readStartup(errorFD)
        }
        readers.add(descriptor, onClose: { close(descriptor) }) { [weak self] in
            self?.readBlock(descriptor)
        }

        let timer = DispatchSource.makeTimerSource(queue: Self.queue)
        timer.setEventHandler { [weak self] in self?.fail("Microphone timed out") }
        lease = timer
        timer.schedule(deadline: .now() + 1.5)
        timer.resume()
        receiver?.prepared()
    }

    private func readStartup(_ fd: Int32) {
        guard !finished else { return }
        var bytes = [UInt8](repeating: 0, count: 1024)
        let n = read(fd, &bytes, bytes.count)
        if n < 0 && (errno == EAGAIN || errno == EINTR) { return }
        guard n > 0 else { errorReader?.cancel(); return }
        if !sawOutput { startup.consume(bytes.prefix(n)) }
    }

    private func readBlock(_ fd: Int32) {
        guard !finished, checkClient() else { return }
        var bytes = [UInt8](repeating: 0, count: 8192)
        let n = read(fd, &bytes, bytes.count)
        if n < 0 && (errno == EAGAIN || errno == EINTR) { return }
        guard n > 0 else { fail("PacketLogger stopped"); return }
        if !sawOutput { startup = PacketLoggerStartup(); sawOutput = true }
        if clickpad != nil {
            let target = receiver
            clickpad?.consume(Data(bytes.prefix(n))) { target?.speech($0.opus) }
            return
        }
        var released = false
        parser.consume(Data(bytes.prefix(n))) { event in
            guard !released else { return }
            switch event {
            case .speech(let packet): receiver?.speech(packet)
            case .released: released = true
            }
        }
        if released { receiver?.released(); stop(notifying: true) }
    }

    private func fail(_ reason: String) {
        guard !finished else { return }
        receiver?.failed(reason)
        stop(notifying: true)
    }

    private func stop(notifying: Bool = false) {
        guard !finished else { return }
        finished = true
        shutdown.enter()
        client.close()
        lease?.cancel()
        startup = PacketLoggerStartup()
        parser = Parser()
        cancelRemoteMonitor?()
        cancelRemoteMonitor = nil
        clickpad = nil
        if let process, process.isRunning { process.terminate() }
        // Closing the PTY lets PacketLogger finish exiting even with unread
        // output. Keep this session active until the child confirms cleanup.
        readers.close { [self] in
            if meterWindow?.stop() == false { Self.cleanupFailed = true }
            meterWindow = nil
            process = nil
            if Self.active === self { Self.active = nil }
            shutdown.leave()
            if notifying {
                Self.queue.asyncAfter(deadline: .now() + 0.5) { self.connection.invalidate() }
            } else { connection.invalidate() }
        }
    }

    private static func validAppleCode(_ url: URL, identifier: String) -> Bool {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_uid == 0,
              info.st_mode & S_IFMT == (url.hasDirectoryPath ? S_IFDIR : S_IFREG),
              info.st_mode & 0o022 == 0 else { return false }
        var code: SecStaticCode?
        var requirement: SecRequirement?
        let apple = "identifier \"\(identifier)\" and anchor apple"
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(apple as CFString, [], &requirement) == errSecSuccess,
              let requirement else { return false }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate)
        return SecStaticCodeCheckValidity(code, flags.union(.noNetworkAccess), requirement) == errSecSuccess
    }
}
