import AppKit
import Combine
import SwiftUI

/// One click-through panel per hold. Showing a normal window would activate
/// Glide and invalidate the application that should receive Paste.
@MainActor
final class DictationOverlay {
    private var observation: AnyCancellable?
    private var panel: DictationPanel?
    private var dismissal: Task<Void, Never>?

    init(microphone: SiriMicrophone) {
        // @Published fires before assignment. Read the entire state after
        // this turn so release, cleanup and failure updates stay together.
        observation = microphone.$isDictating
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak microphone] _ in
                guard let self, let microphone else { return }
                if microphone.isDictating {
                    show(microphone)
                } else if panel != nil, case .failed = microphone.status {
                    dismissal = Task { [weak self] in
                        do { try await Task.sleep(for: .seconds(2)) } catch { return }
                        self?.dismiss()
                    }
                } else {
                    dismiss()
                }
            }
    }

    private func show(_ microphone: SiriMicrophone) {
        dismiss()
        // Pick a screen once, so moving the pointer while talking never
        // makes the words jump between displays. No field inspection needed.
        let pointer = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) ?? NSScreen.main else { return }
        let panel = DictationPanel(visibleFrame: screen.visibleFrame)
        let host = NSHostingView(rootView: DictationIndicator(microphone: microphone))
        host.sizingOptions = []
        panel.contentView = host
        self.panel = panel
        panel.orderFrontRegardless()
    }

    func dismiss() {
        dismissal?.cancel()
        dismissal = nil
        panel?.orderOut(nil)
        panel = nil
    }
}

final class DictationPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(visibleFrame: NSRect) {
        let width = min(560, visibleFrame.width)
        let height = min(152, visibleFrame.height)
        let bounds = NSRect(x: visibleFrame.midX - width / 2,
                            y: visibleFrame.minY + min(16, visibleFrame.height - height),
                            width: width, height: height)
        super.init(contentRect: bounds, styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: true)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        ignoresMouseEvents = true
        hidesOnDeactivate = false
        isExcludedFromWindowsMenu = true
        animationBehavior = .none
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
    }
}

private struct DictationIndicator: View {
    @ObservedObject var microphone: SiriMicrophone

    var body: some View {
        TranscriptBubble(status: microphone.status, text: microphone.liveTranscript,
                         levels: Array(microphone.levels.suffix(7)))
    }
}

struct TranscriptBubble: View {
    let status: SiriMicrophone.Status
    let text: String
    let levels: [Double]

    var label: String {
        switch status {
        case .starting: "Starting…"
        case .live: text.isEmpty ? "Listening…" : text
        case .transcribing: text.isEmpty ? "Transcribing…" : text
        case .failed(let message): message
        case .idle: ""
        }
    }

    var body: some View {
        if status != .idle {
            HStack(spacing: 13) {
                activity.frame(width: 26, height: 24)
                Text(verbatim: label)
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(.white)
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxHeight: 68, alignment: .bottom)
                    .fixedSize(horizontal: false, vertical: true)
                    .clipped()
                    .layoutPriority(1)
            }
            .padding(.horizontal, 19)
            .padding(.vertical, 14)
            .background(Color(white: 0.10, opacity: 0.96), in: RoundedRectangle(cornerRadius: 24))
            .overlay(RoundedRectangle(cornerRadius: 24).strokeBorder(.white.opacity(0.16)))
            .shadow(color: .black.opacity(0.25), radius: 10, y: 4)
            .environment(\.colorScheme, .dark)
            .accessibilityElement(children: .combine)
            .padding(22)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        }
    }

    @ViewBuilder private var activity: some View {
        switch status {
        case .live:
            HStack(spacing: 2) {
                ForEach(0..<7, id: \.self) { index in
                    let amplitude = levels.indices.contains(index) ? levels[index] : 0
                    let envelope = 1 - Double(abs(index - 3)) * 0.18
                    Capsule().fill(.mint)
                        .frame(width: 2, height: 3 + 21 * envelope * amplitude)
                }
            }
            .accessibilityHidden(true)
        case .failed:
            Image(systemName: "exclamationmark.circle.fill").foregroundStyle(.orange)
        case .starting, .transcribing:
            ProgressView().controlSize(.small)
        case .idle:
            EmptyView()
        }
    }
}
