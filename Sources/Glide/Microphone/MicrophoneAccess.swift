import Foundation
import GlideMicIPC

/// XPC may report both an error and an invalidation. A deadline, a transport
/// error and a reply race to resolve exactly once. nil means no reply.
final class HelperReply {
    private let lock = NSLock()
    private var completion: ((Bool?) -> Void)?

    init(timeout: DispatchTimeInterval = .seconds(3), completion: @escaping (Bool?) -> Void) {
        self.completion = completion
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { self.finish(nil) }
    }

    func finish(_ result: Bool?) {
        let action = lock.withLock {
            defer { completion = nil }
            return completion
        }
        action?(result)
    }

    /// Once begin is sent, even a missing prepared callback requires a
    /// positive cleanup receipt from this connection.
    static func cleanup(beginSent: Bool, timeout: DispatchTimeInterval = .seconds(3),
                        sendEnd: (HelperReply) -> Void, completion: @escaping (Bool?) -> Void) {
        guard beginSent else { completion(true); return }
        sendEnd(HelperReply(timeout: timeout, completion: completion))
    }
}

enum MicrophoneAccess {
    static let unavailable = "Reinstall the audio helper"

    static func check(_ connection: NSXPCConnection, timeout: DispatchTimeInterval = .seconds(3),
                      completion: @escaping (Bool) -> Void) {
        let reply = HelperReply(timeout: timeout) { completion($0 == true) }
        let proxy = connection.remoteObjectProxyWithErrorHandler { _ in reply.finish(nil) }
        guard let helper = proxy as? MicrophoneRequest else { reply.finish(nil); return }
        helper.checkAccess { reply.finish($0) }
    }

    /// Used only for setup and --diagnose. A hold must check its own connection.
    static func probe(completion: @escaping (Bool) -> Void) {
        let connection = NSXPCConnection(machServiceName: MicrophoneIPC.service, options: .privileged)
        connection.remoteObjectInterface = NSXPCInterface(with: MicrophoneRequest.self)
        connection.resume()
        check(connection) { allowed in
            connection.invalidate()
            completion(allowed)
        }
    }
}
