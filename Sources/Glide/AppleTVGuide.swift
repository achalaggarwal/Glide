import SwiftUI

/// The guide is local to one pairing sheet. Only Find Remote starts discovery.
struct AppleTVGuide: View {
    enum Step: Equatable {
        case unplug, reset, restarting(since: Date), ready, pairing
        static let delay = 10

        var previous: Step? {
            switch self {
            case .unplug: nil
            case .reset: .unplug
            case .restarting, .ready: .reset
            case .pairing: .ready
            }
        }

        func secondsRemaining(at now: Date) -> Int {
            guard case .restarting(let start) = self else { return 0 }
            return max(0, Self.delay - Int(max(0, now.timeIntervalSince(start))))
        }

        func next(at now: Date) -> Step {
            switch self {
            case .unplug: .reset
            case .reset: .restarting(since: now)
            case .restarting: secondsRemaining(at: now) == 0 ? .ready : self
            case .ready, .pairing: .pairing
            }
        }
    }

    let step: Step
    let hasCable: Bool
    let advance: (Step?) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        switch step {
        case .unplug:
            title("Unplug Apple TV from power", icon: "powerplug")
            Text("Leave it unplugged until you’ve tested the remote in Glide.")
            if hasCable { Text("Disconnect the remote’s charging cable.") }
        case .reset:
            title("Reset the remote?", icon: "arrow.counterclockwise")
            Text("Resetting unpairs this remote from Apple TV.")
            Text("Hold **TV** \(Image(systemName: "tv")) and **Volume Down** \(Image(systemName: "minus.circle")) together for 5 seconds, then release both buttons.")
                .accessibilityLabel("Hold TV and Volume Down together for 5 seconds, then release both buttons.")
        case .restarting(let start):
            title("Wait for the remote to restart", icon: "timer")
            TimelineView(.periodic(from: start, by: 1)) { context in
                let seconds = step.secondsRemaining(at: context.date)
                HStack(spacing: 10) {
                    ProgressView(value: Double(Step.delay - seconds), total: Double(Step.delay))
                        .accessibilityLabel("Restart progress")
                    Text("\(seconds)s").monospacedDigit().frame(width: 28, alignment: .trailing)
                }
                .onChange(of: step.next(at: context.date), initial: true) { _, next in
                    if next == .ready { advance(next) }
                }
            }
        case .ready:
            title("Bring the remote close to your Mac", icon: "appletvremote.gen2")
            Text("Wait for the search to start before pressing the pairing buttons.")
        case .pairing:
            EmptyView()
        }
        Divider()
        HStack {
            Button("Back") { advance(step.previous) }
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            switch step {
            case .unplug:
                primary("Continue")
            case .reset:
                Button("Skip Reset") { advance(.ready) }
                primary("Buttons Released")
            case .ready:
                primary("Find Remote")
            case .restarting, .pairing:
                EmptyView()
            }
        }
    }

    private func title(_ text: LocalizedStringKey, icon: String) -> some View {
        Label(text, systemImage: icon).font(.title2.weight(.semibold))
    }

    private func primary(_ text: LocalizedStringKey) -> some View {
        Button(text) { advance(step.next(at: .now)) }
            .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
    }
}
