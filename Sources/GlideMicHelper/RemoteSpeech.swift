import Foundation
import GlideMicIPC

/// One physical Siri hold. Never log PacketLogger output, including on errors.
struct RemoteSpeech {
    enum Event: Equatable { case speech(Data), released }

    /// Distinguish an empty trace, a missing stream and a format mismatch
    /// without exposing device identifiers, button states or audio.
    struct Stats {
        var lines = 0
        var received = 0
        var startRequests = 0
        var voiceReports = 0
        var frames = 0
    }
    private(set) var stats = Stats()
    // L2CAP length includes the ATT opcode and value handle.
    private enum Format: UInt8 {
        case speex = 85, opus = 104
        var valueLength: Int { Int(rawValue) - 3 }
    }
    private let product: Int
    private var rows = PacketLoggerRows()
    private var fragment = [UInt8]()
    private var assembling: (handle: UInt16, format: Format)?
    private var speaker: (handle: UInt16, format: Format)?
    private var lastSequence: UInt16?
    private var released = false

    init(product: Int = 0x0266) { self.product = product }

    mutating func consume(_ block: Data, emit: (Event) -> Void) {
        guard !released, product == 0x0266 || product == 0x026D else { return }
        for byte in block {
            if byte == 10 { stats.lines += 1 }
            guard let row = rows.append(byte, maxBytes: product == 0x026D ? 112 : 93, named: true) else { continue }
            let event: Event?
            switch row {
            case .send(let bytes?): event = parse(bytes, sent: true)
            case .receive(let bytes, _): event = parse(bytes, sent: false)
            case .malformed, .overflow:
                assembling = nil
                fragment.removeAll()
                continue
            default: continue
            }
            if let event {
                emit(event)
                if event == .released { released = true; return }
            }
        }
    }

    private mutating func parse(_ bytes: [UInt8], sent: Bool) -> Event? {
        let boundary = bytes[1] >> 4
        let first = boundary == 0 || boundary == 2
        let body = bytes.dropFirst(4)
        let handle = UInt16(bytes[0]) | UInt16(bytes[1] & 15) << 8
        guard handle <= 0x0EFF else { return nil }
        if !sent, assembling?.handle == handle,
           boundary != 1 || bytes[3] != 0 || Int(bytes[2]) != body.count {
            assembling = nil
            fragment.removeAll()
        }
        guard bytes[3] == 0 else { return nil }
        if sent {
            // Count only a Gen 1 ATT Write Request or Command to start voice.
            if first, bytes[2] == 9, body.count == 9, body.starts(with: [5, 0, 4, 0]),
               bytes[8] == 0x12 || bytes[8] == 0x52, body.suffix(4).elementsEqual([0x1d, 0, 0x98, 1]) {
                stats.startRequests += 1
            }
            return nil
        }

        // PacketLogger may retain the first fragment's ACL length when it
        // combines a full 27+27+27+8 (Speex) or 4×27 (Opus) notification.
        let format = Format(rawValue: bytes[4])
        let voiceStart = first && format != nil && (format == .speex || product == 0x026D)
            && body.starts(with: [bytes[4], 0, 4, 0, 0x1b, 0x23, 0, 0x10])
        let joined = voiceStart && bytes[2] == 27 && body.count == Int(bytes[4]) + 4
        guard Int(bytes[2]) == body.count || joined else { return nil }
        stats.received += 1
        guard speaker == nil || handle == speaker?.handle else { return nil }
        switch boundary {
        case 0, 2:
            if speaker?.handle == handle, bytes.count == 13,
               body.starts(with: [5, 0, 4, 0, 0x1b, 0x23, 0]),
               bytes[11] == 0x10 || (bytes[11] == 0 && bytes[12] & 0x10 == 0) {
                return .released
            }
            guard voiceStart, let format, speaker == nil || speaker?.format == format else { return nil }
            assembling = (handle, format)
            fragment = Array(body.dropFirst(7))
        case 1 where assembling?.handle == handle:
            fragment.append(contentsOf: body)
        default: return nil
        }
        guard let report = assembling, fragment.count >= report.format.valueLength else { return nil }
        assembling = nil
        defer { fragment.removeAll() }
        guard fragment.count == report.format.valueLength else { return nil }
        stats.voiceReports += 1
        // The button mask can be the only release signal. Discard any tail
        // from a previous press until this press has a validated speaker.
        guard fragment[1] & 0x10 != 0 else { return speaker?.handle == handle ? .released : nil }
        let audio: Data
        switch report.format {
        case .speex:
            guard fragment[72] == 70, fragment[73] == 0,
                  fragment[2] & 0xf8 == 0x30, fragment[47] & 0x0f == 0x0b else { return nil }
            audio = Data(fragment[2..<72])
        case .opus:
            // A1962 adds a report marker and button mask before the same
            // 99-byte level, sequence, length and Opus envelope.
            guard let packet = ClickpadVoicePacket(bytes: fragment.dropFirst(2)) else { return nil }
            if let lastSequence, !(1...0x7FFF).contains(packet.sequence &- lastSequence) { return nil }
            lastSequence = packet.sequence
            audio = packet.opus
        }
        speaker = report
        stats.frames += 1
        return .speech(audio)
    }
}
