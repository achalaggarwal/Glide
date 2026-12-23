import Foundation
import TouchBridge

/// The owner starts and stops the reader on the main thread, alongside HID.
final class TouchReader {
    typealias FrameHandler = (Double, Double, Int, Double) -> Void
    var onFrame: FrameHandler = { _, _, _, _ in }
    var available: Bool { TBAvailable() }
    var connected: Bool { TBConnected(device) }

    private var device: UnsafeRawPointer?
    private var token: UInt = 0

    // The private framework may still have a callback in flight after stop.
    // Pass a number instead of an object pointer and resolve it only on main.
    private static var nextToken: UInt = 0
    private static var handlers: [UInt: FrameHandler] = [:]

    func start(product: Int) -> Bool {
        stop()
        guard let product = Int32(exactly: product) else { return false }
        Self.nextToken += 1
        token = Self.nextToken
        guard let surface = TBStart(product, Self.receive, token) else { return false }
        device = surface
        Self.handlers[token] = { [weak self] x, y, count, time in
            self?.onFrame(x, y, count, time)
        }
        return true
    }

    func stop() {
        guard let device else { return }
        Self.handlers[token] = nil
        self.device = nil
        TBStop(device, Self.receive)
    }

    deinit { stop() }

    private static let receive: TBCallback = { _, contacts, count, _, _, context in
        // Some firmware repeats timestamps. Sample uptime on the input thread.
        let time = ProcessInfo.processInfo.systemUptime
        let token = UInt(bitPattern: context)
        guard count >= 0, count <= 16, count == 0 || contacts != nil else { return }
        var x = 0.0, y = 0.0, active = 0
        for point in UnsafeBufferPointer(start: contacts, count: count) {
            guard point.state == 3 || point.state == 4 else { continue }
            guard point.x.isFinite, point.y.isFinite else { return }
            x += Double(min(1, max(0, point.x)))
            y += Double(min(1, max(0, point.y)))
            active += 1
        }
        let divisor = Double(max(1, active))
        DispatchQueue.main.async { [x, y, active] in
            TouchReader.handlers[token]?(x / divisor, y / divisor, active, time)
        }
    }
}
