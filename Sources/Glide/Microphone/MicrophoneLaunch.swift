import Foundation
import GlideCore

/// The download and the client installed by the package share a preferences
/// domain. A launch is never permission to start audio or open the installer.
enum MicrophoneLaunch: Equatable {
    case controls, offer, resume, removal

    private static let key = "microphoneSetupLaunch"
    private static let pending = "installerOpened"
    private static let removing = "uninstallerOpened"
    private static let seen = "offered"

    static func consume(defaults: UserDefaults = .standard, bundled: Bool) -> Self {
        switch defaults.string(forKey: key) {
        case removing:
            defaults.set(seen, forKey: key)
            return .removal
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

    static func installerOpened(action: MicrophoneInstaller.Action = .install, defaults: UserDefaults = .standard) {
        defaults.set(action == .install ? pending : removing, forKey: key)
    }

    // Opening Installer is not proof of removal. Preserve all preferences
    // on cancel and never resume a previous audio opt-in after removal.
    func reconcile(_ config: inout Configuration, componentsPresent: Bool) {
        guard self == .removal, !componentsPresent else { return }
        config.microphoneEnabled = nil
        config.a3592AudioOptIn = nil
    }

    var section: SectionTab { self == .controls ? .buttons : .microphone }
}
