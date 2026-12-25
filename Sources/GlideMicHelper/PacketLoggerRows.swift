/// Incremental PacketLogger text framing. Keep only the unfinished line.
struct PacketLoggerRows {
    typealias Fields = ArraySlice<ArraySlice<UInt8>>

    enum Row {
        case overflow, malformed
        case send([UInt8]?)
        case receive([UInt8], header: Fields)
    }

    private var line = [UInt8]()
    private var overflow = false

    mutating func append(_ byte: UInt8, maxBytes: Int, named: Bool = false) -> Row? {
        guard byte == 10 else {
            guard !overflow else { return nil }
            guard line.count < 1024 else {
                overflow = true
                return .overflow
            }
            line.append(byte)
            return nil
        }
        defer { line.removeAll(keepingCapacity: true); overflow = false }
        guard !overflow else { return nil }

        // Split without a field limit so trailing padding never becomes a byte.
        let fields = line.split { $0 == 32 || $0 == 9 || $0 == 13 }
        func direction(_ field: ArraySlice<UInt8>) -> Bool {
            field.elementsEqual("RECV".utf8) || field.elementsEqual("SEND".utf8)
        }
        // A resolved name in nhdr may itself contain a direction token.
        guard let index = named ? fields.lastIndex(where: direction) : fields.firstIndex(where: direction)
        else { return .malformed }
        let hex = fields[(index + 1)...]
        let bytes = (5...maxBytes).contains(hex.count) ? Self.decode(hex) : nil
        if fields[index].elementsEqual("SEND".utf8) { return .send(bytes) }
        guard let bytes else { return .malformed }
        return .receive(bytes, header: fields[..<index])
    }

    private static func decode(_ hex: Fields) -> [UInt8]? {
        var bytes = [UInt8]()
        bytes.reserveCapacity(hex.count)
        for field in hex {
            guard field.count == 2, let high = nibble(field[field.startIndex]),
                  let low = nibble(field[field.startIndex + 1]) else { return nil }
            bytes.append(high << 4 | low)
        }
        return bytes
    }

    static func nibble(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 48...57: byte - 48
        case 65...70: byte - 55
        case 97...102: byte - 87
        default: nil
        }
    }
}
