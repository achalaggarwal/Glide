import SwiftUI
import GlideCore

struct PairRemoteView: View {
    @ObservedObject var model: GlideModel
    let testButtons: () -> Void
    let openBluetoothSettings: () -> Void
    @StateObject private var pairing = RemotePairing()
    @Environment(\.dismiss) private var dismiss
    @State private var guide: AppleTVGuide.Step?

    // An IOHID open failure also reports a product ID. Watch both the
    // product and the error so a successful retry can complete the sheet.
    enum ButtonStatus: Equatable {
        case waiting, blocked, other(RemoteModel), connected

        init(remote: RemoteModel?, expected: RemoteModel?, hasError: Bool) {
            if hasError { self = .blocked }
            else if let remote, let expected, remote != expected { self = .other(remote) }
            else { self = remote == nil ? .waiting : .connected }
        }
    }

    private var buttons: ButtonStatus {
        ButtonStatus(remote: model.remoteModel, expected: pairing.selected?.model ?? pairing.wired?.model,
                     hasError: model.hidError != nil)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            if buttons == .connected, guide != nil {
                connected
            } else if buttons == .waiting, let step = guide, step != .pairing {
                AppleTVGuide(step: step, hasCable: pairing.wired != nil) { next in
                    guide = next
                    if next == .pairing { pairing.search() }
                }
            } else {
                pairingControls
            }
        }
        .frame(width: 408)
        .fixedSize(horizontal: false, vertical: true)
        .padding(24)
        .onAppear {
            model.editing = true
            pairing.checkCable()
        }
        .onChange(of: buttons, initial: true) { _, state in
            guard state == .connected else { return }
            if guide == nil { dismiss() }
            else { pairing.stop() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .glideWillSuspend)) { _ in pairing.stop() }
        .onDisappear {
            pairing.stop()
            model.editing = false
        }
    }

    @ViewBuilder private var connected: some View {
        Label("Remote connected", systemImage: "checkmark.circle.fill")
            .font(.title2.weight(.semibold))
        Text(model.status).font(.headline)
        Text("Test a button in Glide. When it lights up, plug Apple TV back in.")
        Divider()
        HStack {
            Spacer()
            Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            Button("Test Buttons") {
                dismiss()
                testButtons()
            }.keyboardShortcut(.defaultAction)
        }
    }

    @ViewBuilder private var pairingControls: some View {
        Label("Pair Siri Remote", systemImage: "appletvremote.gen2")
            .font(.title2.weight(.semibold))
        switch buttons {
        case .blocked:
            Text(model.status).font(.headline)
            Text("Glide couldn’t open the remote’s buttons. Close other remote apps and check Input Monitoring in System Settings.")
        case .other(let remote):
            Text("\(remote.name) connected instead. Disconnect it in Bluetooth Settings to use the other remote.")
        case .waiting, .connected:
            content
        }
        Divider()
        HStack {
            Button("Bluetooth Settings…") {
                pairing.openSettings()
                openBluetoothSettings()
            }
            Spacer()
            Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
            if buttons == .waiting { action }
        }
    }

    @ViewBuilder private var content: some View {
        switch pairing.phase {
        case .ready:
            if let wired = pairing.wired {
                VStack(alignment: .leading, spacing: 6) {
                    Label(wired.model.name, systemImage: "cable.connector").fontWeight(.medium)
                    if let suffix = wired.serialSuffix {
                        Text("Serial number ending in \(suffix)")
                    }
                    Text("Unplug the cable before searching.")
                }
            }
            warning
            guideButton
        case .preparing:
            progress("Waiting for Bluetooth…")
            Text("Allow Bluetooth access if macOS asks.")
        case .connecting(let remote):
            progress("Connecting to \(remote.generation.name)…")
            if pairing.repeatHold {
                Text("Release both buttons, then hold **Back + Volume Up** again for 5 seconds near your Mac.")
            }
        case .waitingForButtons(let remote):
            progress("Waiting for macOS to enable \(remote.modelNumber)’s buttons…")
            Text("Accept the Bluetooth pairing request if it appears.")
        case .connectionTimedOut(let remote):
            Text("Glide found \(remote.modelNumber), but your Mac didn’t connect within 30 seconds.")
            Text("Unplug any nearby Apple TV from power. Choose Try Again and click Connect as soon as the remote appears.")
            guideButton
        case .connectionFailed(let remote):
            Text("Glide found \(remote.modelNumber). The Bluetooth connection failed.")
            settingsInstructions
            guideButton
        case .pairingRemoved(let remote):
            Text("\(remote.modelNumber) no longer remembers this Mac. If it’s listed in Bluetooth Settings, forget this remote and pair it again.")
        case .disconnected(let remote):
            Text("\(remote.modelNumber) disconnected before macOS enabled its buttons.")
            settingsInstructions
            guideButton
        case .noButtons(let remote):
            Text("\(remote.modelNumber) connected over Bluetooth. macOS hasn’t enabled its buttons.")
            settingsInstructions
        case .settings:
            settingsInstructions
            holdInstructions
        case .bluetoothOff:
            Text("Turn on Bluetooth in System Settings, then try again.")
        case .denied:
            Text("To search in Glide, allow Bluetooth in System Settings → Privacy & Security → Bluetooth. You can also pair in Bluetooth Settings.")
        case .unavailable:
            Text("Bluetooth discovery is unavailable. Pair in Bluetooth Settings.")
        case .scanning, .finished:
            if !pairing.nearby.isEmpty {
                candidates
                if pairing.nearby.contains(where: \.canConnect) {
                    warning
                } else if pairing.phase == .scanning {
                    holdInstructions
                } else {
                    Text("The remote wasn’t available to connect.")
                    guideButton
                }
            } else if pairing.phase == .scanning {
                progress("Looking for Siri Remotes…")
                holdInstructions
                guideButton
            } else {
                Text("No Siri Remote is available to connect.").font(.headline)
                guideButton
            }
        }
    }

    private var candidates: some View {
        ScrollView {
            VStack(spacing: 12) {
                ForEach(pairing.nearby) { device in
                    HStack {
                        Text(device.advertisement.model.name).fontWeight(.medium)
                        if let suffix = device.advertisement.addressSuffix {
                            Text("…\(suffix)").monospacedDigit()
                        }
                        Spacer()
                        if device.canConnect {
                            Button("Connect") { pairing.connect(device.id) }
                                .buttonStyle(.borderedProminent)
                        } else {
                            Text("Unavailable").foregroundStyle(.secondary)
                        }
                    }
                }
            }.padding(4)
        }
        .frame(height: CGFloat(min(3, pairing.nearby.count)) * 40)
    }

    @ViewBuilder private var settingsInstructions: some View {
        Text("Choose Connect under Nearby Devices in Bluetooth Settings.")
        if let suffix = pairing.selected?.addressSuffix {
            Text("Look for an address ending in \(suffix).").fontWeight(.medium)
        } else if let suffix = pairing.wired?.serialSuffix {
            Text("Look for a serial number ending in \(suffix).").fontWeight(.medium)
        }
    }

    private var holdInstructions: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let remote = pairing.selected?.model ?? pairing.wired?.model {
                let key = remote.hasClickpad ? "Back" : "Menu"
                Text("Hold **\(key) + Volume Up** near your Mac for 5 seconds.")
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                Text("Hold both buttons near your Mac for 5 seconds.")
                hold("1st generation", "Menu")
                hold("2nd–4th generation", "Back")
            }
        }
        .padding(14)
        .background(.background, in: RoundedRectangle(cornerRadius: 12))
    }

    private func hold(_ generation: String, _ key: String) -> some View {
        HStack {
            Text(generation)
            Spacer()
            Text("\(key) + Volume Up").fontWeight(.semibold)
        }
    }

    private var warning: some View {
        Text("Pairing with your Mac can disconnect the remote from Apple TV.")
            .foregroundStyle(.secondary)
    }

    private var guideButton: some View {
        Button(guide == nil ? "Previously paired with Apple TV?" : "Review Apple TV steps") {
            pairing.stop()
            guide = .unplug
        }.buttonStyle(.link)
    }

    private func progress(_ message: String) -> some View {
        HStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text(message).fontWeight(.medium)
        }
    }

    @ViewBuilder private var action: some View {
        switch pairing.phase {
        case .ready, .finished, .denied, .bluetoothOff, .connectionTimedOut, .connectionFailed, .noButtons, .settings, .unavailable,
             .disconnected, .pairingRemoved:
            Button(pairing.phase == .ready ? "Find Remote" : "Try Again") {
                pairing.search()
            }.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
        default: EmptyView()
        }
    }
}
