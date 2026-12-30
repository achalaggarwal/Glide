import Foundation

public enum Control: String, Codable, CaseIterable, Identifiable {
    case click, menu, tv, siri, playPause, volumeUp, volumeDown
    case mute, power, ringUp, ringRight, ringDown, ringLeft
    case swipeUp, swipeDown, swipeLeft, swipeRight
    public var id: Self { self }
    public static let touchSurfaceButtons: [Self] = [.click, .menu, .tv, .siri, .playPause, .volumeUp, .volumeDown]
    public static let clickpadRemoteButtons: [Self] = [.menu, .tv, .siri, .playPause, .mute, .volumeUp, .volumeDown, .power]
    public static let clickpad: [Self] = [.click, .ringUp, .ringRight, .ringDown, .ringLeft]
    public static let buttons = clickpadRemoteButtons + clickpad
    public static let swipes: [Self] = [.swipeUp, .swipeDown, .swipeLeft, .swipeRight]
    public var isSwipe: Bool { Self.swipes.contains(self) }
    public var isRing: Bool { self != .click && Self.clickpad.contains(self) }
}

public struct KeyChord: Hashable, Codable {
    public var code: UInt16
    public var flags: UInt64
    public init(_ code: UInt16, flags: UInt64 = 0) {
        self.code = code
        self.flags = flags
    }
}

public enum MediaKey: String, Codable, CaseIterable {
    case playPause, next, previous, volumeUp, volumeDown, mute, brightnessUp, brightnessDown
}

public enum MouseButton: String, Codable, CaseIterable { case left, right, middle }

public enum Action: Hashable, Codable {
    case none, key(KeyChord), media(MediaKey), mouse(MouseButton)
    case text(String), open(String), shortcut(String), shell(String), toggleMode

    public var canRepeat: Bool {
        switch self {
        case .key(let chord): return chord.modifier == nil
        case .media(.volumeUp), .media(.volumeDown), .media(.brightnessUp), .media(.brightnessDown): return true
        default: return false
        }
    }
}

public struct Assignment: Equatable, Codable {
    public var press: Action
    public var hold: Action
    public var repeats: Bool

    public init(_ press: Action, hold: Action = .none, repeats: Bool = false) {
        self.press = press
        self.hold = hold
        self.repeats = repeats
    }

    public static func standard(_ input: Control) -> Self {
        switch input {
        case .click: return Self(.mouse(.left))
        case .menu: return Self(.mouse(.right))
        case .tv: return Self(.key(KeyChord(126, flags: 1 << 18))) // Control + up
        case .siri: return Self(.key(KeyChord(49, flags: 1 << 20))) // Command + space
        case .playPause: return Self(.media(.playPause))
        case .volumeUp: return Self(.media(.volumeUp), repeats: true)
        case .volumeDown: return Self(.media(.volumeDown), repeats: true)
        case .mute: return Self(.media(.mute))
        case .power: return Self(.none)
        case .ringUp: return Self(.key(KeyChord(126)), repeats: true)
        case .ringDown: return Self(.key(KeyChord(125)), repeats: true)
        case .ringLeft: return Self(.key(KeyChord(123)), repeats: true)
        case .ringRight: return Self(.key(KeyChord(124)), repeats: true)
        case .swipeUp: return Self(.key(KeyChord(126)))
        case .swipeDown: return Self(.key(KeyChord(125)))
        case .swipeLeft: return Self(.key(KeyChord(123)))
        case .swipeRight: return Self(.key(KeyChord(124)))
        }
    }
}

public enum PadMode: String, CaseIterable, Codable { case pointer, scroll, swipes, off }

public struct PadOptions: Equatable, Codable {
    public var mode: PadMode = .pointer
    public var tracking = 1.0
    public var scrolling = 1.0
    public var edgeScroll = true
    public var natural = true
    public var tapToClick = false
    public init() {}
}

