import Foundation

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
    private var line = [UInt8]()
    private var overflow = false
    private var fragment = [UInt8]()
    private var assembling: UInt16?
    private var speaker: UInt16?
    private var released = false

    mutating func consume(_ block: Data, emit: (Event) -> Void) {
        guard !released else { return }
        for b in block {
            if b == 10 {
                stats.lines += 1
                let event = overflow ? nil : parse()
                line.removeAll(keepingCapacity: true)
                overflow = false
                if let event {
                    emit(event)
                    if event == .released { released = true; return }
                }
            } else if line.count < 1024 { line.append(b) }
            else { overflow = true }
        }
    }

    private mutating func parse() -> Event? {
        // nhdr pads the last column with spaces. A split limit of 93 makes
        // that padding a spurious 94th field on a complete voice report.
        let fields = line.split { $0 == 32 || $0 == 9 || $0 == 13 }
        guard let index = fields.lastIndex(where: { $0.elementsEqual("RECV".utf8) || $0.elementsEqual("SEND".utf8) })
        else { return nil }
        let hex = fields[(index + 1)...]
        guard (5...93).contains(hex.count) else { return nil }
        var bytes = [UInt8]()
        bytes.reserveCapacity(hex.count)
        for field in hex {
            guard field.count == 2, let byte = UInt8(String(decoding: field, as: UTF8.self), radix: 16) else { return nil }
            bytes.append(byte)
        }

        let boundary = bytes[1] >> 4
        let first = boundary == 0 || boundary == 2
        let body = bytes.dropFirst(4)
        guard bytes[3] == 0 else { return nil }
        if fields[index].elementsEqual("SEND".utf8) {
            // Count only a Gen 1 ATT Write Request or Command to start voice.
            if first, bytes[2] == 9, body.count == 9, body.starts(with: [5, 0, 4, 0]),
               bytes[8] == 0x12 || bytes[8] == 0x52, body.suffix(4).elementsEqual([0x1d, 0, 0x98, 1]) {
                stats.startRequests += 1
            }
            return nil
        }

        // PacketLogger combines 27+27+27+8 bytes but retains the first
        // fragment's ACL length. Allow this only on a complete A1513 report.
        let voiceStart = first && body.starts(with: [85, 0, 4, 0, 0x1b, 0x23, 0, 0x10])
        guard Int(bytes[2]) == body.count || (voiceStart && bytes[2] == 27 && body.count == 89) else { return nil }
        stats.received += 1
        let handle = UInt16(bytes[0]) | UInt16(bytes[1] & 15) << 8
        guard speaker == nil || handle == speaker else { return nil }
        switch boundary {
        case 0, 2:
            if assembling == handle { assembling = nil; fragment.removeAll() }
            if speaker == handle, bytes.count == 13,
               body.starts(with: [5, 0, 4, 0, 0x1b, 0x23, 0]),
               bytes[11] == 0x10 || (bytes[11] == 0 && bytes[12] & 0x10 == 0) {
                return .released
            }
            guard voiceStart else { return nil }
            assembling = handle
            fragment = Array(body.dropFirst(7))
        case 1 where assembling == handle:
            fragment.append(contentsOf: body)
        default: return nil
        }
        guard fragment.count >= 82 else { return nil }
        assembling = nil
        defer { fragment.removeAll() }
        guard fragment.count == 82 else { return nil }
        stats.voiceReports += 1
        // The A1513 may send up to 1.5 seconds of trailing audio on release.
        // Its button mask is the only release signal while streaming.
        guard fragment[1] & 0x10 != 0 else { return speaker == handle ? .released : nil }
        guard fragment[72] == 70, fragment[73] == 0,
              fragment[2] & 0xf8 == 0x30, fragment[47] & 0x0f == 0x0b else { return nil }
        speaker = handle
        stats.frames += 1
        return .speech(Data(fragment[2..<72]))
    }
}
