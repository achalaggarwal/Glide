import Foundation

/// Own an interface only after it opens. IOHID can briefly list both the
/// retired interface and its replacement with identical product properties.
struct RemoteRecovery<Device: AnyObject> {
    static var watchdog: TimeInterval { 6 }
    private(set) var selected: Device?
    private(set) var interval: TimeInterval?
    private var backoff: TimeInterval = 0.25

    mutating func start() {
        resetBackoff()
    }

    private mutating func resetBackoff() {
        interval = Self.watchdog
        backoff = 0.25
    }

    mutating func stop() {
        self = Self()
    }

    mutating func failed() {
        guard interval != nil, selected == nil else { return }
        interval = backoff
        backoff = min(Self.watchdog, backoff * 2)
    }

    mutating func remove(_ device: Device) -> Bool {
        guard selected === device else { return false }
        selected = nil
        return true
    }

    mutating func acquire(_ devices: [Device], excluding removed: Device? = nil,
                          open: (Device) -> Bool) -> Device? {
        guard interval != nil, selected == nil else { return nil }
        var attempted = false
        for device in devices where device !== removed {
            attempted = true
            guard open(device) else { continue }
            selected = device
            resetBackoff()
            return device
        }
        if attempted { failed() } else { resetBackoff() }
        return nil
    }
}
