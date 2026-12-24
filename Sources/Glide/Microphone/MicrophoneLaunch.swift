import Foundation

/// The download and the client installed by the package share a preferences
/// domain. A launch is never permission to start audio or open the installer.
enum MicrophoneLaunch: Equatable {
    case controls, offer, resume

    private static let key = "microphoneSetupLaunch"
    private static let pending = "installerOpened"
    private static let seen = "offered"

    static func consume(defaults: UserDefaults = .standard, bundled: Bool) -> Self {
        switch defaults.string(forKey: key) {
        case pending:
            defaults.set(seen, forKey: key)
            return .resume
        case nil where bundled:
            defaults.set(seen, forKey: key)
            return .offer
        default:
            return .controls
        }
    }

    static func installerOpened(defaults: UserDefaults = .standard) {
        defaults.set(pending, forKey: key)
    }

    var section: SectionTab { self == .controls ? .buttons : .microphone }
}
