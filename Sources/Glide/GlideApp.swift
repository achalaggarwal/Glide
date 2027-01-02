import AppKit
import Combine
import SwiftUI
import GlideCore
import GlideMicIPC

@main
enum GlideApp {
    static let title = "Glide"

    static func shouldShowSettings(launch: MicrophoneLaunch, event: NSAppleEventDescriptor?) -> Bool {
        // Keep setup and installer returns visible even when macOS starts Glide.
        guard launch == .controls, event?.eventID == kAEOpenApplication else { return true }
        return event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue != keyAELaunchedAsLogInItem
    }

    static func versionLabel(info: [String: Any]? = Bundle.main.infoDictionary) -> String {
        let version = info?["CFBundleShortVersionString"] as? String
        let build = info?["CFBundleVersion"] as? String
        var label = title
        if let version, !version.isEmpty { label += " " + version }
        if let build, !build.isEmpty { label += " (build " + build + ")" }
        return label == title ? title + " (development)" : label
    }

    @MainActor
    static var dictationCredits: NSAttributedString? {
        #if GLIDE_TINYASR
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        let credits = NSMutableAttributedString(
            string: "Offline dictation uses TinyASR,\nTelegram’s model and Silero VAD.",
            attributes: [.font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
                         .foregroundColor: NSColor.labelColor, .paragraphStyle: style])
        for (name, address) in [
            ("TinyASR", "https://github.com/dkaraush/tinyasr"),
            ("Telegram’s model", "https://huggingface.co/TelegramMessenger/TinyASR"),
            ("Silero VAD", "https://github.com/snakers4/silero-vad")
        ] {
            credits.addAttribute(.link, value: URL(string: address)!, range: (credits.string as NSString).range(of: name))
        }
        return credits
        #else
        return nil
        #endif
    }

    // Only the command-line diagnostic waits synchronously for XPC.
    static func helperResponds(timeout: DispatchTimeInterval = .seconds(4),
                               probe: (@escaping (Bool) -> Void) -> Void = MicrophoneAccess.probe) -> Bool {
        let done = DispatchSemaphore(value: 0)
        var accepted = false
        probe { result in
            accepted = result
            done.signal()
        }
        return done.wait(timeout: .now() + timeout) == .success && accepted
    }

    /// Release input synchronously, before AppKit tears down the session. Only
    /// a microphone hold (including one just released) needs a deferred reply.
    static func requestQuit(_ model: GlideModel, timeout: TimeInterval = 4,
                            reply: @escaping () -> Void) -> NSApplication.TerminateReply {
        let microphone = model.microphone
        if model.quitting { return microphone.onCleanupFinished == nil ? .terminateNow : .terminateLater }
        model.suspend(.quitting)
        guard microphone.cleanupPending else { return .terminateNow }

        // Allow for the helper's three-second reply deadline, but also bound
        // a stalled local device close. AppKit can be in its modal run loop.
        let timer = Timer(fire: Date(timeIntervalSinceNow: timeout), interval: 0, repeats: false) { [weak microphone] _ in
            guard let finish = microphone?.onCleanupFinished else { return }
            SiriMicrophone.log.error("Timed out waiting for microphone cleanup on quit")
            finish()
        }
        microphone.onCleanupFinished = { [weak microphone] in
            timer.invalidate()
            microphone?.onCleanupFinished = nil
            reply()
        }
        RunLoop.main.add(timer, forMode: .common)
        RunLoop.main.add(timer, forMode: .modalPanel)
        return .terminateLater
    }

