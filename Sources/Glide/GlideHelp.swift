import AppKit
import SwiftUI

struct GlideHelp: View {
    static let missionControlPath = "/System/Applications/Mission Control.app"
    @State private var copied = false

    static func copyMissionControlPath(to board: NSPasteboard) -> Bool {
        board.clearContents()
        return board.setString(missionControlPath, forType: .string)
    }

    // Keep the reference available while a button's assignment sheet is open.
    @MainActor
    static func makePanel(beside settings: NSWindow) -> NSPanel {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 436, height: 566),
                            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        panel.title = "Glide Help"
        panel.isReleasedWhenClosed = false
        panel.worksWhenModal = true
        let view = NSHostingView(rootView: GlideHelp())
        view.sizingOptions = []
        panel.contentView = view
        panel.contentMinSize = NSSize(width: 420, height: 300)
        panel.center()
        if settings.isVisible, let screen = settings.screen {
            let frame = settings.frame
            let bounds = screen.visibleFrame
            let x = bounds.maxX - frame.maxX >= frame.minX - bounds.minX
                ? min(frame.maxX + 12, bounds.maxX - panel.frame.width)
                : max(frame.minX - panel.frame.width - 12, bounds.minX)
            panel.setFrameTopLeftPoint(NSPoint(x: x, y: frame.maxY))
        }
        panel.setFrameAutosaveName("GlideHelp")
        return panel
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Keyboard shortcuts").font(.title2.bold())
                        Text("Choose **Keyboard shortcut** for a press, hold or swipe. Pick a preset, click **Record** or open **Edit keys** to choose a key and its left (**L**) or right (**R**) modifiers. Click **Save**.")
                    }
                    VStack(spacing: 0) {
                        ForEach(ShortcutPreset.all) { preset in
                            if preset.id != ShortcutPreset.all.first?.id { Divider() }
                            shortcut(preset)
                        }
                    }
                    .padding(.horizontal, 12)
                    .background(.background, in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.primary.opacity(0.08)))

                    VStack(alignment: .leading, spacing: 8) {
                        Text("Mission Control without a shortcut").font(.headline)
                        Text("Choose **Open app, file or URL**, paste this path and click **Save**.")
                        HStack {
                            Text(Self.missionControlPath)
                                .font(.system(.callout, design: .monospaced))
                                .textSelection(.enabled)
                            Spacer(minLength: 0)
                            Button(copied ? "Copied" : "Copy") {
                                copied = Self.copyMissionControlPath(to: .general)
                            }
                            .controlSize(.small)
                            .accessibilityLabel(copied ? "Path copied" : "Copy Mission Control path")
                            .task(id: copied) {
                                guard copied else { return }
                                try? await Task.sleep(for: .seconds(2))
                                copied = false
                            }
                        }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(20)
            }
            Divider()
            Text(GlideApp.versionLabel())
                .monospacedDigit()
                .textSelection(.enabled)
                .padding(.vertical, 12)
        }
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func shortcut(_ preset: ShortcutPreset) -> some View {
        HStack(spacing: 5) {
            Text(preset.name).fontWeight(.medium)
            Spacer(minLength: 6)
            ForEach(preset.keycaps, id: \.self) { key in
                Text(key)
                    .font(.callout.weight(.medium))
                    .fixedSize()
                    .padding(.horizontal, 7)
                    .frame(minWidth: 26, minHeight: 21)
                    .background(.quaternary, in: RoundedRectangle(cornerRadius: 5))
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }
}
