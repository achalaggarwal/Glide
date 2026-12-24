public enum RemoteGeneration: String, CaseIterable {
    case first = "1st generation"
    case second = "2nd generation"
    case third = "3rd generation"
    case fourth = "4th generation"

    public var name: String { "Siri Remote (\(rawValue))" }
    public var hasClickpad: Bool { self != .first }
}

/// Product IDs in AppleBluetoothRemote's button collection on macOS 27.3.
/// 0x0316 is the fifth entry. Its A3592 association awaits hardware testing.
public enum RemoteModel: Int, CaseIterable {
    case a1513 = 0x0266, a1962 = 0x026D
    case a2540 = 0x0314, a2854 = 0x0315, a3592 = 0x0316

    public var modelNumber: String {
        switch self {
        case .a1513: "A1513"
        case .a1962: "A1962"
        case .a2540: "A2540"
        case .a2854: "A2854"
        case .a3592: "A3592"
        }
    }

    public var generation: RemoteGeneration {
        switch self {
        case .a1513, .a1962: .first
        case .a2540: .second
        case .a2854: .third
        case .a3592: .fourth
        }
    }

    public var name: String { "\(generation.name) · \(modelNumber)" }
    public var hasClickpad: Bool { generation.hasClickpad }
}

/// A single physical button collection per connection. The touch surface and
/// clickpad models reuse several bits for entirely different buttons.
public struct RemoteReport {
    public static let products = RemoteModel.allCases.map(\.rawValue)
    public static let vendors = [0x004C, 0x05AC]
    private static let touchSurfaceBits: [(UInt16, Control)] = [
        (1, .tv), (2, .volumeUp), (4, .volumeDown), (8, .playPause),
        (16, .siri), (32, .menu), (128, .click)
    ]
    private static let clickpadBits: [(UInt16, Control)] = [
        (1, .tv), (2, .volumeUp), (4, .volumeDown), (8, .click),
        (16, .power), (32, .siri), (64, .menu), (128, .mute),
        (256, .playPause), (512, .ringUp), (1024, .ringRight),
        (2048, .ringDown), (4096, .ringLeft)
    ]

    private let hasClickpad: Bool
    private var state: UInt16 = 0
    // IOHID can drain the value and report queues in either order, even
    // delivering a whole tap on one before the other. Let the first down
    // choose one source per button for this connection, with no delay.
    private var valueButtons: UInt16 = 0
    private var reportButtons: UInt16 = 0

    public init(model: RemoteModel = .a1513) {
        hasClickpad = model.hasClickpad
    }

    #if GLIDE_MICROPHONE
    // The A1513 can send the release exclusively in the audio stream.
    public mutating func releaseSiri() -> Bool {
        guard !hasClickpad, state & 0x10 != 0 else { return false }
        state &= ~0x10
        return true
    }
    #endif

    // IOHID can provide the report ID either inside the buffer or separately.
    public mutating func accept(_ bytes: UnsafeBufferPointer<UInt8>, id: UInt32,
                                edge: (Control, Bool) -> Void) {
        let expected: UInt8 = hasClickpad ? 0xFB : 0xFA
        let length = hasClickpad ? 2 : 1
        let start: Int
        if bytes.count == length + 1, bytes[0] == expected, id == expected || id == 0 {
            start = 1
        } else if bytes.count == length, id == expected {
            start = 0
        } else { return }

        var mask = UInt16(bytes[start])
        if hasClickpad { mask |= UInt16(bytes[start + 1]) << 8 }
        let changes = (state ^ mask) & ~valueButtons
        reportButtons |= changes
        state ^= changes
        guard changes != 0 else { return }
        for (bit, input) in hasClickpad ? Self.clickpadBits : Self.touchSurfaceBits where changes & bit != 0 {
            edge(input, mask & bit != 0)
        }
    }

    // Some macOS drivers surface individual HID values for clickpad remotes.
    public mutating func acceptValue(page: UInt32, usage: UInt32, value: Int,
                                     edge: (Control, Bool) -> Void) {
        guard hasClickpad, value == 0 || value == 1 else { return }
        let input: Control
        switch (page, usage) {
        case (12, 0x04): input = .siri
        case (12, 0x30), (1, 0x81): input = .power
        case (12, 0x40), (1, 0x86), (12, 0x224): input = .menu
        case (12, 0x41), (12, 0x80): input = .click
        case (12, 0x42): input = .ringUp
        case (12, 0x43): input = .ringDown
        case (12, 0x44): input = .ringLeft
        case (12, 0x45): input = .ringRight
        case (12, 0x60): input = .tv
        case (12, 0xCD): input = .playPause
        case (12, 0xE2): input = .mute
        case (12, 0xE9): input = .volumeUp
        case (12, 0xEA): input = .volumeDown
        default: return
        }
        guard let bit = Self.clickpadBits.first(where: { $0.1 == input })?.0 else { return }
        let down = value == 1
        guard reportButtons & bit == 0, (state & bit != 0) != down else { return }
        valueButtons |= bit
        state ^= bit
        edge(input, down)
    }
}
