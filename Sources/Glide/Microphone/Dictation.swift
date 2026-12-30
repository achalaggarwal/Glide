import Foundation

/// Owned by one Siri hold on the main run loop. Cancellation drops the
/// target and makes any queued recognition result ineligible for delivery.
final class DictationPress {
    let target: DictationTarget
    var samples: [Int16] = []
    var result: Result<String, Error>?

    init(target: DictationTarget) { self.target = target }

    func append(_ frame: [Int16]) -> Bool {
        guard frame.count <= 60 * 16_000 - samples.count else { return false }
        samples.append(contentsOf: frame)
        return true
    }
}

struct DictationEngine {
    let available: () -> Bool
    let capture: () -> DictationTarget?
    let transcribe: ([Int16], @escaping (Result<String, Error>) -> Void) -> Void

    static func local(model: TinyASR = TinyASR()) -> Self {
        let queue = DispatchQueue(label: "Glide.TinyASR", qos: .userInitiated)
        return Self(available: { TinyASR.available }, capture: DictationTarget.capture) { samples, complete in
            queue.async {
                let result = Result { try model.transcribe(samples) }
                DispatchQueue.main.async { complete(result) }
            }
        }
    }
}
