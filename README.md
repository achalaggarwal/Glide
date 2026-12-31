# Glide

Use your Siri Remote as a mouse and shortcut controller for your Mac. Glide lives in the menu bar. You can map each button globally or per app, assign different actions to a press and a hold, and use the touch surface for pointing, scrolling or swiping.

## Download for macOS

**[Download Glide 0.5.4 for macOS](https://github.com/achalaggarwal/Glide/releases/download/v0.5.4/Glide-0.5.4-macOS.zip)** · [Install with Homebrew](#homebrew)

Build 20 lets you test the microphone on all five Siri Remote models. On first-generation remotes, Glide now waits for PacketLogger to exit before restoring Bluetooth settings after a reload.

Glide runs on Apple silicon and Intel Macs with macOS 14 or later. The fourth-generation Siri Remote (A3592) requires Apple silicon and macOS 27.2.1 or later.

1. Unzip the download, move **Glide.app** to **Applications** and open it.
2. Choose **Use Controls Only** or [set up the microphone](#microphone-setup).
3. Choose **Pair…** and follow the [connection steps](#connect-a-remote).

**Updating an existing microphone installation?** Quit Glide, open the new app and choose **Microphone → Quit & Update…**. Reopen Glide from Applications. The helper must match your app build.

The app is ad hoc signed. The optional installer is unsigned. Neither is notarized by Apple. macOS may block Glide on first launch. Review [Apple’s guidance on opening downloaded apps](https://support.apple.com/en-us/102445) and only open software you trust.

[Release notes](https://github.com/achalaggarwal/Glide/releases/tag/v0.5.4) · [App SHA-256](https://github.com/achalaggarwal/Glide/releases/download/v0.5.4/Glide-0.5.4-macOS.zip.sha256) · [Source ZIP](https://github.com/achalaggarwal/Glide/releases/download/v0.5.4/Glide-0.5.4-source.zip) · [Source SHA-256](https://github.com/achalaggarwal/Glide/releases/download/v0.5.4/Glide-0.5.4-source.zip.sha256)

### Homebrew

If you installed Glide manually, quit it and move the old `Glide.app` out of Applications first. Your button mappings stay in your Library.

```sh
brew tap achalaggarwal/glide https://github.com/achalaggarwal/Glide.git
brew install --cask achalaggarwal/glide/glide
```

Open Glide from Applications. Homebrew manages the app. [Microphone support](#microphone-setup) is optional and requires separate administrator approval.

**Upgrade** an existing Homebrew installation with these commands.

```sh
brew update
brew upgrade --cask achalaggarwal/glide/glide
```

If you use the microphone, open Glide and choose **Microphone → Quit & Update…**. Reopen Glide from Applications.

**Uninstall** with the command below. If you installed microphone support, [remove it in Glide](Microphone/README.md#uninstall-microphone-support) first. Reopen Glide once to clear the microphone settings, then quit it.

```sh
brew uninstall --cask achalaggarwal/glide/glide
```

Uninstalling keeps your mappings. Add `--zap` to also remove your Glide mappings and preferences. To remove the tap, run `brew untap achalaggarwal/glide`.

<img src="docs/clickpad.png" width="722" alt="Siri Remote (3rd generation) with the side Siri button, clickpad and button mappings in Glide">

## Compatibility

| Remote | Model | Support |
| --- | --- | --- |
| Siri Remote (1st generation) | A1513, black with no white ring around Menu | Controls and [experimental microphone](#original-siri-remote-microphone) |
| Siri Remote (1st generation) | A1962, white ring around Menu | Controls and [experimental microphone](#original-siri-remote-microphone). Hardware testing pending |
| Siri Remote (2nd generation) | A2540, Lightning | Pairing and buttons confirmed. [Experimental microphone](#second--and-third-generation-microphones-a2540-and-a2854) |
| Siri Remote (3rd generation) | A2854, USB-C | Experimental controls and [microphone](#second--and-third-generation-microphones-a2540-and-a2854) |
| Siri Remote (4th generation) | A3592, USB-C and Find My | Pairing, buttons, pointer, ring and two-finger scrolling, and [hold-to-talk](#fourth-generation-siri-remote-microphone-a3592) tested on macOS 27.3. Requires [Apple silicon](https://support.apple.com/en-us/127255) and macOS 27.2.1 or later |
| Apple Remote | Infrared models | Unsupported |

Glide matches the five Bluetooth product IDs in the macOS 27.3 Apple Bluetooth Remote driver. On Apple silicon running macOS 27.3, Glide identified a physical A3592 as `0x0316` in both the pairing broadcast and the connected HID button interface. See [Apple’s identification guide](https://support.apple.com/en-us/103233) and [Remote Buddy’s macOS support table](https://www.iospirit.com/products/remotebuddy/hardware/apple-siri-remote/).

Glide works with one remote at a time and targets macOS 14 or later. For either 1st-generation model on macOS 15, use 15.4 or later for driver support. The [trackpad and battery indicator](#private-macos-interfaces) depend on undocumented macOS interfaces. The Siri button is remappable on all five models. Ordinary remote controls work without installing any audio components.

## Local dictation preview

The [TinyASR build](CONTRIBUTING.md#tinyasr-preview) adds optional English dictation. The 0.5.4 release and default build omit the model.

1. Install the preview’s matching [audio helper](#microphone-setup), allow Accessibility and connect your remote.
2. Turn on **Transcriptions → Dictate in English** and confirm for that model. Glide pauses your saved Siri shortcut and mutes the virtual input.
3. Bring the destination app to the front, hold Siri, speak and release. Glide can transcribe even when it can’t detect a text field. Open **Transcriptions** to see a live draft while you speak.

In **Transcriptions**, click the sliders beside **TinyASR** to change capitalization, punctuation or spacing after paste. Add up to 32 names and phrases in **Keywords**, separated by commas or new lines. TinyASR uses these as local recognition hints. It can ignore common or very short words. Settings take effect on the next hold and leave existing history unchanged.

On release, Glide replaces this Mac’s clipboard with the single-line transcript and sends Command-V to the original foreground app at its current focus. Glide never reads the clipboard or presses Return. Secure input or switching apps cancels automatic paste.

**Transcriptions** lists completed sessions newest first. Glide saves recognized text in `~/Library/Application Support/Glide/Transcriptions` even if nothing accepts the paste. Click an entry’s copy button to copy its text. To remove one entry, Control-click it, choose **Delete…** and confirm. Glide cannot recover earlier sessions that were never saved.

If a short phrase produces no text, Glide tries once more with silence around the same samples in memory. Glide processes up to one minute of audio locally in memory and saves no audio. The Bluetooth risks described below apply. Wait for each hold to finish before starting another.

Turn off **Dictate in English** to restore your Siri shortcut, or turn on **Microphone → Unmute while holding Siri** to send audio to another app.

### Tap to toggle

Enable **Tap to toggle (up to 55s)** on the active tab, **Microphone** for virtual input or **Transcriptions** for dictation. This experimental option is available for the A2540, A2854 and A3592. It starts off, pauses your usual Siri shortcut and resets when you change the audio destination.

- **Tap Siri** to start. A circled mic appears in the menu bar. Tap again to stop, or use **Stop Dictation** or **Mute Microphone** in that menu. Glide pastes each settled phrase during pauses and finishes the last phrase at stop. Draft text stays in Glide. Switching apps stops hands-free dictation and cancels pending pastes. Recognized text stays in history.
- **Hold Siri** for push-to-talk. A hold uses the selected output until release. Some remotes can report a hold as a tap. Check the mic icon after release.

The remote must keep sending audio. [Two macOS tests on A2854](https://github.com/azais-corentin/siri-remote/issues/2) measured about a minute per press. A2540 and A3592 need hardware confirmation. Glide ends each tap session after 55 seconds at most, never restarts capture automatically, and never switches to the Mac microphone. The first-generation remotes and the test meter remain hold-only.

## Microphone setup

Hold Siri to speak through **Glide Microphone** and release to mute. Your assigned shortcut still runs. Glide leaves the Mac’s default input alone.

**Experimental and off by default.** Each model has its own opt-in. Live capture uses system-wide Bluetooth diagnostics. Other Bluetooth traffic may be visible and devices may disconnect.

Glide now tries Opus audio on the A1962, A2540 and A2854. Microphone support on these three models still needs hardware testing in Glide.

1. Start on first launch or open **Microphone** later. If prompted, download Apple’s [Additional Tools for Xcode](https://developer.apple.com/download/all/?q=Additional%20Tools%20for%20Xcode) and keep the disk image mounted through setup. Glide needs PacketLogger from this image.
2. Click **Quit & Install…**. Approve the audio helper and virtual microphone with a Mac administrator account. Reopen Glide from Applications so it can check that the running helper accepts this build.
3. If the input is missing, Glide offers **Restart Audio**. It briefly interrupts calls, recordings and playback. Choose **Later** to wait for your next normal Mac restart.
4. For virtual input, connect a supported remote, select **Glide Microphone** in the receiving app and enable **Microphone → Unmute while holding Siri**. For [local dictation](#local-dictation-preview), use **Transcriptions** instead.

In this preview, Glide warns before enabling audio for a new model. Guarded Bluetooth reload is on by default for all five models and can interrupt connected devices. Previously enabled models keep their setting. Switching between virtual input and dictation preserves it. If you switch reload off, it stays off even after you disable and re-enable audio.

**Microphone → Test…** never reloads Bluetooth settings. If it reports **No PacketLogger output**, choose **Stop Test**. Try **Test with Reload…** when a Bluetooth interruption is safe. It authorizes one hold. Choose **Test Again…** to confirm another reload.

To remove the helper, private PacketLogger copy and virtual driver, choose **Microphone → Uninstall…**. See [setup, privacy and removal](Microphone/README.md).

### Fourth-generation Siri Remote microphone (A3592)

**Hold-to-talk verified on Apple silicon with macOS 27.3.** In the build 17 hardware test, all ten consecutive holds decoded audio with **Reload Bluetooth settings on hold** enabled. The remote stayed connected and the Bluetooth service kept running. In build 13, a separate Core Audio client received audio through **Glide Microphone** during a normal Siri hold and confirmed silence after release. The assigned shortcut also fired. In build 12, **Test with Reload…** produced 351 decoded Opus frames (7.02 seconds). The Bluetooth service stayed running and the temporary diagnostic preference was absent after testing. No Bluetooth reset or Apple logging profile was used.

### Second- and third-generation microphones (A2540 and A2854)

[SiriRemoteForge’s microphone notes](https://github.com/HOLODATA-COM/SiriRemoteForge/blob/main/mic/README.md) describe Opus on A2854. The [input handler](https://github.com/HOLODATA-COM/SiriRemoteForge/blob/main/app/RemoteInputHandler.swift) also requests input on Siri down. Glide limits this experimental request to the selected clickpad remote’s matching microphone collection and waits up to ten seconds for the first frame while Siri remains down. It never opens a trace file or selects a built-in microphone.

The decoder accepts frames compatible with the [third-generation Opus format](https://github.com/azais-corentin/siri-remote#protocol-notes). An offline test sends mixed synthetic A1513 and A3592 packets through one Apple converter and checks that each parser selects its own frames.

### Original Siri Remote microphone

The black **A1513** has no white ring around Menu and uses Speex. The **A1962** has a white ring. [open-appleremote’s measurements](https://github.com/a-funk/open-appleremote/blob/main/docs/PROTOCOL.md#voice-opus-frames-cut-short-by-bluez-before-hidraw) and [iRemote’s hardware notes](https://github.com/jono-shaw/iRemote#hardware) identify its audio as Opus. Glide selects the codec from the first valid packet on each A1962 hold. It accepts Speex only if the packet matches the A1513 format. Connect just one first-generation remote when testing the A1962 so Glide can identify the audio source.

In build 20, Glide waits for PacketLogger to exit before restoring Bluetooth settings after a guarded reload. This includes holds where the remote signals release in the audio stream. Repeated A1513 holds still need verification on Intel hardware.

An earlier Intel test on macOS 26.7.3 reported **Bluetooth Profile Required**. Glide does not install a logging profile. **No PacketLogger output** means the converter produced no data to decode.

## Build from source

To build Glide yourself, install Xcode with Swift 5.10 or later, then run these commands from the project directory.

```sh
./Scripts/build.sh
open dist/Glide.app
```

The build script fetches the pinned CSpeex dependency and creates a locally signed universal app with the microphone installer inside. Building Glide leaves system services and audio devices unchanged. If you prefer to run it from Applications, move it there before granting permissions. For repeated builds, see [keeping Accessibility access](CONTRIBUTING.md#local-signing).

## Connect a remote

1. Open **Pair…**. If the remote was paired with Apple TV, you can choose **Previously paired with Apple TV?** for a walkthrough. For a direct search, click **Find Remote**. Allow Bluetooth access if prompted. You can also choose **Bluetooth Settings…** to pair through macOS. Skip pairing if Glide already shows your remote.
2. Wait for **Looking for Siri Remotes…**. Near your Mac, hold **Menu + Volume Up** (1st generation) or **Back + Volume Up** (2nd generation or later) for about five seconds. Click **Connect** as soon as your remote appears, then release the buttons. If Glide prompts you while connecting, hold **Back + Volume Up** again for five seconds. Accept the macOS pairing request if it appears.
3. Click **Allow Accessibility…**. In **System Settings → Privacy & Security → Accessibility**, enable Glide so it can send keyboard and mouse events. If macOS requests Input Monitoring, allow it for Glide and reopen the app.
4. Open **Test**. Press the buttons and slide a finger across the touch surface. Glide highlights each input and suppresses mapped actions while this tab is active. Skip Power to avoid putting the Mac to sleep. Return to **Buttons** to control the Mac.

Close the window to keep Glide running in the menu bar. **Pause** releases the remote. To stop Glide entirely, choose **Quit Glide**.

Check **Launch at Login** at the bottom of Settings to start Glide in the menu bar without opening the settings window. Uncheck it to stop automatic launches. Glide also reflects changes you make in System Settings.

### Previously paired with Apple TV?

Temporarily unplug Apple TV from power so it cannot reconnect during setup. Click **Continue**. Choose **Skip Reset** to try connecting first. [Resetting the remote unpairs it from Apple TV](https://support.apple.com/guide/tv/pair-the-remote-atvbc9953e63/tvos).

If you choose to reset, hold **TV + Volume Down** for five seconds, release both buttons, then click **Buttons Released**. After the ten-second countdown, click **Find Remote** and follow the pairing instructions above. Once macOS makes the remote’s buttons available, click **Test Buttons**. When a button lights up in Glide, plug Apple TV back in.

### When the remote has no name

Glide looks for the remote’s model in its Bluetooth pairing broadcast. If you plug the remote into the Mac with a data cable before opening **Pair…**, Glide can show the model and last four serial characters. Unplug the cable before retrying wireless pairing. USB identification alone does not pair the remote.

Glide searches for 45 seconds once Bluetooth is ready. Remotes disappear five seconds after their last broadcast, even if the search has ended. If yours is missing or unavailable, temporarily unplug Apple TV from power, click **Try Again** and repeat the button combination during the search. [Remote Buddy’s Mac pairing guide](https://www.iospirit.com/support/faqs/remotebuddy/siri-remote/problems-pairing-siri-remote-with-macos) explains how a nearby Apple TV can interfere.

Glide waits up to 30 seconds for a Bluetooth connection. If the attempt times out or macOS never enables the buttons, open **Bluetooth Settings… → Nearby Devices**. Look for the address or serial number ending shown in Glide. Avoid guessing between unnamed devices. If needed, follow [Apple’s restart instructions](https://support.apple.com/en-us/102569). You may need to pair the remote with Apple TV again.

## Controls

Glide shows the generation and model number when a remote connects. While disconnected, choose your Siri Remote generation below the illustration. Click any illustrated button to edit its mapping. On the 2nd generation or later, the center, four ring directions and Siri button on the right edge each have their own mapping. Hover over a button or its row to highlight it.

| Input | Default action |
| --- | --- |
| Slide | Move the pointer |
| Slide along the right edge of the Touch surface (1st generation) | Scroll vertically |
| Trace the outer ring of the clickpad | Scroll vertically |
| Press a clickpad ring direction | Corresponding arrow key, repeating while held |
| Two fingers | Scroll in both directions |
| Press the Touch surface or clickpad center | Left click, double-click or hold and drag |
| Menu or Back | Right click |
| TV | Control + Up (Mission Control) |
| Siri | Command + Space (Spotlight) |
| Play/Pause | Play or pause media |
| Volume + / − | Change volume, repeating while held |
| Mute (2nd generation or later) | Toggle mute |
| Power (2nd generation or later) | Unassigned |

Back shares the Menu mapping, and Center shares the original trackpad click mapping. Existing profiles apply to the side Siri button. The four ring directions and the four swipe gestures have separate assignments.

**Power can put the Mac to sleep**, even if you remap it. macOS can also handle media controls independently of Glide on some systems. Glide leaves system preferences alone. See [SiriRemoteForge’s Power notes](https://github.com/HOLODATA-COM/SiriRemoteForge#required-system-setting-if-you-bind-the-power-button) and [hardware reports about duplicate media actions](https://github.com/JackyLobsterD/siri-remote-keyboard).

<details>
<summary>Siri Remote (1st generation)</summary>

<img src="docs/glide.png" width="722" alt="Siri Remote (1st generation) and its seven button mappings in Glide">

</details>

### Buttons

Select a row or click a button on the illustrated remote. A mapping can send a key combination, modifier, mouse button, media key or text. It can also open an app, file or URL, run an Apple Shortcut or shell command, switch pointer modes, or do nothing.

**Shortcut help** — Click **?** in Settings or choose **Glide Help** from the menu bar. Keep the reference open while editing a button or swipe. The running version and build appear at the bottom of Help and in **About Glide**.

- **Mission Control** — If Control + Up doesn’t work, choose **TV → Press → Open app, file or URL**, paste `/System/Applications/Mission Control.app` and click **Save**. Leave **Test** before trying the button.
- **Push to talk** — for an app bound to Right Option, choose **Siri → Press → Modifier key → Right Option**. Leave **Hold** at **None**. Glide holds the key until you release Siri. Your dictation app uses its selected microphone. On a supported remote, you can select **Glide Microphone** and enable unmuting alongside Right Option.
- **Press and hold** — a separate **Hold** assignment delays the short action until release. The long action starts at the configured threshold. Leave **Hold** at **None** for immediate key presses and dragging.
- **Left and right modifiers** — select the side of Command, Option, Control or Shift. For a combination, use **Keyboard shortcut** and the L/R buttons. **Record** listens inside Glide. Stored shortcuts use physical key codes. Key names follow the US layout.
- **Per-app mappings** — choose **All Apps → Add App…** to override a button for the foreground app. **Use All Apps** restores inheritance. An action keeps the original mapping until release, even when the foreground app changes.

### Trackpad

In **Pointer** mode, enable **Tap to click** for a light one-finger tap. A physical click still runs its own assignment. On the 2nd generation or later, **Circular scrolling** lets you trace the outside of the clickpad. Start in the middle for pointer movement. Pressing a direction uses its button mapping. **Scroll** uses the entire surface. **Swipes** maps the four directions independently, initially to the arrow keys. **Off** disables finger motion while leaving the physical click available.

## Troubleshooting

| Symptom | Check |
| --- | --- |
| Remote asleep or disconnected | Press a physical button to wake it. Glide watches for reconnections. Use **Reconnect** for a fresh scan. |
| Remote in use | Quit other apps that control the remote. If the Apple TV keeps reclaiming it, temporarily power off the Apple TV and pair again. |
| Buttons highlight in Test but do nothing | Leave **Test**, check Accessibility, then confirm the active app’s mappings. |
| Buttons work but the pointer stays still | Check the mode and try **Reconnect Trackpad**. Use the **Test** grid to check for finger movement. |
| No battery percentage | Glide hides the indicator when macOS supplies no reliable reading. A bolt indicates charging. |

## Private macOS interfaces

Glide reads button reports through IOKit’s HID APIs. [RemoteReport](Sources/GlideCore/RemoteReport.swift) handles a one-byte mask for 1st-generation models and a two-byte mask for clickpad models. On clickpad models, the first press of each button determines whether Glide uses the report or the individual HID value for that button until disconnect. Two optional capabilities depend on private interfaces.

| Capability | Dependency |
| --- | --- |
| Pointer, tap, scrolling and swipes | [TouchBridge](Sources/TouchBridge/TouchBridge.c) loads the system’s private `MultitouchSupport.framework` and resolves its contact callbacks at runtime. |
| Accessory charge and charging status | [RemoteBattery](Sources/Glide/RemoteBattery.swift) resolves `IOPSCopyPowerSourcesByType` from IOKit and listens for accessory notifications. Apple lists this API in [IOPowerSourcesPrivate.h](https://github.com/apple-oss-distributions/IOKitUser/blob/main/ps.subproj/IOPowerSourcesPrivate.h). |

Missing symbols disable the affected feature. A macOS update can also change the underlying data layout or behavior. Glide includes no Apple framework binaries. The current design is intended for local builds outside the Mac App Store. See [Apple’s App Review Guidelines, sections 2.4.5 and 2.5.1](https://developer.apple.com/app-store/review/guidelines/).

## Privacy

Glide has no account, network client or analytics. **Find Remote** filters Bluetooth broadcasts locally. Only **Connect** starts a connection attempt. For clickpad models, Glide keeps scanning while the connection is pending. If the Bluetooth identifier changes, Glide can retry once when both the model and the full six-byte address in the pairing broadcast match the selected remote. The visible address ending alone is insufficient.

Glide requests the standard product ID and battery level so macOS can handle pairing. It does not save Bluetooth identifiers or read system logs. It saves mappings as plain text in `~/Library/Application Support/Glide/settings.json`. Avoid storing credentials there. If the file cannot be read, Glide disables saving to preserve it.

[Remote microphone setup](Microphone/README.md) installs a local privileged helper and virtual audio driver. Glide saves no recordings. The [TinyASR preview](#local-dictation-preview) saves completed dictation text locally. Apps listening to Glide Microphone can hear you while it is unmuted.

Glide runs outside the App Sandbox. Mapped commands execute as your user through `/bin/zsh -c` from your home folder. Commands, URLs, apps and Shortcuts can access files or the network. Review any shared mappings before using them.

## Contributing and credits

See [CONTRIBUTING.md](CONTRIBUTING.md) for tests, signing, hardware checks and source packaging. Hardware references include [VoiceRemote](https://github.com/ljanicijevic/voiceremote), [RemoMouse](https://github.com/kefrulz/RemoMouse), [A1962 notes](https://github.com/Arvinwun/apple-tv-remote-a1962-mac), [3rd-generation button masks](https://github.com/Yanndroid/SiriRemote-Linux/blob/gen-3/remote/remote.py) and [A2540 hardware observations](https://github.com/HOLODATA-COM/SiriRemoteForge/pull/3).

Pairing references include [Amity’s model identifiers](https://github.com/retsyx/amity/blob/main/pair_tool.py), [Siri Remote pairing advertisements](https://github.com/azais-corentin/siri-remote/blob/main/src/scan.rs) and [Siri Remote Control’s Bluetooth flow](https://github.com/adriel/siri-remote-control/blob/master/Sources/RemoteControl/Services/BluetoothPairing.swift).

Glide links [CSpeex](https://github.com/sbooth/CSpeex) under the [Speex license](Resources/Speex-LICENSE.txt). See the [A1513 protocol notes](https://github.com/The1TrueJoe/siri-remote/blob/main/docs/siri-remote-gen1-findings.md) for background.

Glide is an independent project and is unaffiliated with Apple. Released under the [MIT License](LICENSE).
