import Foundation
import GlideMicIPC

/// One hold on a verified clickpad remote. Never expose rows or identifiers to the client.
struct ClickpadHelperStream {
    private let address: UInt64
    private let modelNumber: String
    private var allowMissingAddress: Bool
    private var foreignLinks = Set<UInt16>()
    private var candidate: (link: UInt16, attribute: UInt16, seq: UInt16, count: Int)?
    private enum Source { case selected, redacted, other }
    private var fragmentSource: Source?
    private var hasEnvelope = false
    private var connection: UInt16?
    private var attribute: UInt16?
    private var assembling: UInt16?
    private var active = true
    private var rows = PacketLoggerRows()
    private var fragment: [UInt8] = []
    private var lastSequence: UInt16?

    private var sawBytes = false
    private var received = false
    private var matched = false
    private(set) var frames = 0

    var waitingForAudio: String {
        if frames > 0 { return "Opus decoding failed" }
        if candidate != nil { return "Incomplete \(modelNumber) audio" }
        if matched { return hasEnvelope ? "Unsupported \(modelNumber) audio" : "No \(modelNumber) audio" }
        if received { return "No \(modelNumber) match" }
        return sawBytes ? "No incoming packets" : "No PacketLogger output"
    }

    init?(address: String, product: Int, soleRemote: Bool = false) {
        guard let modelNumber = ClickpadMicrophone.modelNumber(for: product),
              address.utf8.count <= 17, let mac = Self.mac(Array(address.utf8)[...]),
              mac != 0, mac != 0xFFFFFFFFFFFF else { return nil }
        self.address = mac
        self.modelNumber = modelNumber
        allowMissingAddress = soleRemote
    }

    /// A change in the set of wireless remotes revokes the fallback until
    /// the next hold, including partial packets already in the reader.
    mutating func requireAddress() {
        allowMissingAddress = false
        candidate = nil
        rows = PacketLoggerRows()
        fragment.removeAll()
        assembling = nil
    }

    mutating func end() {
        active = false
        rows = PacketLoggerRows()
        fragment = []
        assembling = nil
        lastSequence = nil
        candidate = nil
    }

    mutating func consume(_ data: Data, emit: (ClickpadVoicePacket) -> Void) {
        guard active, !data.isEmpty else { return }
        sawBytes = true
        for byte in data {
            guard let row = rows.append(byte, maxBytes: 219) else { continue }
            switch row {
            case .overflow:
                candidate = nil
                fragment.removeAll()
            case .malformed:
                fragment.removeAll()
            case .send: continue
            case .receive(let bytes, let header):
                if let packet = parse(bytes, header: header) { emit(packet) }
            }
        }
    }

