import Foundation
#if GLIDE_TINYASR
import CTinyASR
import OSLog
#endif

/// Use one serial background queue per recognizer. Only the model survives a hold.
final class TinyASR {
    private enum Failure: Error { case unavailable, modelLoad, recognition, finished }
    private static let modelName = "en-ru-uk.tzf"
    private static let vadName = "silero_vad.onnx"
    private static let bundledDirectory = Bundle.main.resourceURL?.appendingPathComponent("TinyASR")
    private let directory: URL?

    init(directory: URL? = TinyASR.bundledDirectory) {
        self.directory = directory
    }

    // Signed bundle contents are fixed for this launch. Do not stat files
    // on every waveform update in the microphone panel.
    static let available: Bool = {
        #if GLIDE_TINYASR
        guard let directory = bundledDirectory else { return false }
        return [modelName, vadName].allSatisfy {
            FileManager.default.isReadableFile(atPath: directory.appendingPathComponent($0).path)
        }
        #else
        return false
        #endif
    }()

    struct Transcript {
        private struct Word: Decodable {
            let text: String
            let join: Bool?
        }

        private struct Event: Decodable {
            enum Kind: String, Decodable { case commit, partial, eou }
            let type: Kind
            let words: [Word]?
            let open: [Word]?
            let tail: [Word]?
        }

        private(set) var text = ""

        mutating func append(_ data: Data) throws {
            append(try JSONDecoder().decode([Word].self, from: data))
        }

        private mutating func append(_ words: [Word]) {
            for word in words where !word.text.isEmpty {
                if !text.isEmpty && word.join != true { text.append(" ") }
                text.append(word.text)
            }
        }

