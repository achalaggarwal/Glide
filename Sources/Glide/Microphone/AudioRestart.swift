import Foundation
import GlideMicIPC

/// There is no automatic restart path. The sole caller is the confirmation
/// button. A successful reply only means the request was accepted.
@MainActor
final class AudioRestart {
    enum State: Equatable {
        case idle, requesting, checking, unavailable
        var busy: Bool { self == .requesting || self == .checking }
    }

    private var connection: NSXPCConnection?
    private var completion: CheckedContinuation<Bool, Never>?

    static func allowed(step: MicrophoneSetupStep, busy: Bool, testing: Bool, active: Bool) -> Bool {
        step == .waitForInput && !busy && !testing && !active
    }

    func request() async -> Bool {
        guard connection == nil else { return false }
        return await withCheckedContinuation { continuation in
            completion = continuation
            let service = NSXPCConnection(machServiceName: MicrophoneIPC.service, options: .privileged)
            connection = service
            service.remoteObjectInterface = NSXPCInterface(with: MicrophoneRequest.self)
            let finish: (Bool) -> Void = { accepted in
                DispatchQueue.main.async { self.finish(accepted) }
            }
            service.interruptionHandler = { finish(false) }
            service.invalidationHandler = { finish(false) }
            service.resume()
            let proxy = service.remoteObjectProxyWithErrorHandler { _ in finish(false) }
            guard let helper = proxy as? MicrophoneRequest else { finish(false); return }
            helper.restartAudio(reply: finish)
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) { self.finish(false) }
        }
    }

    private func finish(_ accepted: Bool) {
        guard let completion else { return }
        self.completion = nil
        connection?.invalidate()
        connection = nil
        completion.resume(returning: accepted)
    }

    // The device listener can disappear when Core Audio exits. Verify the
    // actual input even if the RPC timed out or returned an error.
    static func waitForInput(available: () -> Bool, active: () -> Bool = { true },
                             delay: () async throws -> Void = { try await Task.sleep(for: .milliseconds(500)) }) async -> Bool {
        for _ in 0..<24 {
            guard !Task.isCancelled, active() else { return false }
            if available() { return true }
            do { try await delay() } catch { return false }
        }
        return !Task.isCancelled && active() && available()
    }
}