    private mutating func parse(_ bytes: [UInt8], header fields: PacketLoggerRows.Fields) -> ClickpadVoicePacket? {
        let handle = UInt16(bytes[0]) | UInt16(bytes[1] & 15) << 8
        guard handle <= 0x0EFF, connection == nil || handle == connection else { return nil }
        let boundary = bytes[1] >> 4
        let start = boundary == 0 || boundary == 2
        let body = bytes.dropFirst(4)
        // PacketLogger can combine the notification but retain its first ACL length.
        let joined = start && bytes[2] == 27 && body.count > 27 && Int(body[body.startIndex]) + 4 == body.count
        guard boundary <= 2, bytes[3] == 0, Int(bytes[2]) == body.count || joined else {
            if assembling == handle { fragment.removeAll() }
            return nil
        }
        received = true
        // Only a structurally valid inbound ACL can establish capture.
        // A redacted link is insufficient to claim the remote was identified.
        let source = source(fields, handle: handle)
        // A known foreign link cannot become the selected remote just
        // because PacketLogger stops reporting its address.
        if source == .other { foreignLinks.insert(handle) }
        guard let source, source == .selected ||
                (source == .redacted && allowMissingAddress && !foreignLinks.contains(handle)) else {
            if assembling == handle { fragment.removeAll() }
            if candidate?.link == handle { candidate = nil }
            return nil
        }
        let redacted = source == .redacted
        if !redacted { matched = true }
        if start {
            fragment.removeAll(keepingCapacity: true)
            assembling = handle
            fragmentSource = source
        } else if assembling != handle {
            return nil
        } else if source != fragmentSource || fragment.isEmpty || fragment.count + body.count > 215 {
            fragment.removeAll()
            return nil
        }
        fragment.append(contentsOf: body)
        // L2CAP length excludes its 4-byte header. The ATT notification
        // adds an opcode and a two-byte value handle to the voice payload.
        let length = fragment[0]
        let header: [UInt8] = [length, 0, 4, 0, 0x1B]
        guard (10...211).contains(length), fragment.count <= Int(length) + 4,
              fragment.starts(with: header.prefix(fragment.count)) else {
            fragment.removeAll()
            return nil
        }
        guard fragment.count == Int(length) + 4 else { return nil }
        defer { fragment.removeAll(keepingCapacity: true) }
        let valueHandle = UInt16(fragment[5]) | UInt16(fragment[6]) << 8
        guard valueHandle != 0, attribute == nil || valueHandle == attribute else { return nil }
        guard let packet = ClickpadVoicePacket(bytes: fragment.dropFirst(7)) else {
            // Short clickpad and button notifications demonstrate the link,
            // but do not indicate an unsupported speech codec.
            if !redacted && (fragment.count == 106 || fragment.count == 215) { hasEnvelope = true }
            return nil
        }
        // A redacted address cannot identify a remote by itself. Require
        // three consecutive Opus notifications on the same link and ATT
        // attribute during a physical Siri hold. Discard probationary audio.
        if redacted && connection == nil {
            var count = 1
            if let prior = candidate, prior.link == handle, prior.attribute == valueHandle,
               packet.sequence == prior.seq &+ 1 { count += prior.count }
            candidate = (handle, valueHandle, packet.sequence, count)
            guard count >= 3 else { return nil }
        }
        // Compare modulo 2^16 so a repeated or late packet cannot replay after wrap.
        if let lastSequence, !(1...0x7FFF).contains(packet.sequence &- lastSequence) { return nil }
        connection = handle
        attribute = valueHandle
        lastSequence = packet.sequence
        frames += 1
        return packet
    }

    private func source(_ fields: PacketLoggerRows.Fields, handle: UInt16) -> Source? {
        let direction = fields.endIndex
        guard direction > 0 else { return nil }
        let tag = fields[direction - 1]
        guard (3...6).contains(tag.count), tag.starts(with: "0x".utf8) else { return nil }
        var link: UInt16 = 0
        for byte in tag.dropFirst(2) {
            guard let digit = PacketLoggerRows.nibble(byte) else { return nil }
            link = link << 4 | UInt16(digit)
        }
        guard link == handle else { return nil }
        guard direction >= 2 else { return .redacted }
        let column = fields[direction - 2]
        if let mac = Self.mac(column) {
            if mac == 0 { return .redacted }
            return mac == address ? .selected : .other
        }
        // In a row with an omitted address, the timestamp immediately
        // precedes the handle. Never treat malformed addresses as omissions.
        guard direction == 2 || !fields[direction - 3].contains(58) else { return nil }
        let time = column.split(separator: 46, omittingEmptySubsequences: false)
        guard time.count <= 2, time.count == 1 || (!time[1].isEmpty && time[1].allSatisfy({ (48...57).contains($0) })) else {
            return nil
        }
        let parts = time[0].split(separator: 58, omittingEmptySubsequences: false)
        guard parts.count == 3 && parts.allSatisfy({ $0.count == 2 && $0.allSatisfy { (48...57).contains($0) } })
        else { return nil }
        return .redacted
    }

    private static func mac(_ bytes: ArraySlice<UInt8>) -> UInt64? {
        guard bytes.count == 12 || bytes.count == 17 else { return nil }
        let separator = bytes[bytes.startIndex + 2]
        var value: UInt64 = 0
        for (index, byte) in bytes.enumerated() {
            if bytes.count == 17 && index % 3 == 2 {
                guard byte == separator, byte == 58 || byte == 45 else { return nil }
            } else {
                guard let digit = PacketLoggerRows.nibble(byte) else { return nil }
                value = value << 4 | UInt64(digit)
            }
        }
        return value
    }
}
