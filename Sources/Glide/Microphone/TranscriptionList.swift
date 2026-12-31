import AppKit
import SwiftUI

struct TranscriptionList: View {
    @ObservedObject var history: TranscriptionHistory
    let liveText: String
    @State private var copied: UUID?
    @State private var deleting: TranscriptionHistory.Entry?
    @State private var copyFailed = false

    var body: some View {
        VStack(spacing: 0) {
            if let error = history.error {
                Label(error, systemImage: "exclamationmark.triangle").padding(10)
            }
            if !liveText.isEmpty {
                LiveTranscript(text: liveText)
                Divider()
            }
            if history.entries.isEmpty {
                if liveText.isEmpty {
                    ContentUnavailableView("No Transcriptions", systemImage: "text.quote")
                }
                Spacer(minLength: 0)
            } else {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(history.entries) { entry in
                            if entry.id != history.entries.first?.id { Divider() }
                            HStack(alignment: .top, spacing: 12) {
                                Text(verbatim: entry.text)
                                    .textSelection(.enabled)
                                    .lineSpacing(2)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                Button("Copy transcription", systemImage: copied == entry.id ? "checkmark" : "doc.on.doc") {
                                    copy(entry)
                                }
                                .labelStyle(.iconOnly)
                                .buttonStyle(.borderless)
                                .help("Copy transcription")
                            }
                            .padding(.vertical, 13)
                            .contentShape(Rectangle())
                            .help(entry.date.formatted())
                            .contextMenu {
                                Button("Copy", systemImage: "doc.on.doc") { copy(entry) }
                                Button("Delete…", systemImage: "trash", role: .destructive) { deleting = entry }
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 13))
        .task(id: copied) {
            guard copied != nil else { return }
            do { try await Task.sleep(for: .seconds(1.3)) } catch { return }
            copied = nil
        }
        .alert(item: $deleting) { entry in
            Alert(title: Text("Delete this transcription?"),
                  primaryButton: .destructive(Text("Delete")) { history.remove(entry) }, secondaryButton: .cancel())
        }
        .alert("Couldn’t copy transcription", isPresented: $copyFailed) {}
    }

    private func copy(_ entry: TranscriptionHistory.Entry) {
        if Self.copy(entry, to: .general) { copied = entry.id }
        else { copyFailed = true }
    }

    static func copy(_ entry: TranscriptionHistory.Entry, to board: NSPasteboard) -> Bool {
        board.clearContents()
        return board.setString(entry.text, forType: .string)
    }
}

struct LiveTranscript: View {
    let text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: "waveform").foregroundStyle(.tint)
            Text(verbatim: text)
                .frame(maxWidth: .infinity, alignment: .leading)
                .lineLimit(4)
                .truncationMode(.head)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 13)
        .accessibilityElement(children: .combine)
    }
}

struct LiveTranscriptOverlay: View {
    @ObservedObject var microphone: SiriMicrophone

    var body: some View {
        if !microphone.liveTranscript.isEmpty {
            LiveTranscript(text: microphone.liveTranscript)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 13))
                .shadow(color: .black.opacity(0.12), radius: 6, y: 2)
                .allowsHitTesting(false)
        }
    }
}
