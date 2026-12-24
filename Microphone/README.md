# A1513 microphone preview

Open **Microphone** in the standard Glide app. Audio works with the original black Siri Remote, model A1513. Look for the glass touch surface and a Menu button without a white ring. If the tab is missing, quit Glide and replace the earlier 0.4.0 app with [build 9](https://github.com/achalaggarwal/Glide/releases/download/v0.4.0/Glide-0.4.0-macOS.zip).

## Before you test

**Live capture can interrupt Bluetooth devices.** The microphone starts off. An earlier development build captured A1513 audio and delivered it to a separate Core Audio client. During a later hardware test, the Mac’s Bluetooth service crashed and a reload signal from the previous helper interrupted its recovery. The initial crash remains unexplained.

This version removes the service signal. The helper synchronizes and checks a temporary preference, but cannot confirm when the running Bluetooth service applies or clears it. Live speech and diagnostics cleanup with this version still need hardware verification. A hold may time out without receiving audio. Avoid live tests on a Mac that depends on an uninterrupted Bluetooth connection.

## Installation and controls

1. If Glide asks for Apple PacketLogger, download [Additional Tools for Xcode](https://developer.apple.com/download/all/?q=Additional%20Tools%20for%20Xcode) from Apple and open the disk image. Keep it mounted through installation. You can also put PacketLogger.app in Applications. Glide includes no Apple software and requires no configuration profile.
2. In **Microphone**, choose **Set Up Microphone… → Quit & Install**. Glide opens the bundled package in macOS Installer and quits. Administrator approval installs the matching Glide app in Applications, an on-demand helper, a virtual audio driver and a private copy of the verified PacketLogger runtime from your Mac. The package is unsigned and the app is ad hoc signed. Neither is notarized. Only install software you trust.
3. Reopen **Glide** from Applications. Choose **Pair… → Find Remote** if needed. Hold **Menu + Volume Up** near the Mac for five seconds and choose **Connect**. Accept the macOS pairing request for your remote.
4. Select **Glide Microphone** in the receiving app. Glide leaves the default input and output unchanged. If the input is missing, use **Check Again** after your next normal startup.
5. Enable **Microphone → Unmute while holding Siri**. You can also use **Buttons → Siri → Unmute Glide Microphone while held**, save and confirm. Your existing shortcuts stay assigned. macOS may ask you to grant Accessibility again for keyboard and pointer control.

Holding Siri unmutes the virtual input immediately, independently of the shortcut’s hold delay. Release sends silence. **Microphone → Test…** runs a local meter instead of sending the shortcut and audio to other apps. **Stop Test** returns to normal controls.

## What runs on your Mac

The on-demand helper accepts the exact app build packaged with it. Each confirmed meter hold or enabled Siri hold requests system-wide live Bluetooth diagnostics for up to one minute. Other Bluetooth traffic may be visible to PacketLogger. The helper refuses existing diagnostics, filters for A1513 speech and requests cleanup on release, disconnect or timeout. Glide keeps audio in memory and does not save packet traces. Other apps using the virtual input can hear and record audio while it is unmuted.

If Glide reports a diagnostics cleanup failure, stop testing. Check the Bluetooth diagnostic preferences before continuing. The app never sends a signal to the Bluetooth service or restarts Core Audio.

## Repair or update

The audio helper checks the exact app installed with it. When replacing Glide with a new download, open **Microphone** and run setup again. The installer can reuse an existing verified Apple runtime. If you removed the helper or driver, download Glide again to restore the bundled installer.

## Remove microphone support

Turn off unmuting and quit Glide. Select a different input in any app using Glide Microphone. These commands unload only Glide’s audio helper and move its installed system components into a private rollback folder. Check the paths before running them.

```sh
(
    set -eu
    service=local.glide.remote.Mic
    if launchctl print "system/$service" >/dev/null 2>&1; then
        sudo launchctl bootout "system/$service"
    fi
    backup="$(sudo mktemp -d /Library/GlideAudio-rollback.XXXXXXXX)"
    printf 'Backup folder is %s\n' "$backup"
    for path in "/Library/LaunchDaemons/$service.plist" \
                "/Library/PrivilegedHelperTools/$service" \
                "/Library/Audio/Plug-Ins/HAL/GlideRemoteMicrophone.driver"; do
        if [ -e "$path" ]; then sudo mv "$path" "$backup/"; fi
    done
    sudo pkgutil --forget "$service"
)
```

Keep Glide in Applications to continue using your button mappings. After the next normal Mac restart, verify that Glide Microphone is gone from Sound settings. The original PacketLogger app is separate.