    static func main() {
        if CommandLine.arguments.contains("--version") {
            print(versionLabel())
            return
        }
        // The archive check must exit before starting the app or reading any devices.
        if CommandLine.arguments.contains("--verify-setup") {
            #if GLIDE_TINYASR
            guard TinyASR.available, (try? TinyASR().transcribe([])) == "" else { exit(EXIT_FAILURE) }
            print("Verified TinyASR English model")
            #endif
            guard SectionTab.allCases.contains(.microphone), Configuration().enabledMicrophoneModels.isEmpty,
                  MicrophoneLaunch.offer.section == .microphone, MicrophoneLaunch.resume.section == .microphone,
                  let installer = MicrophoneInstaller.installer, let uninstaller = MicrophoneInstaller.uninstaller
            else { exit(EXIT_FAILURE) }
            for tool in [installer, uninstaller] {
                guard let package = try? tool.stage() else { exit(EXIT_FAILURE) }
                try? FileManager.default.removeItem(at: package.deletingLastPathComponent())
            }
            print("Verified Glide microphone setup")
            return
        }
        if CommandLine.arguments.contains("--diagnose") {
            print("Accessibility:", AXIsProcessTrusted() ? "allowed" : "not allowed")
            print("Input Monitoring:", CGPreflightListenEventAccess() ? "allowed" : "not allowed")
            print("MultitouchSupport:", TouchReader().available ? "loaded" : "unavailable")
            var setup = MicrophoneSetup()
            if setup.canTest { setup.helperUnavailable = !helperResponds() }
            print("Audio helper:", setup.diagnostic)
            print("Microphone installer:", setup.installer == nil ? "unavailable" : "present")
            print("Microphone uninstaller:", setup.uninstaller == nil ? "unavailable" : "present")
            print("Glide Microphone:", GlideAudioOutput.available ? "available" : "unavailable")
            let devices = RemoteReader.connectedRemotes()
            if devices.isEmpty { print("Siri Remote: not connected") }
            for device in devices {
                print(RemoteModel(rawValue: device.product)?.name ?? "Unknown Siri Remote",
                      String(format: "0x%04x", device.product))
                print("Remote battery:", RemoteBattery.read(device)?.label ?? "unavailable")
                if let model = RemoteModel(rawValue: device.product), model.hasClickpad {
                    guard let endpoint = ClickpadMicrophone.find(product: device.product),
                          endpoint.identifier == device.identifier else {
                        print("\(model.modelNumber) audio HID: unavailable")
                        continue
                    }
                    print("\(model.modelNumber) audio HID: present")
                    print("\(model.modelNumber) input request:", ClickpadMicrophone.hasInputEnableReport(endpoint.device)
                          ? "matching feature" : "unavailable")
                    print("\(model.modelNumber) link filter:", endpoint.soleRemote ? "single remote" : "address required")
                }
            }
            return
        }
        if CommandLine.arguments.contains("--benchmark") {
            Benchmark.run()
            return
        }
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}

private final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
    private let model = GlideModel()
    private var window: NSWindow!
    @MainActor private lazy var helpPanel = GlideHelp.makePanel(beside: window)
    private var item: NSStatusItem!
    private var timer: Timer?
    private var microphoneIndicator: AnyCancellable?
    private var dictationOverlay: DictationOverlay?

