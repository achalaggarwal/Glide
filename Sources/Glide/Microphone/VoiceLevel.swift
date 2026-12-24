import Foundation

/// One meter per hold. Each update represents 20 ms of 16 kHz mono PCM.
struct VoiceLevel {
    private var level = 0.0

    mutating func update(_ samples: [Int16]) -> Double {
        var energy = 0.0
        for sample in samples {
            let value = Double(sample)
            energy += value * value
        }

        // Map RMS from −60 to 0 dBFS. Treat an empty frame as silence.
        let power = energy / (Double(max(1, samples.count)) * 32768 * 32768)
        let decibels = power > 0 ? 10 * log10(power) : -60
        let target = max(0, min(1, 1 + decibels / 60))

        // At 50 frames/s these weights give an 8 ms attack and 115 ms release.
        level += (target - level) * (target > level ? 0.92 : 0.16)
        if target == 0 && level < 0.001 { level = 0 }
        return level
    }
}
