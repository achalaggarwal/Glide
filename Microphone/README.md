# Siri Remote microphone preview

[Download Glide 0.5.4 for macOS](https://github.com/achalaggarwal/Glide/releases/download/v0.5.4/Glide-0.5.4-macOS.zip) (build 20). If you already installed microphone support, [update the helper](#update-or-reinstall) to match the app.

**Build 20** adds experimental microphone access for three more models. Glide looks for first-generation Opus packets on the A1962 and tries the A3592’s Opus format on the A2540 and A2854. All three need live hardware testing in Glide.

All five models share one PacketLogger runtime, helper and virtual microphone. Each model has its own unmute and reload switches. Choose **Use Controls Only** to skip setup. Open **Microphone** to return.

**A3592 on macOS 27.3** — The virtual input registered as 48 kHz mono. Native HID yielded no speech. Without a settings reload the shared reader reported **No PacketLogger output**. One **Test with Reload…** hold in build 12 produced 7.02 seconds of decoded audio in Glide’s local meter. The reader stopped, the temporary preference was absent and the Bluetooth service had the same process ID and start time after release.

**Build 13 virtual input test** — An independent Core Audio client bound to Glide’s device UID observed initial silence, a 1.58-second open gate, 1.12 seconds of active audio blocks and 1.25 seconds of silence after the gate closed. The first signal arrived about 0.44 seconds after the gate opened in this trial. The user confirmed the assigned keyboard shortcut fired. The client measured levels only. Speech intelligibility and sustained recording quality were not evaluated.

**Build 17 A3592 repeat test** — On one Apple silicon Mac running macOS 27.3, the Bluetooth service had crashed seven times on Siri button release while removing the PacketLogger connection. Tracing switched off before or in the same millisecond as the disconnect in all seven cases. With build 17 and reload enabled, all ten consecutive virtual input holds decoded audio. PacketLogger detached before tracing switched off each time. The service PID and start time stayed unchanged, the remote stayed connected and the temporary preference was absent afterward. The shortest interval from mute to the next helper request was 692 ms.

**A1513 on Intel** — Build 20 applies the same PacketLogger shutdown order to A1513 reloads and allows a separate opt-in for normal holds. Repeated holds need live verification. **No PacketLogger output** means no data reached the parser. A separate test on macOS 26.7.3 reported **Bluetooth Profile Required**. Glide does not install a logging profile.

## Before you test

**Live capture can interrupt Bluetooth devices.** The microphone starts off. An earlier development build captured A1513 audio and delivered it to a separate Core Audio client. During a later hardware test, the Mac’s Bluetooth service crashed and a reload signal from the previous helper interrupted its recovery. The initial crash remains unexplained.

In this preview, the first audio confirmation for each supported model warns that guarded reload starts enabled. The helper verifies Apple’s running Bluetooth service, checks that it is at least 30 seconds old and refuses a signal with the default termination behavior. It targets that same service instance before capture and after removing the temporary preference. It never retries against a replacement, resets the radio or installs a profile. A successful request cannot guarantee that macOS applied or cleared the setting. Avoid live tests if a Bluetooth interruption would be disruptive.

## Installation and controls

1. If Glide asks for Apple PacketLogger, download [Additional Tools for Xcode](https://developer.apple.com/download/all/?q=Additional%20Tools%20for%20Xcode) from Apple and open the disk image. Keep it mounted through installation. You can also put PacketLogger.app in Applications. Glide includes no Apple software. Setup never downloads or installs a logging profile.
2. Choose **Quit & Install…** or **Quit & Update…**. Glide opens the bundled package in macOS Installer and quits. Administrator approval installs the matching Glide app in Applications, an on-demand helper, a virtual audio driver and a private copy of the verified PacketLogger runtime from your Mac. The package is unsigned and the app is ad hoc signed. Neither is notarized. Only install software you trust.
3. Reopen **Glide** from Applications. Setup checks that the helper accepts this build over XPC and that Core Audio sees the virtual input. If prompted, finish calls and recordings before choosing **Restart Audio**. Playback, calls and recordings across the Mac will briefly stop. Glide checks for the input again automatically. Choose **Later** to defer, then return to **Microphone → Restart Audio…** or wait for a normal Mac restart.
4. Choose **Pair… → Find Remote** if needed. Hold **Back + Volume Up** (clickpad models) or **Menu + Volume Up** (first generation) near the Mac for five seconds and choose **Connect**. Accept the macOS pairing request for your remote.
5. For virtual input, select **Glide Microphone** in the receiving app and enable **Microphone → Unmute while holding Siri**. You can also choose **Buttons → Siri → Unmute Glide Microphone while held**, save and confirm. Glide leaves the default input and output unchanged. If the input is missing, use **Check Again** after your next normal startup.

For [local dictation](../README.md#local-dictation-preview) in the TinyASR preview, enable **Transcriptions → Dictate in English** instead. Glide pauses the saved Siri shortcut and keeps the virtual input muted. macOS may ask you to grant Accessibility again.

Holding Siri in virtual input mode opens the microphone independently of the shortcut’s hold delay. Release sends silence. **Microphone → Test…** pauses the shortcut and virtual input while it runs the local meter. This test never reloads Bluetooth settings. **Test with Reload…** requests a guarded settings reload for just the next test hold. Use **Test Again…** to confirm another reload. Stopping the test or changing remotes cancels an unused request. **Stop Test** returns to normal controls.

Enable [Tap to toggle](../README.md#tap-to-toggle) on the active **Microphone** or **Transcriptions** tab to keep receiving audio after a short press. Tap duration is the configured hold delay capped at 400 ms. The next press stops capture immediately, including during startup. Continuous mode never queues a start during cleanup. A 55-second session limit leaves time for PacketLogger to exit before the helper’s independent deadline. Silence or an early end to a burst does not trigger a Bluetooth reload or a new session.

When testing a clickpad remote, tap once, release, wait for the circled microphone, then say a new phrase several seconds later. Check the waveform in virtual microphone mode or the typed phrase in a disposable document for dictation. A short tail of audio just after releasing Siri is insufficient evidence of hands-free operation. Stop with a second tap and check that the icon clears and no further audio or text follows the final phrase.

**Reload Bluetooth settings on hold** applies to the selected model on this Mac. With tap mode enabled, the switch reads **Reload Bluetooth settings on start**. Previously enabled models keep their reload setting. Switching between virtual input and dictation preserves it. If you turn reload off, it stays off even after you disable and re-enable audio.

## What runs on your Mac

The on-demand helper accepts the exact app build packaged with it. Glide checks access on each XPC connection before requesting capture. A failed access check starts no Bluetooth diagnostics. Each confirmed meter hold or enabled Siri session requests system-wide live Bluetooth diagnostics for up to one minute. Other Bluetooth traffic may be visible to PacketLogger. The helper refuses existing diagnostics, filters for speech from the selected model and requests cleanup on release, disconnect or timeout. Glide keeps audio in memory and does not save packet traces. Other apps using the virtual input can hear and record audio while it is unmuted.

The TinyASR preview can transcribe without detecting a text field. Open **Transcriptions** to see a live draft. On release, Glide replaces this Mac’s clipboard with the single-line transcript and sends Command-V to the original foreground app at its current focus. It never reads the clipboard or presses Return. Hands-free dictation pastes each settled phrase. Draft text stays in Glide. Secure input blocks automatic paste. Switching apps cancels pending pastes and stops hands-free dictation.

Glide saves recognized text in `~/Library/Application Support/Glide/Transcriptions` even when automatic paste is blocked or nothing accepts it. **Transcriptions** shows the newest session first. Click an entry’s copy button to copy its text or Control-click it and choose **Delete…**. Glide cannot recover unsaved past sessions.

For clickpad models, Glide checks that the audio interface matches the paired button device. During an enabled or test hold, the app sends a single experimental input-enable byte only to the matching microphone feature report. It allows up to ten seconds for the first frame. Releasing Siri cancels the wait. The helper pins the Bluetooth link and ATT attribute for the hold. When PacketLogger redacts the address, only a single connected Siri Remote and three consecutive matching Opus envelopes qualify. This fallback infers the source from packet structure and sequence numbers. If another wireless Siri Remote connects, Glide requires the selected remote’s address for the rest of the hold.

The A1513 uses Speex. For the A1962, Glide looks for the [first-generation Opus format](https://github.com/a-funk/open-appleremote/blob/main/docs/PROTOCOL.md#voice-opus-frames-cut-short-by-bluez-before-hidraw) and accepts Speex only for packets that match the A1513 format. Keep the A1962 as the only connected first-generation remote to avoid mixing audio sources. Glide never substitutes the Mac’s microphone.

When a hold or tap session ends, Glide mutes and waits for the same helper session to confirm cleanup before starting another capture. **Helper didn’t confirm cleanup** means the reply was lost or timed out. **Check Bluetooth diagnostic settings** means the helper reported a cleanup failure. In either case, Glide pauses capture and turns reload off for that model. Stop testing and check Bluetooth diagnostic preferences.

For every guarded reload, the helper closes the reader and waits for PacketLogger to exit before restoring Bluetooth settings. During normal use with **Reload Bluetooth settings on hold** enabled, a new Siri press during cleanup keeps its usual shortcut timing. The microphone starts once cleanup succeeds, provided you’re still holding Siri on the same remote. Releasing before then cancels the new request.

Only confirming **Restart Audio** requests a Core Audio restart. The helper permits one attempt per helper process and refuses it during active capture or Bluetooth diagnostics. The installer and ordinary launches never restart audio automatically.

## Update or reinstall

Open the new Glide build and choose **Microphone → Quit & Update…**. The installer waits for launchd to remove the old registration before registering the new helper. Reopen Glide from Applications. The downloaded app and the installed app have different signatures, even when their version numbers match. Updates can reuse Glide’s verified private PacketLogger copy.

For a repair, select **Microphone → Quit & Reinstall…** in Applications. Glide uses the matching package in `/Library/Application Support/Glide/Microphone`. It contains Glide components and no Apple software. If this package is missing or damaged, open the downloaded Glide app and run setup again.

## Uninstall microphone support

1. Stop the microphone test, release Siri and switch any listening apps to a different input.
2. Choose **Microphone → Uninstall… → Quit & Uninstall…**. In macOS Installer, choose **Install** to run the removal package and approve it as an administrator.
3. Reopen Glide from Applications. An input still listed by Core Audio disappears on the next normal restart.

Removal unloads the Glide microphone helper and removes its launch definition, private PacketLogger runtime, virtual audio driver and audio package receipt for all users. Glide keeps the app, button mappings, original Apple tools, and the local reinstall package. A completed uninstall clears the current user’s unmute settings when Glide reopens. Canceling in Installer preserves them.

To install again, mount Additional Tools for Xcode or put PacketLogger.app in Applications and choose **Microphone → Quit & Install…**.
