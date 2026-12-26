import Darwin
import Foundation

/// PacketLogger's live CLI expects a terminal. Keep its input open and its
/// output line-buffered without a shell, a transcript or a second process.
enum PacketLoggerTerminal {
    // Use the address column for every model. A resolved name cannot identify
    // the remote. The first-generation parser only needs direction and bytes.
    static let arguments = ["convert", "-s", "-f", "ahdr"]

    /// The caller owns the master until its reader is cancelled. Both the
    /// production reader and the offline fixture tests launch through here.
    static func start(_ task: Process, stopBeforeCleanup lifetime: DiagnosticsLifetime? = nil) throws -> Int32 {
        var master: Int32 = -1, slave: Int32 = -1
        guard openpty(&master, &slave, nil, nil, nil) == 0 else { throw POSIXError(.ENXIO) }
        let terminal = FileHandle(fileDescriptor: slave, closeOnDealloc: true)
        defer { try? terminal.close() }
        do {
            guard fcntl(master, F_SETFD, FD_CLOEXEC) == 0,
                  fcntl(master, F_SETFL, O_NONBLOCK) == 0 else { throw POSIXError(.EIO) }
            task.standardInput = terminal
            task.standardOutput = terminal
            task.environment = ["PATH": "/usr/bin:/bin", "LC_ALL": "C"]
            task.currentDirectoryURL = URL(fileURLWithPath: "/")
            if let lifetime {
                guard lifetime.beginReading() else { throw POSIXError(.ECANCELED) }
                let onExit = task.terminationHandler
                task.terminationHandler = { process in
                    // The capture queue may be waiting for the diagnostics child.
                    lifetime.readerExited()
                    onExit?(process)
                }
            }
            try task.run()
            return master
        } catch {
            lifetime?.readerExited()
            close(master)
            throw error
        }
    }
}

/// Dispatch owns each descriptor until its cancel handler runs. On macOS an
/// unread PTY can keep a writer in exit until the master closes. Never block
/// the readers' queue waiting for that exit ahead of the cancel handlers.
final class PacketLoggerReaders {
    private let queue: DispatchQueue
    private let closed = DispatchGroup()
    private var sources: [DispatchSourceRead] = []

    init(queue: DispatchQueue) { self.queue = queue }

    @discardableResult
    func add(_ descriptor: Int32, onClose: @escaping () -> Void,
             onRead: @escaping () -> Void) -> DispatchSourceRead {
        let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
        closed.enter()
        source.setCancelHandler { [closed] in
            onClose()
            closed.leave()
        }
        source.setEventHandler(handler: onRead)
        sources.append(source)
        source.resume()
        return source
    }

    func close(then completion: @escaping () -> Void) {
        for source in sources { source.cancel() }
        sources.removeAll()
        closed.notify(queue: queue, execute: completion)
    }
}

/// Classify only the converter's own startup errors. Never log a line or
/// forward its contents to Glide. Standard error cannot reach either decoder.
struct PacketLoggerStartup {
    private var partial: [UInt8] = []
    private(set) var message = "No PacketLogger output"

    mutating func consume(_ bytes: ArraySlice<UInt8>) {
        for byte in bytes {
            if byte == 10 || byte == 13 {
                classify()
                partial.removeAll(keepingCapacity: true)
            } else if partial.count < 512 {
                partial.append(byte)
            }
        }
        classify()
    }

    private mutating func classify() {
        guard !partial.isEmpty else { return }
        let line = String(decoding: partial, as: UTF8.self).lowercased()
        if line.contains("profile required") || line.contains("requires a profile") {
            message = "PacketLogger requires a profile"
        } else if message == "No PacketLogger output" {
            if ["permission denied", "not permitted", "not authorized", "access denied"].contains(where: line.contains) {
                message = "PacketLogger access denied"
            } else if line.contains("disconnected from") {
                message = "PacketLogger disconnected"
            }
        }
    }
}
