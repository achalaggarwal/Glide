import Foundation

/// One Siri session. Recognition can finish even when the original app
/// can no longer receive Paste. Only committed words enter history.
final class DictationPress {
    var target: DictationTarget?
    let settings: DictationSettings
    var samples: [Int16] = []
    var result: Result<String, Error>?
    var stream: DictationStreaming?
    private(set) var received = 0
    private(set) var text = ""
    private(set) var pendingText = ""
    private var didInsert = false
    var draft = ""
    var preview: String { [text, settings.formatted(draft)].filter { !$0.isEmpty }.joined(separator: " ") }

    init(target: DictationTarget?, settings: DictationSettings) {
        self.target = target
        self.settings = settings
    }

    func append(_ frame: [Int16]) -> Bool {
        guard frame.count <= 60 * 16_000 - received else { return false }
        received += frame.count
        samples.append(contentsOf: frame)
        return true
    }

    func commit(_ phrase: String) {
        let line = settings.formatted(phrase)
        guard !line.isEmpty else { return }
        text += (text.isEmpty ? "" : " ") + line
        pendingText += (pendingText.isEmpty ? "" : " ") + line
    }

    func deliver() -> Bool {
        guard !pendingText.isEmpty else { return didInsert }
        guard target?.insert(pendingText, separate: didInsert && !settings.trailingSpace,
                             trailingSpace: settings.trailingSpace) == true else {
            target = nil
            return false
        }
        pendingText = ""
        didInsert = true
        return true
    }
}

struct DictationEngine {
    let available: () -> Bool
    let capture: () -> DictationTarget?
    var makeStream: ((String) -> DictationStreaming)? = nil
    let transcribe: ([Int16], String, @escaping (Result<String, Error>) -> Void) -> Void

    static func local(model: TinyASR = TinyASR()) -> Self {
        let queue = DispatchQueue(label: "Glide.TinyASR", qos: .userInitiated)
        return Self(available: { TinyASR.available }, capture: DictationTarget.capture,
                    makeStream: { LocalDictationStream(model: model, queue: queue, keywords: $0) }) {
            samples, keywords, complete in
            queue.async {
                let result = Result { try model.transcribe(samples, keywords: keywords) }
                DispatchQueue.main.async { complete(result) }
            }
        }
    }
}

protocol DictationStreaming: AnyObject {
    /// Replace the uncommitted suffix on the main thread. Only submit's
    /// completion can deliver text for insertion.
    var preview: ((String) -> Void)? { get set }
    func submit(_ samples: [Int16], final: Bool, completion: @escaping (Result<String, Error>) -> Void)
}

/// The same serial queue owns the shared model for both streaming and holds.
/// Cancellation releases the press, so queued chunks can be skipped entirely.
private final class LocalDictationStream: DictationStreaming {
    private let model: TinyASR
    private let queue: DispatchQueue
    private let keywords: String
    private var session: TinyASR.Stream?
    // Read and written only on the main thread.
    var preview: ((String) -> Void)?
    private var visibleDraft = ""

    init(model: TinyASR, queue: DispatchQueue, keywords: String) {
        self.keywords = keywords
        self.model = model
        self.queue = queue
    }

    func submit(_ samples: [Int16], final: Bool, completion: @escaping (Result<String, Error>) -> Void) {
        queue.async { [weak self] in
            guard let self else { return }
            var drafts: [String] = []
            let result = Result {
                let stream = try self.session ?? self.model.makeStream(keywords: self.keywords)
                self.session = stream
                let text = try stream.push(samples) { drafts.append($0) }
                guard final else { return text }
                return try [text, stream.finish()].filter { !$0.isEmpty }.joined(separator: " ")
            }
            if final { drafts = [""] }
            if case .failure = result { drafts = [""] }
            let notify: Bool
            if !final, case .success("") = result { notify = false } else { notify = true }
            guard notify || !drafts.isEmpty else { return }
            DispatchQueue.main.async { [weak self, drafts] in
                guard let self else { return }
                for draft in drafts where draft != self.visibleDraft {
                    self.visibleDraft = draft
                    self.preview?(draft)
                }
                if notify { completion(result) }
            }
        }
    }
}
