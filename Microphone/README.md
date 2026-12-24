# A1513 microphone preview

This optional build adds a microphone to Glide for the original black Siri Remote, model A1513. Look for the glass touch surface and a Menu button without a white ring. The standard macOS ZIP includes remote controls only.

## Before you test

**Live capture can interrupt Bluetooth devices.** Use the offline tests first. An earlier development build captured A1513 audio and delivered it to a separate Core Audio client. During a later hardware test, the Mac’s Bluetooth service crashed and a reload signal from the previous helper interrupted its recovery. The initial crash remains unexplained.

This version removes the service signal. The helper synchronizes and checks a temporary preference, but cannot confirm when the running Bluetooth service applies or clears it. Live speech and diagnostics cleanup with this version still need hardware verification. A hold may time out without receiving audio. Avoid live tests on a Mac that depends on an uninterrupted Bluetooth connection.

## Build and verify

Use Xcode with Swift 5.10 or later on macOS 14 or later. From the source root, run the following commands.

```sh
./Scripts/build.sh --microphone --test
./Scripts/build.sh --microphone
```

The first command runs offline tests. A converter test uses a synthetic input file and skips if Apple’s tool is unavailable. The second builds for the current Mac’s architecture, exercises the driver with a mock host and checks the installer payload. Neither command installs software, starts a Bluetooth capture or changes the audio devices.

The isolated [Swift package](../Scripts/AudioPackage.swift) pins CSpeex. Keep `dist/Glide/Glide.app` and `dist/Glide/Glide.pkg` together. A rebuild changes the signature that the helper accepts. Only use packages you build and review yourself.

## Installation and controls

1. Obtain PacketLogger from Apple’s [Additional Tools for Xcode](https://developer.apple.com/download/all/?q=Additional%20Tools%20for%20Xcode). Mount the disk image or put PacketLogger.app in Applications. No configuration profile is required.
2. Quit Glide. Open your locally built `dist/Glide/Glide.pkg`. The installer requires administrator approval and replaces an existing Glide app in Applications. It installs the helper, a virtual audio driver and a private copy of the verified PacketLogger runtime from your Mac. Glide distributes no Apple software.
3. Open Glide and choose **Pair… → Find Remote** if needed. Hold **Menu + Volume Up** near the Mac for five seconds, then choose **Connect**. Accept the macOS pairing request for your remote.
4. Select **Glide Microphone** in the receiving app. Glide leaves the default input and output unchanged. If the input has yet to appear, use **Check Again** after your next normal startup.
5. In **Buttons → Siri**, keep your Press and Hold actions, turn on **Unmute Glide Microphone while held**, then save and confirm. The switch starts off. You can also change it under **Microphone**. Keyboard shortcuts require Accessibility permission.

Holding Siri unmutes the virtual input immediately, independently of the shortcut’s hold delay. Release sends silence. **Microphone → Test…** runs a local meter instead of sending the shortcut and audio to other apps. **Stop Test** returns to normal controls.

## What runs on your Mac

The on-demand helper accepts the exact app build packaged with it. Each confirmed meter hold or enabled Siri hold requests system-wide live Bluetooth diagnostics for up to one minute. Other Bluetooth traffic may be visible to PacketLogger. The helper refuses existing diagnostics, filters for A1513 speech and requests cleanup on release, disconnect or timeout. Glide keeps audio in memory and does not save packet traces. Other apps using the virtual input can hear and record audio while it is unmuted.

If Glide reports a diagnostics cleanup failure, stop testing. Check the Bluetooth diagnostic preferences before continuing. The app never sends a signal to the Bluetooth service or restarts Core Audio.

## Remove the preview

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

Move the preview app out of Applications. You can install the standard Glide app and keep your button mappings. After the next normal Mac restart, verify that Glide Microphone is gone from Sound settings. The original PacketLogger app is separate.
