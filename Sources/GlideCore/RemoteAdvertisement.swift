import Foundation

/// The Apple proximity pairing record carries the hardware product ID even
/// when the peripheral has no name. Never match on a name or signal alone.
public struct RemoteAdvertisement: Equatable {
    public let model: RemoteModel
    public let addressSuffix: String?

    // macOS can provide the model before confirming that it can connect.
    // Keep identification separate from permission to start a connection.
    public init?(manufacturerData data: Data) {
        guard data.starts(with: [0x4C, 0]) else { return nil }
        var fields = data.dropFirst(2)
        while fields.count >= 2 {
            let type = fields.removeFirst()
            let size = Int(fields.removeFirst())
            guard size <= fields.count else { return nil }
            defer { fields = fields.dropFirst(size) }
            let base = fields.startIndex
            let offset: Int
            switch (type, size) {
            case (0x8A, 7): offset = base
            // Apple proximity pairing, subtype 02 (Apple TV Remote).
            case (0x07, 13) where fields.first == 0x02: offset = base + 1
            default: continue
            }
            let product = Int(fields[offset]) | (Int(fields[offset + 1]) << 8)
            guard let model = RemoteModel(rawValue: product), model.hasClickpad == (type == 0x07) else { return nil }
            self.model = model
            self.addressSuffix = model.hasClickpad
                ? String(format: "%02X:%02X", fields[base + 8], fields[base + 9]) : nil
            return
        }
        return nil
    }
}
