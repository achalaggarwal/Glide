import GlideCore

/// A single choice for the connected remote. Keep the two existing storage
/// keys separate so an older client can't turn dictation into live audio.
enum MicrophoneMode: String, CaseIterable {
    case off = "Off"
    case rawAudio = "Raw Audio"
    case transcribe = "Transcribe"

    init(_ config: Configuration, remote: RemoteModel?) {
        if config.dictates(for: remote) { self = .transcribe }
        else { self = config.microphoneEnabled(for: remote) ? .rawAudio : .off }
    }

    func available(virtualInput: Bool, helper: Bool, tinyASR: Bool, trusted: Bool) -> Bool {
        switch self {
        case .off: true
        case .rawAudio: helper && virtualInput
        case .transcribe: helper && tinyASR && trusted
        }
    }

    /// Commit only after the relevant consent alert. Navigation is a result
    /// of this choice, never a side effect of opening either tab.
    func apply(to config: inout Configuration, for remote: RemoteModel) -> SectionTab {
        switch self {
        case .off, .rawAudio:
            config.setMicrophoneEnabled(self == .rawAudio, for: remote)
            return .microphone
        case .transcribe:
            config.enableDictation(for: remote)
            return .transcriptions
        }
    }
}
