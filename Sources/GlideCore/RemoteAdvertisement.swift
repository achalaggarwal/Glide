import Foundation

/// The Apple proximity pairing record carries the hardware product ID even
/// when the peripheral has no name. Never match on a name or signal alone.
public struct RemoteAdvertisement: Equatable {
    public let model: RemoteModel
    public let addressSuffix: String?
    private let pairingAddress: Data?

    /// Match a clickpad remote across changing peripheral identifiers during pairing.
    public func hasSamePairingIdentity(as other: RemoteAdvertisement) -> Bool {
        guard let pairingAddress else { return false }
        return model == other.model && pairingAddress == other.pairingAddress
    }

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
            if model.hasClickpad {
                let address = fields[(base + 4)..<(base + 10)]
                pairingAddress = address.allSatisfy { $0 == 0 } || address.allSatisfy { $0 == 0xFF }
                    ? nil : Data(address)
            } else {
                pairingAddress = nil
            }
            addressSuffix = pairingAddress.map { String(format: "%02X:%02X", $0[4], $0[5]) }
            return
        }
        return nil
    }
}
