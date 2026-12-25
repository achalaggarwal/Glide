import AVFAudio

/// Decode consecutive raw mono Opus packets on one queue. Start fresh on each hold.
final class RemoteOpusDecoder {
    private let converter: AVAudioConverter
    private let input: AVAudioCompressedBuffer
    private let output: AVAudioPCMBuffer
    private var firstPacket = true

    init?() {
        var stream = AudioStreamBasicDescription()
        stream.mFormatID = kAudioFormatOpus
        stream.mSampleRate = 16_000
        stream.mChannelsPerFrame = 1
        stream.mFramesPerPacket = 320
        guard let opus = AVAudioFormat(streamDescription: &stream),
              let pcm = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000,
                                      channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: opus, to: pcm),
              let output = AVAudioPCMBuffer(pcmFormat: pcm, frameCapacity: 320) else { return nil }
        self.converter = converter
        self.output = output
        // One TOC byte and a single frame of at most 1275 bytes (RFC 6716 §3.2).
        input = AVAudioCompressedBuffer(format: opus, packetCapacity: 1, maximumPacketSize: 1276)
    }

    func decode(_ packet: Data) -> [Int16]? {
        // Only single-frame, 20 ms mono packets. Reject the wrong duration
        // before it can leave residual samples queued for the next call.
        guard packet.count > 1, packet.count <= input.maximumPacketSize,
              let toc = packet.first, toc & 7 == 0,
              let description = input.packetDescriptions else { return nil }
        switch toc >> 3 {
        case 1, 5, 9, 13, 15, 19, 23, 27, 31: break
        default: return nil
        }
        packet.copyBytes(to: input.data.assumingMemoryBound(to: UInt8.self), count: packet.count)
        input.byteLength = UInt32(packet.count)
        input.packetCount = 1
        description.pointee = AudioStreamPacketDescription(mStartOffset: 0, mVariableFramesInPacket: 320,
                                                          mDataByteSize: input.byteLength)
        output.frameLength = 0
        var supplied = false
        let result = converter.convert(to: output, error: nil) { [input] _, status in
            guard !supplied else { status.pointee = .noDataNow; return nil }
            supplied = true
            status.pointee = .haveData
            return input
        }
        // Apple's decoder can withhold 2.5 ms on its first packet. Pad only
        // that initial delay with silence, never repeat or flush a packet.
        let priming = firstPacket && result == .inputRanDry && output.frameLength == 280
        guard supplied, priming || (result == .haveData && output.frameLength == 320),
              let samples = output.int16ChannelData else {
            converter.reset()
            firstPacket = true
            return nil
        }
        firstPacket = false
        let pcm = UnsafeBufferPointer(start: samples[0], count: Int(output.frameLength))
        return priming ? Array(repeating: 0, count: 40) + pcm : Array(pcm)
    }
}
