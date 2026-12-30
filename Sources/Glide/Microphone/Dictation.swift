import Foundation

/// Owned by one Siri hold on the main run loop. Cancellation drops the
/// target and makes any queued recognition result ineligible for delivery.
final class DictationPress {
    let target: DictationTarget
    var samples: [Int16] = []
    var result: Result<String, Error>?
    var stream: DictationStreaming?
    private(set) var received = 0
    private(set) var didInsert = false
    var pendingText = ""

    init(target: DictationTarget) { self.target = target }

    func append(_ frame: [Int16]) -> Bool {
        guard frame.count <= 60 * 16_000 - received else { return false }
        received += frame.count
        samples.append(contentsOf: frame)
        return true
    }

    func insert(_ text: String) -> Bool {
        guard target.insert(text, separate: didInsert) else { return false }
        didInsert = true
        return true
    }
}

struct DictationEngine {
    let available: () -> Bool
    let capture: () -> DictationTarget?
    var makeStream: (() -> DictationStreaming)? = nil
    let transcribe: ([Int16], @escaping (Result<String, Error>) -> Void) -> Void

    static func local(model: TinyASR = TinyASR()) -> Self {
        let queue = DispatchQueue(label: "Glide.TinyASR", qos: .userInitiated)
        return Self(available: { TinyASR.available }, capture: DictationTarget.capture,
                    makeStream: { LocalDictationStream(model: model, queue: queue) }) { samples, complete in
            queue.async {
                let result = Result { try model.transcribe(samples) }
                DispatchQueue.main.async { complete(result) }
            }
        }
    }
}

protocol DictationStreaming: AnyObject {
    func submit(_ samples: [Int16], final: Bool, completion: @escaping (Result<String, Error>) -> Void)
}

/// The same serial queue owns the shared model for both streaming and holds.
/// Cancellation releases the press, so queued chunks can be skipped entirely.
private final class LocalDictationStream: DictationStreaming {
    private let model: TinyASR
    private let queue: DispatchQueue
    private var session: TinyASR.Stream?

    init(model: TinyASR, queue: DispatchQueue) {
        self.model = model
        self.queue = queue
    }

    func submit(_ samples: [Int16], final: Bool, completion: @escaping (Result<String, Error>) -> Void) {
        queue.async { [weak self] in
            guard let self else { return }
            let result = Result {
                let stream = try self.session ?? self.model.makeStream()
                self.session = stream
                let text = try stream.push(samples)
                guard final else { return text }
                return try [text, stream.finish()].filter { !$0.isEmpty }.joined(separator: " ")
            }
            if !final, case .success("") = result { return }
            DispatchQueue.main.async { completion(result) }
        }
    }
}
