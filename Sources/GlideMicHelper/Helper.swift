import Darwin
import Foundation
import GlideMicIPC
import Security

extension RemoteSpeech.Stats {
    // Only a fixed diagnosis may cross XPC. Do not expose trace lines or
    // counts of other devices' activity to the client.
    var waitingForAudio: String {
        if frames > 0 { return "Speex decoding failed" }
        if voiceReports > 0 { return "Unexpected A1513 audio" }
        if startRequests > 0 { return "A1513 sent no audio" }
        if received > 0 { return "No A1513 stream" }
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
        let uid = connection.effectiveUserIdentifier
        guard Self.currentUser(uid) else { return false }
        let session = CaptureSession(connection)
        connection.exportedInterface = NSXPCInterface(with: MicrophoneRequest.self)
        connection.exportedObject = session
        connection.remoteObjectInterface = NSXPCInterface(with: MicrophoneEvents.self)
        connection.interruptionHandler = { session.disconnected() }
        connection.invalidationHandler = { session.disconnected() }
        connection.resume()
        return true
    }

    static func currentUser(_ uid: uid_t) -> Bool {
        var info = stat()
        return uid != 0 && stat("/dev/console", &info) == 0 && uid == info.st_uid
    }
}

private final class CaptureSession: NSObject, MicrophoneRequest {
    private static let queue = DispatchQueue(label: "Glide.Mic", qos: .userInitiated, autoreleaseFrequency: .workItem)
    private static weak var active: CaptureSession?
    private static var cleanupFailed = false
    private static var audioRestart = AudioRestart.system
    private let connection: NSXPCConnection
    private var receiver: MicrophoneEvents? {
        connection.remoteObjectProxy as? MicrophoneEvents
    }
    private var started = false
    private var finished = false
    private var reader: DispatchSourceRead?
    private var errorReader: DispatchSourceRead?
    private var startup = PacketLoggerStartup()
    private var lease: DispatchSourceTimer?
    private var process: Process?
    private var meterWindow: MeterWindow?
    private var sawOutput = false
    private typealias Parser = RemoteSpeech
    private var parser = Parser()
    private var clickpad: A3592HelperStream?

    init(_ connection: NSXPCConnection) { self.connection = connection }

    func restartAudio(reply: @escaping (Bool) -> Void) {
        // Serialize with capture and its cleanup. Never queue a restart behind
        // a stalled operation and deliver it long after the user confirmed.
        let deadline = DispatchTime.now() + 3
        Self.queue.async {
            guard !self.started, !self.finished else { reply(false); return }
            self.started = true
            let result = Self.audioRestart.request(captureActive: Self.active != nil) {
                DispatchTime.now() < deadline && Helper.currentUser(self.connection.effectiveUserIdentifier)
            }
            reply(result)
            self.stop(notifying: true)
        }
    }

    func begin(meter: Bool, clickpad: Bool, reloadBluetooth: Bool) {
        Self.queue.async { self.start(meter: meter, a3592: clickpad, reloadBluetooth: reloadBluetooth) }
    }
    func disconnected() { Self.queue.async { self.stop() } }
    func end(reply: @escaping (Bool) -> Void) {
        Self.queue.async {
            self.stop(notifying: true)
            reply(!Self.cleanupFailed)
        }
    }
    func renew() {
        Self.queue.async {
            guard self.started, !self.finished else { self.stop(); return }
            guard Helper.currentUser(self.connection.effectiveUserIdentifier) else { self.stop(); return }
            if !self.sawOutput {
                self.receiver?.pending(self.startup.message)
            } else if let clickpad = self.clickpad {
                if clickpad.frames == 0 { self.receiver?.pending(clickpad.waitingForAudio) }
            } else if self.parser.stats.frames == 0 {
                self.receiver?.pending(self.parser.stats.waitingForAudio)
            }
            self.lease?.schedule(deadline: .now() + 1.5)
        }
    }

    private func start(meter: Bool, a3592: Bool, reloadBluetooth: Bool) {
        guard !finished, !started else { return }
        started = true
        guard !Self.cleanupFailed else { fail(MeterDiagnostics.Result.cleanupFailed.message); return }
        guard meter || a3592 || !reloadBluetooth else { fail("Reload unavailable for this input"); return }
        guard Helper.currentUser(connection.effectiveUserIdentifier),
              Self.active == nil else { fail("Microphone in use"); return }
        Self.active = self
        if a3592 {
            guard let endpoint = ClickpadMicrophone.find(),
                  let selected = A3592HelperStream(address: endpoint.address, soleRemote: endpoint.soleRemote)
            else { fail("No unique A3592 microphone"); return }
            clickpad = selected
        }
        let tool = URL(fileURLWithPath: MicrophoneIPC.logger)
        let framework = URL(fileURLWithPath: MicrophoneIPC.decoder, isDirectory: true)
        guard Self.validAppleCode(tool, identifier: "com.apple.packetlogger"),
              Self.validAppleCode(framework, identifier: "com.apple.PacketDecoder") else {
            fail("Reinstall the audio helper"); return
        }
        if MicrophoneIPC.usesLiveDiagnostics(meter: meter) {
            let window = MeterWindow()
            meterWindow = window
            if let error = window.start(reloadBluetooth: reloadBluetooth, onEnd: { [weak self] message in
                Self.queue.async { [weak self] in self?.fail(message) }
            }) {
                fail(error); return
            }
        }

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
        do { descriptor = try PacketLoggerTerminal.start(task) }
        catch { fail("PacketLogger failed to start"); return }
        process = task
        let errorSource = DispatchSource.makeReadSource(fileDescriptor: errorFD, queue: Self.queue)
        errorSource.setCancelHandler { try? errorFile.close() }
        errorSource.setEventHandler { [weak self] in self?.readStartup(errorFD) }
        errorReader = errorSource
        errorSource.resume()
        let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: Self.queue)
        source.setCancelHandler { close(descriptor) }
        source.setEventHandler { [weak self] in self?.readBlock(descriptor) }
        reader = source
        source.resume()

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
        guard !finished else { return }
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
        if Self.active === self { Self.active = nil }
        lease?.cancel()
        reader?.cancel()
        errorReader?.cancel()
        startup = PacketLoggerStartup()
        parser = Parser()
        clickpad = nil
        if let process, process.isRunning { process.terminate() }
        process = nil
        if meterWindow?.stop() == false { Self.cleanupFailed = true }
        meterWindow = nil
        // Give the app time to receive the final event and close its end.
        // The reader and the child have already stopped.
        if notifying {
            Self.queue.asyncAfter(deadline: .now() + 0.5) { self.connection.invalidate() }
        } else { connection.invalidate() }
    }

    private static func validAppleCode(_ url: URL, identifier: String) -> Bool {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_uid == 0,
              info.st_mode & S_IFMT == (url.hasDirectoryPath ? S_IFDIR : S_IFREG),
              info.st_mode & 0o022 == 0 else { return false }
        var code: SecStaticCode?
        var requirement: SecRequirement?
        let apple = "identifier \"\(identifier)\" and anchor apple"
        let flags = SecCSFlags()
        guard SecStaticCodeCreateWithPath(url as CFURL, flags, &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(apple as CFString, flags, &requirement) == errSecSuccess,
              let requirement else { return false }
        return SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess
    }
}