    func applicationDidFinishLaunching(_ notification: Notification) {
        model.microphone.preloadDictation()
        let event = NSAppleEventManager.shared().currentAppleEvent
        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(self, selector: #selector(appChanged), name: NSWorkspace.didActivateApplicationNotification, object: nil)
        center.addObserver(self, selector: #selector(suspend), name: NSWorkspace.willSleepNotification, object: nil)
        center.addObserver(self, selector: #selector(screensDidSleep), name: NSWorkspace.screensDidSleepNotification, object: nil)
        center.addObserver(self, selector: #selector(resume), name: NSWorkspace.didWakeNotification, object: nil)
        center.addObserver(self, selector: #selector(suspend), name: NSWorkspace.sessionDidResignActiveNotification, object: nil)
        center.addObserver(self, selector: #selector(resume), name: NSWorkspace.sessionDidBecomeActiveNotification, object: nil)
        installMenus()
        if TinyASR.available { dictationOverlay = DictationOverlay(microphone: model.microphone) }
        let launch = MicrophoneLaunch.consume(bundled: MicrophoneInstaller.bundled != nil)
        if launch == .removal {
            launch.reconcile(&model.config, componentsPresent: MicrophoneSetup.hasComponents)
        }
        let view = NSHostingView(rootView: SettingsView(model: model, launch: launch) { [weak self] in
            self?.showHelp()
        })
        // Both panes already include the title bar area.
        view.safeAreaRegions = []
        view.sizingOptions = []
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 722, height: 566),
                          styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
                          backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.title = GlideApp.title
        window.isMovableByWindowBackground = true
        window.delegate = self
        window.contentView = view
        window.center()
        window.setFrameAutosaveName("GlideSettings")
        window.setContentSize(NSSize(width: 722, height: 566))
        model.start()
        timer = Timer.scheduledTimer(withTimeInterval: 3, repeats: true) { [weak self] _ in self?.model.checkAccess() }
        timer?.tolerance = 0.5
        if GlideApp.shouldShowSettings(launch: launch, event: event) { showSettings() }
    }

    private func installMenus() {
        let bar = NSMenu()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Close Window", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        appMenu.addItem(withTitle: "Quit " + GlideApp.title, action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        bar.addItem(withTitle: GlideApp.title, action: nil, keyEquivalent: "").submenu = appMenu
        let edit = NSMenu(title: "Edit")
        for (title, key) in [("Undo", "z"), ("Redo", "Z"), ("Cut", "x"), ("Copy", "c"), ("Paste", "v"), ("Select All", "a")] {
            let selector = title == "Select All" ? "selectAll:" : title.lowercased() + ":"
            edit.addItem(withTitle: title, action: Selector(selector), keyEquivalent: key)
        }
        bar.addItem(withTitle: "Edit", action: nil, keyEquivalent: "").submenu = edit
        NSApp.mainMenu = bar

        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(systemSymbolName: "appletvremote.gen1", accessibilityDescription: GlideApp.title)
            ?? NSImage(systemSymbolName: "rectangle.portrait", accessibilityDescription: "Glide")
        item.button?.toolTip = GlideApp.title
        // Keep microphone activity visible even when Settings is closed.
        let remote = item.button?.image
        let microphone = NSImage(systemSymbolName: "mic.fill", accessibilityDescription: "Remote microphone active")
        let transcription = NSImage(systemSymbolName: "text.cursor", accessibilityDescription: "Transcribing")
        microphoneIndicator = model.microphone.$status
            .removeDuplicates()
            .sink { [weak self] status in
                guard let self else { return }
                switch status {
                case .starting, .live:
                    item.button?.image = microphone
                    item.button?.toolTip = "Remote microphone active"
                case .transcribing:
                    item.button?.image = transcription
                    item.button?.toolTip = "Transcribing…"
                case .failed(let message):
                    item.button?.image = remote
                    item.button?.toolTip = message
                case .idle:
                    item.button?.image = remote
                    item.button?.toolTip = GlideApp.title
                }
            }
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let title: String
        if model.dictating, case .failed(let message) = model.microphone.status {
            title = message
        } else {
            title = model.status + (model.battery.map { " · " + $0.label } ?? "")
        }
        let status = menu.addItem(withTitle: title, action: nil, keyEquivalent: "")
        if let battery = model.battery {
            status.image = NSImage(systemSymbolName: battery.symbol, accessibilityDescription: "Remote battery")
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Settings…", action: #selector(showSettings), keyEquivalent: ",").target = self
        menu.addItem(withTitle: model.paused ? "Resume" : "Pause", action: #selector(togglePause), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Reconnect", action: #selector(reconnect), keyEquivalent: "").target = self
        menu.addItem(.separator())
        for (index, mode) in PadMode.allCases.enumerated() {
            let entry = menu.addItem(withTitle: mode.rawValue.capitalized, action: #selector(setMode), keyEquivalent: "")
            entry.target = self
            entry.tag = index
            entry.state = model.config.pad.mode == mode ? .on : .off
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Glide Help", action: #selector(showHelp), keyEquivalent: "?").target = self
        menu.addItem(withTitle: "About Glide", action: #selector(showAbout), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit " + GlideApp.title, action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    }

    @objc private func setMode(_ sender: NSMenuItem) { model.config.pad.mode = PadMode.allCases[sender.tag] }
    @objc private func togglePause() { model.paused.toggle() }
    @MainActor @objc private func screensDidSleep() {
        if model.microphone.isDictating { model.microphone.stop() }
        dictationOverlay?.dismiss()
    }
    @objc private func appChanged(_ event: Notification) { model.changedApplication(event) }
    @MainActor @objc private func suspend(_ event: Notification) {
        model.suspend(event.name == NSWorkspace.willSleepNotification ? .sleep : .inactiveSession)
        dictationOverlay?.dismiss()
    }
    @objc private func resume(_ event: Notification) {
        model.resume(event.name == NSWorkspace.didWakeNotification ? .sleep : .inactiveSession)
    }
    @objc private func reconnect() { model.restart() }

    @MainActor @objc private func showHelp() {
        guard !model.quitting else { return }
        helpPanel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @MainActor @objc private func showAbout() {
        guard !model.quitting else { return }
        if let credits = GlideApp.dictationCredits {
            NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
        } else {
            NSApp.orderFrontStandardAboutPanel(nil)
        }
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc private func showSettings() {
        guard !model.quitting else { return }
        model.windowVisible = true
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) { model.windowVisible = false }
    func windowDidMiniaturize(_ notification: Notification) { model.windowVisible = false }
    func windowDidDeminiaturize(_ notification: Notification) { model.windowVisible = true }
    func applicationDidBecomeActive(_ notification: Notification) { model.checkAccess() }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard !model.quitting else { return false }
        showSettings()
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        timer?.invalidate()
        microphoneIndicator?.cancel()
        dictationOverlay?.dismiss()
        return GlideApp.requestQuit(model) { sender.reply(toApplicationShouldTerminate: true) }
    }

    func applicationWillTerminate(_ notification: Notification) {
        timer?.invalidate()
        model.suspend(.quitting)
    }
}
