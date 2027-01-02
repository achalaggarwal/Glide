import AppKit

/// Pasteboard IPC is synchronous and can hang even when asking for the
/// generation. Never wait for it on the input loop or queue up stale copies.
final class ClipboardWriter {
    static let shared = ClipboardWriter()

    private struct Request {
        let deadline: DispatchTime
        let expiry: DispatchWorkItem
        let text: String
        let pasteID: UUID?
        let allowed: () -> Bool
        let completion: (Bool) -> Void
    }

    private let queue = DispatchQueue(label: "Glide.Clipboard", qos: .userInitiated)
    private let board: () -> NSPasteboard
    private let timeout: DispatchTimeInterval
    // Main thread only. A timeout discards the request, but the worker stays
    // busy until the outstanding system call actually returns.
    private(set) var busy = false
    private var pending: Request?

    init(timeout: DispatchTimeInterval = .seconds(1), board: @escaping () -> NSPasteboard = { .general }) {
        self.timeout = timeout
        self.board = board
    }

    func write(_ text: String, pasteID: UUID? = nil, allowed: @escaping () -> Bool = { true },
               completion: @escaping (Bool) -> Void) {
        dispatchPrecondition(condition: .onQueue(.main))
        guard !busy else { completion(false); return }
        let deadline = DispatchTime.now() + timeout
        let expiry = DispatchWorkItem { [weak self] in self?.resolve(false) }
        busy = true
        pending = Request(deadline: deadline, expiry: expiry, text: text, pasteID: pasteID,
                          allowed: allowed, completion: completion)
        DispatchQueue.main.asyncAfter(deadline: deadline, execute: expiry)
        queue.async {
            // Check responsiveness without requesting any clipboard contents.
            let generation = self.board().changeCount
            DispatchQueue.main.async { self.prepareWrite(after: generation) }
        }
    }

    func cancel() {
        dispatchPrecondition(condition: .onQueue(.main))
        pending?.expiry.cancel()
        pending = nil
    }

    func cancelPaste(_ id: UUID) {
        dispatchPrecondition(condition: .onQueue(.main))
        if pending?.pasteID == id { resolve(false) }
    }

    private func prepareWrite(after generation: Int) {
        guard let request = pending, request.allowed(), .now() < request.deadline else {
            finish(false)
            return
        }
        queue.async { [text = request.text, localOnly = request.pasteID != nil,
                       deadline = request.deadline, expiry = request.expiry] in
            let board = self.board()
            // Abort if another app copied in the meantime. Supply the data
            // immediately so Glide never owes a lazy pasteboard response.
            var written: Int?
            if board.changeCount == generation, !expiry.isCancelled, .now() < deadline {
                let count = board.prepareForNewContents(with: localOnly ? .currentHostOnly : [])
                if !expiry.isCancelled, .now() < deadline, board.setString(text, forType: .string) {
                    written = count
                }
            }
            DispatchQueue.main.async { [written] in self.verify(written) }
        }
    }

    private func verify(_ generation: Int?) {
        guard let generation, let request = pending, .now() < request.deadline,
              request.allowed() else { finish(false); return }
        // The keyboard-owner lookup above can take time. Recheck the
        // generation afterwards so we don't paste a newer copy.
        queue.async { [deadline = request.deadline] in
            let unchanged = self.board().changeCount == generation
            DispatchQueue.main.async { self.finish(unchanged && .now() < deadline) }
        }
    }

    private func finish(_ success: Bool) {
        busy = false
        resolve(success)
    }

    private func resolve(_ success: Bool) {
        let request = pending
        cancel()
        request?.completion(success)
    }
}
