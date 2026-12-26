import Foundation
import speex

/// Stateful Speex wideband decoder for one first-generation voice stream.
/// Feed its frames in order from one queue and recreate it on the next hold.
final class SpeexDecoder {
    private let state: UnsafeMutableRawPointer
    private var bits = SpeexBits()

    init?() {
        guard let mode = speex_lib_get_mode(SPEEX_MODEID_WB),
              let decoder = speex_decoder_init(mode) else { return nil }
        state = decoder
        speex_bits_init(&bits)
        var size: Int32 = 0
        guard bits.chars != nil,
              speex_decoder_ctl(state, SPEEX_GET_FRAME_SIZE, &size) == 0,
              size == 320 else { return nil }
    }

    deinit {
        speex_bits_destroy(&bits)
        speex_decoder_destroy(state)
    }

    /// One raw 20 ms frame in, 16 kHz mono PCM out. Reject other Speex
    /// modes before they change the decoder's history.
    func decode(_ packet: Data) -> [Int16]? {
        guard packet.count == 70 else { return nil }
        return packet.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            // Quality 8 starts with narrowband mode 6 (364 bits), then
            // wideband mode 3 (192 bits) at the low nibble of byte 45.
            guard bytes[0] & 0xf8 == 0x30, bytes[45] & 0x0f == 0x0b else { return nil }
            speex_bits_read_from(&bits, bytes.bindMemory(to: CChar.self).baseAddress, 70)
            var samples = [Int16](repeating: 0, count: 320)
            guard speex_decode_int(state, &bits, &samples) == 0,
                  speex_bits_remaining(&bits) == 4 else { return nil }
            return samples
        }
    }
}
