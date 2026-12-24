import Foundation

/// Consent stays in Glide’s local defaults, independent of portable button mappings.
enum BluetoothReloadConsent: String {
    case off, confirmed

    static let key = "a1513BluetoothReloadConsent"

    /// Read once at the start of a hold, including for meter tests.
    static var enabled: Bool { enabled(in: .standard) }

    static func enabled(in defaults: UserDefaults) -> Bool {
        defaults.string(forKey: key) == confirmed.rawValue
    }

    static func canChange(siriHeld: Bool, status: SiriMicrophone.Status) -> Bool {
        // A failed meter test can retain its request flag until the next press.
        !siriHeld && status != .starting && status != .live
    }
}