public struct Configuration: Equatable, Codable {
    public var pad = PadOptions()
    // Require explicit consent even when upgrading from a development build.
    private var a1513AudioOptIn: Bool?
    public var microphoneEnabled: Bool? {
        get { a1513AudioOptIn }
        set { a1513AudioOptIn = newValue }
    }
    // Diagnostics require a separate opt-in for each model. Missing keys
    // in an older settings file leave newly supported remotes muted.
    private var a1962AudioOptIn: Bool?
    private var a2540AudioOptIn: Bool?
    private var a2854AudioOptIn: Bool?
    public var a3592AudioOptIn: Bool? {
        didSet {
            // Legacy callers can still change this flag directly.
            if oldValue != a3592AudioOptIn { setHandsFreeEnabled(false, for: .a3592) }
        }
    }
    // Store local dictation separately. An older Glide reading this file
    // must never interpret a dictation opt-in as permission to unmute.
    private var dictationModels: [Int]?
    // This stores a button preference only. Older clients can ignore it
    // without changing the audio destination or granting microphone access.
    private var handsFreeModels: [Int]?

    public func handsFreeEnabled(for remote: RemoteModel?) -> Bool {
        guard let remote, remote.hasClickpad, microphoneEnabled(for: remote) else { return false }
        return handsFreeModels?.contains(remote.rawValue) == true
    }

    public mutating func setHandsFreeEnabled(_ enabled: Bool, for remote: RemoteModel) {
        if enabled {
            guard remote.hasClickpad, microphoneEnabled(for: remote), !handsFreeEnabled(for: remote) else { return }
            handsFreeModels = (handsFreeModels ?? []) + [remote.rawValue]
        } else {
            handsFreeModels?.removeAll { $0 == remote.rawValue }
            if handsFreeModels?.isEmpty == true { handsFreeModels = nil }
        }
    }

    public func dictates(for remote: RemoteModel?) -> Bool {
        guard let remote else { return false }
        return dictationModels?.contains(remote.rawValue) == true
    }

    public mutating func enableDictation(for remote: RemoteModel) {
        guard !dictates(for: remote) else { return }
        setMicrophoneEnabled(false, for: remote)
        dictationModels = (dictationModels ?? []) + [remote.rawValue]
    }

    public var enabledMicrophoneModels: [RemoteModel] {
        RemoteModel.allCases.filter { microphoneEnabled(for: $0) }
    }

    public func microphoneEnabled(for remote: RemoteModel?) -> Bool {
        if dictates(for: remote) { return true }
        return switch remote {
        case .a1513: a1513AudioOptIn == true
        case .a1962: a1962AudioOptIn == true
        case .a2540: a2540AudioOptIn == true
        case .a2854: a2854AudioOptIn == true
        case .a3592: a3592AudioOptIn == true
        case nil: false
        }
    }

    public mutating func setMicrophoneEnabled(_ enabled: Bool, for remote: RemoteModel) {
        if !enabled || dictates(for: remote) || !microphoneEnabled(for: remote) {
            setHandsFreeEnabled(false, for: remote)
        }
        dictationModels?.removeAll { $0 == remote.rawValue }
        if dictationModels?.isEmpty == true { dictationModels = nil }
        switch remote {
        case .a1513: a1513AudioOptIn = enabled
        case .a1962: a1962AudioOptIn = enabled
        case .a2540: a2540AudioOptIn = enabled
        case .a2854: a2854AudioOptIn = enabled
        case .a3592: a3592AudioOptIn = enabled
        }
    }

    public mutating func resetMicrophoneOptIns() {
        handsFreeModels = nil
        dictationModels = nil
        a1513AudioOptIn = nil
        a1962AudioOptIn = nil
        a2540AudioOptIn = nil
        a2854AudioOptIn = nil
        a3592AudioOptIn = nil
    }

    public var holdSeconds = 0.4
    // The empty key is the global profile. An absent entry inherits the global action.
    public private(set) var mappings: [String: [String: Assignment]] = [:]
    public private(set) var apps: [String: String] = [:]

    public init() {}
    public func assignment(_ input: Control, app: String = "", remote: RemoteModel? = .a1513) -> Assignment {
        if let saved = mappings[app]?[input.rawValue] ?? mappings[""]?[input.rawValue] { return saved }
        return .standard(input)
    }
    public func customized(_ input: Control, app: String) -> Bool {
        mappings[app]?[input.rawValue] != nil
    }
    public mutating func assign(_ action: Assignment?, to input: Control, app: String = "") {
        mappings[app, default: [:]][input.rawValue] = action
    }
    public mutating func addApp(id: String, name: String) {
        guard !id.isEmpty else { return }
        apps[id] = name
    }
    public mutating func removeApp(_ id: String) {
        guard !id.isEmpty else { return }
        apps.removeValue(forKey: id)
        mappings.removeValue(forKey: id)
    }
}
