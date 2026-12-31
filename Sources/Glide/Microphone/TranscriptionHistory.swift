import Combine
import Foundation

/// Main-thread store for finished dictations. Each entry is independent so
/// saving or deleting one never rewrites the rest of the user's history.
final class TranscriptionHistory: ObservableObject {
    struct Entry: Identifiable, Codable, Equatable {
        let id: UUID
        let date: Date
        let text: String
    }

    @Published private(set) var entries: [Entry] = []
    @Published private(set) var error: String?
    private let directory: URL
    private let files = FileManager.default

    init(directory: URL = URL.applicationSupportDirectory.appending(path: GlideApp.title + "/Transcriptions")) {
        self.directory = directory
        guard files.fileExists(atPath: directory.path) else { return }
        do {
            try checkDirectory()
            let urls = try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isRegularFileKey],
                                                     options: .skipsHiddenFiles)
            let decoder = JSONDecoder()
            var saved: [Entry] = []
            for url in urls where url.pathExtension == "json" {
                guard let id = UUID(uuidString: url.deletingPathExtension().lastPathComponent) else { continue }
                guard (try? url.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true,
                      let data = try? Data(contentsOf: url),
                      let entry = try? decoder.decode(Entry.self, from: data), entry.id == id else {
                    error = "Some transcriptions couldn’t be read"
                    continue
                }
                saved.append(entry)
            }
            entries = saved.sorted { $0.date > $1.date }
        } catch {
            self.error = "Couldn’t open transcriptions"
        }
    }

    func record(_ text: String) {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        let entry = Entry(id: UUID(), date: Date(), text: text)
        do {
            try files.createDirectory(at: directory, withIntermediateDirectories: true,
                                      attributes: [.posixPermissions: 0o700])
            try checkDirectory()
            // Publish only a complete, private file via a same-directory rename.
            let staging = directory.appending(path: ".\(entry.id).tmp")
            defer { try? files.removeItem(at: staging) }
            let data = try JSONEncoder().encode(entry)
            guard files.createFile(atPath: staging.path, contents: data, attributes: [.posixPermissions: 0o600])
            else { throw CocoaError(.fileWriteUnknown) }
            try files.moveItem(at: staging, to: file(for: entry))
            entries.insert(entry, at: 0)
            error = nil
        } catch {
            self.error = "Couldn’t save transcription"
        }
    }

    func remove(_ entry: Entry) {
        guard let index = entries.firstIndex(where: { $0.id == entry.id }) else { return }
        do {
            try checkDirectory()
            let url = file(for: entry)
            guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true
            else { throw CocoaError(.fileWriteUnknown) }
            try files.removeItem(at: url)
            entries.remove(at: index)
            error = nil
        } catch {
            self.error = "Couldn’t delete transcription"
        }
    }

    private func file(for entry: Entry) -> URL {
        directory.appending(path: entry.id.uuidString + ".json")
    }

    private func checkDirectory() throws {
        let attributes = try files.attributesOfItem(atPath: directory.path)
        guard attributes[.type] as? FileAttributeType == .typeDirectory else { throw CocoaError(.fileReadUnknown) }
        if attributes[.posixPermissions] as? Int != 0o700 {
            try files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        }
    }
}