        // Only a commit is irrevocable. A pause can be followed by more
        // speech and each partial supersedes the entire previous partial.
        static func committed(_ data: Data, preview: (String) -> Void = { _ in }) throws -> String {
            let events = try JSONDecoder().decode([Event].self, from: data)
            var delta = Transcript()
            var drafts: [String] = []
            for event in events {
                switch event.type {
                case .commit:
                    guard let words = event.words else { throw Failure.recognition }
                    delta.append(words)
                    drafts.append("")
                case .partial:
                    guard let open = event.open, let tail = event.tail else { throw Failure.recognition }
                    // The native decoder already excludes committed words from
                    // both arrays. Preserve joins across their boundary.
                    var draft = Transcript()
                    draft.append(open)
                    draft.append(tail)
                    drafts.append(draft.text.trimmingCharacters(in: .whitespacesAndNewlines))
                case .eou: break
                }
            }
            // Publish only after validating the entire native batch.
            drafts.forEach(preview)
            return delta.text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    #if GLIDE_TINYASR
    private var model: OpaquePointer?

    deinit {
        if let model { tinyasr_free(model) }
    }

    private func loadModel() throws -> OpaquePointer {
        if let model { return model }
        guard let directory else { throw Failure.unavailable }
        let asr = directory.appendingPathComponent(Self.modelName)
        let vad = directory.appendingPathComponent(Self.vadName)
        guard let loaded = tinyasr_load_file(asr.path, vad.path, nil, 0) else { throw Failure.modelLoad }
        tinyasr_set_threads(loaded, 4)
        model = loaded
        SiriMicrophone.log.info("TinyASR model loaded")
        return loaded
    }
    #endif

    /// Load speech and voice activity models only. Each Siri press still
    /// creates a separate session with the current keywords.
    func preload() {
        #if GLIDE_TINYASR
        do { _ = try loadModel() }
        catch { SiriMicrophone.log.error("TinyASR preload failed. Will retry on dictation.") }
        #endif
    }

    // TinyASR pairs adjacent words in its highest-priority source, even across
    // newlines. A standalone punctuation token keeps separate names apart.
    static func keywordContext(_ keywords: String) -> String {
        DictationSettings(keywords: keywords).keywordEntries.joined(separator: " / ")
    }

    func makeStream(keywords: String = "") throws -> Stream {
        try Stream(owner: self, context: Self.keywordContext(keywords))
    }

    private static let shortLimit = 2 * 16_000

    /// The native decoder can return no words for a short utterance right
    /// against a buffer boundary. Retry just that case once, in memory.
    /// Zero samples provide context without keeping the mic open after release.
    private func retryShort(_ pcm: [Int16], context: String) throws -> String {
        guard (3_200...Self.shortLimit).contains(pcm.count),
              pcm.contains(where: { abs(Int($0)) > 64 }) else { return "" }
        var padded = [Int16](repeating: 0, count: 3_200)
        padded.append(contentsOf: pcm.drop(while: { $0 == 0 }))
        padded.append(contentsOf: repeatElement(0, count: 8_000))
        let retry = try Stream(owner: self, context: context, allowRetry: false)
        let words = try [retry.push(padded), retry.finish()].filter { !$0.isEmpty }.joined(separator: " ")
        #if GLIDE_TINYASR
        if !words.isEmpty { SiriMicrophone.log.info("Short utterance recovered") }
        #endif
        return words
    }

    /// One session per hold. Dropping a cancelled stream frees it without flushing speech.
    final class Stream {
        // The native session borrows the model until tinyasr_session_free.
        private let owner: TinyASR
        private let context: String
        #if GLIDE_TINYASR
        private var session: OpaquePointer?
        #endif

        private var retryAudio: [Int16]?

        fileprivate init(owner: TinyASR, context: String, allowRetry: Bool = true) throws {
            self.owner = owner
            self.context = context
            retryAudio = allowRetry ? [] : nil
            #if GLIDE_TINYASR
            let model = try owner.loadModel()
            guard let session = tinyasr_session_new(model, "en", nil, 0, 0, nil, 0) else {
                throw Failure.recognition
            }
            if !context.isEmpty { tinyasr_session_set_context(session, context, nil, nil, 0) }
            self.session = session
            #else
            throw Failure.unavailable
            #endif
        }

        #if GLIDE_TINYASR
        deinit {
            if let session { tinyasr_session_free(session) }
        }

        private func committed(_ json: UnsafePointer<CChar>?, preview: (String) -> Void = { _ in }) throws -> String {
            guard let json else { throw Failure.recognition }
            return try Transcript.committed(Data(bytes: json, count: strlen(json)), preview: preview)
        }
        #endif

        func push(_ pcm: [Int16], preview: (String) -> Void = { _ in }) throws -> String {
            #if GLIDE_TINYASR
            guard let session else { throw Failure.finished }
            guard !pcm.isEmpty else { return "" }
            // Silent frames let the end-of-turn detector finalize a phrase.
            let samples = pcm.map { Float($0) / 32_768 }
            let words = try committed(tinyasr_session_push(session, samples, samples.count), preview: preview)
            // Never repeat a committed phrase, even when finish is empty.
            if !words.isEmpty || (retryAudio?.count ?? 0) + pcm.count > TinyASR.shortLimit {
                retryAudio = nil
            } else {
                retryAudio?.append(contentsOf: pcm)
            }
            return words
            #else
            throw Failure.unavailable
            #endif
        }

        func finish() throws -> String {
            #if GLIDE_TINYASR
            guard let session else { throw Failure.finished }
            self.session = nil
            defer {
                tinyasr_session_free(session)
                retryAudio = nil
            }
            let words = try committed(tinyasr_session_finish(session))
            if words.isEmpty, let retryAudio { return try owner.retryShort(retryAudio, context: context) }
            return words
            #else
            throw Failure.unavailable
            #endif
        }
    }

    /// One hold of 16 kHz mono PCM. File mode runs full-context recognition entirely in memory.
    func transcribe(_ pcm: [Int16], keywords: String = "") throws -> String {
        #if GLIDE_TINYASR
        let model = try loadModel()
        guard pcm.contains(where: { $0 != 0 }) else { return "" }
        guard let file = tinyasr_file_new(model, "en", 0, nil, 0) else { throw Failure.recognition }
        defer { tinyasr_file_free(file) }
        let context = Self.keywordContext(keywords)
        if !context.isEmpty { tinyasr_file_set_context(file, context, nil, nil, 0) }

        var transcript = Transcript()
        func drain() throws {
            while let json = tinyasr_file_next(file) {
                // The native buffer is valid only until the next call.
                try transcript.append(Data(bytes: json, count: strlen(json)))
            }
        }

        let chunkSize = 16_000
        for start in stride(from: 0, to: pcm.count, by: chunkSize) {
            let samples = pcm[start..<min(start + chunkSize, pcm.count)].map { Float($0) / 32_768 }
            tinyasr_file_push(file, samples, samples.count)
            try drain()
        }
        tinyasr_file_finish(file)
        try drain()
        let words = transcript.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return words.isEmpty ? try retryShort(pcm, context: context) : words
        #else
        throw Failure.unavailable
        #endif
    }
}
