import Foundation
#if GLIDE_TINYASR
import CTinyASR
#endif

/// Use one serial background queue per recognizer. Only the model survives a hold.
final class TinyASR {
    private enum Failure: Error { case unavailable, modelLoad, recognition }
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

        private(set) var text = ""

        mutating func append(_ data: Data) throws {
            let words = try JSONDecoder().decode([Word].self, from: data)
            for word in words where !word.text.isEmpty {
                if !text.isEmpty && word.join != true { text.append(" ") }
                text.append(word.text)
            }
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
        return loaded
    }
    #endif

    /// One hold of 16 kHz mono PCM. File mode runs full-context recognition entirely in memory.
    func transcribe(_ pcm: [Int16]) throws -> String {
        #if GLIDE_TINYASR
        let model = try loadModel()
        guard pcm.contains(where: { $0 != 0 }) else { return "" }
        guard let file = tinyasr_file_new(model, "en", 0, nil, 0) else { throw Failure.recognition }
        defer { tinyasr_file_free(file) }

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
        return transcript.text.trimmingCharacters(in: .whitespacesAndNewlines)
        #else
        throw Failure.unavailable
        #endif
    }
}
