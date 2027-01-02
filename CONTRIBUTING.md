# Contributing to Glide

## Working locally

Glide 0.6.1 (build 22) includes TinyASR by default. Install Xcode and stable Rust through [rustup](https://rustup.rs/). The build prefers rustup when available. Install both macOS targets, then run the minimal and TinyASR test suites before building the universal app.

```sh
rustup target add aarch64-apple-darwin x86_64-apple-darwin
swift test
Scripts/build.sh --test
Scripts/build.sh
dist/Glide.app/Contents/MacOS/Glide --verify-setup
dist/Glide.app/Contents/MacOS/Glide --diagnose
dist/Glide.app/Contents/MacOS/Glide --benchmark
```

| Build | App | Tests |
| --- | --- | --- |
| `Scripts/build.sh` | `dist/Glide.app` | `Scripts/build.sh --test` |
| `Scripts/build.sh --tinyasr` | `dist/TinyASR/Glide.app` | `Scripts/build.sh --tinyasr --test` |
| `Scripts/build.sh --without-tinyasr` | `dist/Minimal/Glide.app` | `swift test` |

`Scripts/build.sh` runs `xcodebuild` on Xcode’s `Glide-Package` scheme for Apple silicon and Intel, then assembles and signs the app and its microphone tools. Open `Package.swift` in Xcode and run the `Glide` scheme on My Mac for the minimal configuration. Use the script for a complete app bundle with the installer and speech models.

The explicit `--tinyasr` alias keeps the previous output path. The minimal build includes controls and virtual audio without Rust or speech models. Quit Glide before replacing a running copy. Automated tests use synthetic input and inspect generated Quartz events in memory. They need no paired remote.

The diagnostic checks Accessibility, Input Monitoring, touch framework symbols, matching HID interfaces and remote battery levels without claiming the remote. When the installed helper matches, it also checks access over XPC without starting capture. Run `/Applications/Glide.app/Contents/MacOS/Glide --diagnose` to check the installed client. A terminal process may report a different permission state from the running app. The benchmark constructs events in memory and excludes Bluetooth transport, scheduling and system event delivery.

## TinyASR

The first default build fetches [dkaraush/tinyasr at the pinned revision](https://github.com/dkaraush/tinyasr/tree/c2e03f26442ab2e4b9e14c3919a85eede2f86d84), [Telegram’s TinyASR model](https://huggingface.co/TelegramMessenger/TinyASR) (`en-ru-uk.tzf`) and [Silero VAD](https://github.com/snakers4/silero-vad) into `.build/tinyasr`. Glide uses English recognition. The script verifies both compressed assets against SHA-256 digests, builds the C API offline for arm64 and x86_64 and bundles the models, licenses and credits in `Glide.app/Contents/Resources/TinyASR`. The app needs no first-run model download. Keep the [README](README.md#contributing-and-credits) and [bundled credits](Resources/TinyASR-Credits.txt) in sync when updating the pin.

The native tests use macOS’s Samantha voice to exercise synthetic speech through Speex, TinyASR and an in-memory AppKit text view. Run the standard commands on an Intel Mac to check native x86_64 behavior. On Apple silicon with Rosetta, check the Intel slice separately.

```sh
Scripts/build.sh --test --arch x86_64
arch -x86_64 dist/Glide.app/Contents/MacOS/Glide --verify-setup
```

Report translated runs separately from physical Intel testing. The A3592 remote requires Apple silicon and macOS 27.2.1 or later.

The build leaves system components untouched. For live capture with an existing installation, open the new app and choose **Microphone → Quit & Update…**, then reopen Glide from Applications. The helper pins the installed client signature. To revert, choose **Hold Siri → Off**, quit Glide and use the previous release’s **Quit & Update…** to restore its matching helper.

In the TinyASR build, choose **Microphone → Hold Siri → Transcribe**. Confirm that canceling leaves the tab and mode unchanged. Confirming should open **Transcriptions** and pause the saved shortcut. Open **Transcriptions** manually in **Off** and **Raw Audio** and verify that history and **TinyASR Settings** remain accessible without changing the mode.

For a live check, select **Transcribe**, close Glide’s settings and use a disposable TextEdit document and clipboard contents. Hold Siri and speak with pauses. The floating transcript should update without taking focus, changing the clipboard or pasting. Check that even a short press stops capture on release.

Verify that only release and a positive cleanup reply allow Glide to replace the clipboard with a single line using `.currentHostOnly` and send Command-V once to the original keyboard owner. Glide must never read the clipboard or press Return. Secure input and switching apps should block automatic paste. Confirm the saved shortcut works after turning dictation off.

With TextEdit active, open Spotlight using Command-Space. Hold Siri, speak a test query and release. Check that Spotlight receives the query once without submitting it and TextEdit stays unchanged. Repeat, dismissing Spotlight before release. Check that Glide saves the transcript in **Transcriptions** without pasting into TextEdit.

Verify one **Transcriptions** entry per completed dictation, newest first, including when no editable field is detected, paste is blocked or the app ignores Command-V. Check that entries survive a relaunch, the copy button copies one entry and **Delete…** removes only the selected entry. Keep test text disposable and out of logs.

## Shared services and shutdown

Release only resources Glide owns. Exercise failure paths with private pasteboards, synthetic events, anonymous XPC listeners and test processes. Never stall or restart a shared macOS service to run these checks.

- `ClipboardWriterTests` covers a stalled clipboard, a newer copy and cancellation. Keep clipboard calls off the input loop. Check only the change count, supply text immediately and discard late replies.
- `QuitTests` and `MicrophoneAccessTests` cover sleep, session switches, idle quit and a pending hold. Release input before AppKit begins its own clipboard cleanup. Allow up to four seconds for both local device teardown and the helper reply. Test the reply in the modal run loop.
- `PacketLoggerTerminalTests` and `MeterWindowTests` cover reader exit, disconnect and the independent cleanup deadline. Abrupt process death bypasses AppKit. The helper must clean up even when the app cannot send an end request.

## Local signing

The default ad hoc signature is specific to the build. macOS can ask for Accessibility permission again after a code change. Use the same signing identity, bundle identifier and app location to help macOS recognize successive builds. See [Apple’s code signing requirements](https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements/).

Run `security find-identity -v -p codesigning` to list usable identities. To use one for this checkout, put its certificate fingerprint on one line in `.glide-sign-identity`. You can also set `GLIDE_SIGN_IDENTITY` for a single build. The environment variable takes precedence. A new signing identity can require a fresh approval.

The default bundle identifier is `local.glide.remote`. An existing checkout can keep its old identifier by placing it in `.glide-bundle-id`. Set `GLIDE_BUNDLE_ID` to override it for one build. Both local files are ignored by Git and excluded from source archives. Neither file needs a private key or password.

## Developer ID

Use a Mac with one valid [Developer ID Application and Developer ID Installer](https://developer.apple.com/help/account/certificates/create-developer-id-certificates/) identity for the same team in Keychain. Set `GLIDE_DEVELOPER_ID_TEAM` to the team's ten-character ID. Run `Scripts/build.sh --developer-id` to build `dist/DeveloperID/Glide.app` locally with Xcode. It uses `local.glide.remote`, ignores local overrides, timestamps the signed code and signs the install, reinstall and removal packages before recording their hashes. This command does not submit the app to Apple.

For a downloadable release, store a profile for the same team once using `xcrun notarytool store-credentials`. From a clean checkout with `GLIDE_DEVELOPER_ID_TEAM` set, run `Scripts/source-release.sh --notarize PROFILE`, replacing `PROFILE` with that Keychain profile name. The script builds from HEAD, submits the verified binary ZIP to [Apple’s notary service](https://developer.apple.com/documentation/security/customizing-the-notarization-workflow), staples the ticket to Glide and checks the repackaged app with Gatekeeper. It writes the ZIPs and checksums to `dist/DeveloperID/`. Nothing is published.

## Code map

- [GlideCore](Sources/GlideCore) translates button reports and touch samples into actions. Keep timing and gesture decisions testable independently of macOS.
- [Glide](Sources/Glide) owns the menu bar app, settings, device lifecycle and output. Keep file reads, process launches and app lookups off the per-frame input path.
- [RemotePairing](Sources/Glide/RemotePairing.swift) owns the temporary CoreBluetooth search. [RemoteAdvertisement](Sources/GlideCore/RemoteAdvertisement.swift) matches manufacturer records. [RemoteReader](Sources/Glide/RemoteReader.swift) detects the macOS button interface independently of the scan.
- [TouchBridge](Sources/TouchBridge) isolates the private multitouch interface. Check for unavailable symbols and keep button handling independent of touch and battery updates.

## Testing changes

Include the remote model, macOS version, reproduction steps and expected behavior in bug reports. Remove app names, file paths, commands and personal mappings before sharing diagnostics.

Check **Pair…** with and without a charging cable. Opening the sheet alone must not request Bluetooth access. Check **Find Remote**, cancellation, retry, and the **Bluetooth Settings…** route with discovery denied. Confirm that an unnamed matching remote appears and unrelated devices stay hidden. A cable or a CoreBluetooth link alone must never count as a working button connection. Use invented serial numbers and addresses in tests.

Check that the 45-second search starts after permission is granted. Repeat broadcasts should refresh a row. It should expire five seconds after the last sighting, even after scanning stops. Distinguish Glide’s 30-second timeout from an explicit Bluetooth failure, a dropped connection, and a connection still waiting for macOS to enable buttons. A different model or a failure to open the button interface should keep the sheet open.

While a clickpad connection is pending, simulate a new CoreBluetooth identifier with the same model and full six-byte pairing address. Verify exactly one retry. A matching suffix alone, a different model, or a broadcast after cancellation must never trigger a retry.

Check **Previously paired with Apple TV?** with **Skip Reset** and **Buttons Released**. You can test the countdown without physically resetting a remote. Back out or cancel mid-countdown, then reopen the guide. No timer should start discovery. Only **Find Remote** starts the guided search. After a successful connection, verify **Test Buttons** opens **Test** with output suppressed. Direct pairing should still dismiss the sheet automatically.

With the remote disconnected, click each illustrated control in both layouts. Check that the editor opens for the intended button, including both halves of the volume rocker, the four clickpad directions and the side Siri button. Cancel each edit to preserve your mappings.

Check that the Siri editor links to **Microphone**. In **Keyboard shortcut**, compare all eight presets with **Glide Help** and verify manual entry and **Record** still work for buttons and swipes.

For hardware changes, verify the generation and model number on both initial connection and reconnect. Check the button highlights and touch grid in **Test**. Then leave **Test** and check a tap, a physical drag and a held modifier. On 1st-generation models, check right-edge scrolling. Switch apps during a press and confirm release clears the original action. Check that pausing Glide releases the device.

On clickpad models (2nd generation or later), check each ring direction and the center in **Test**, then separately check swiping and circular scrolling. Hold the side Siri button and confirm its highlight clears on release. Verify whether volume, mute and playback trigger exactly once. Skip Power if you cannot risk sleeping the Mac. Report the model and product ID from `--diagnose` with any failure. No Bluetooth recordings are needed.

## Siri Remote microphone

The [microphone](Microphone/README.md) is part of the main Swift package. Run both [test suites](#working-locally) for audio changes. Keep Bluetooth service signals, radio resets, audio service restarts and real device holds out of automated tests. Exercise the restart request only with a mock executor. Check that the first launch and installer return open Microphone, ordinary launches open Buttons and setup never changes the user’s microphone opt-in. Never submit device identifiers, live traces, audio or Apple tools.

For offline audio tests, cover A1513 Speex, A1962 Opus and its strict Speex fallback, and the shared clickpad Opus format for A2540, A2854 and A3592. Reject malformed packets and unrelated sources. Check that changing models never transfers microphone or reload consent.

Simulate no frames for about 1.5 seconds after the helper is ready. With reload enabled, **Raw Audio** and **Transcribe** may retry once per physical hold on A2540, A2854 and A3592. Require PacketLogger detachment and positive cleanup before a fresh attempt. Preserve the original deadline, shortcut and dictation target. Verify that any frame, release, remote change, failed or missing receipt, or disabled reload prevents the retry. An old callback must never restart a later hold. Exclude both meter tests and first-generation models, which can signal release in the audio stream.

For a manual reload test, use the matching installed app and helper only when a Bluetooth interruption is safe. When testing an A1962, disconnect other first-generation remotes. Check the Bluetooth service PID and start time before testing. Verify **Test…** never reloads, then try **Test with Reload…** and **Test Again…**. Each meter reload requires confirmation. Choose **Stop Test**, then **Microphone → Hold Siri → Raw Audio**. Confirm reload is on before testing guarded holds. Hold Siri until the virtual input is live, release and immediately repeat. Stop on any disconnect or cleanup error.

Check the first audio confirmation warns about guarded reload and defaults it on for each supported model. Existing audio users should retain their reload choice. Verify an explicit Off survives disabling and re-enabling audio, and changing between virtual input and dictation leaves the reload setting unchanged.

Verify audio on each hold, mute on release, an unchanged service instance and no leftover `HCITraces` preference. In the local system log, PacketLogger’s XPC peer should disconnect before live HCI tracing switches off. Check this order on A1513 even when the release arrives in the audio stream. If the service restarts, the 30-second startup guard must still reject a reload.

## Prepare a release

Ship new features in the standard Glide app. Test their entry points in the downloaded build. Use runtime opt-in for features that need extra permissions or setup. Update the version and build in `Resources/Info.plist`.

Check all five website preview tabs against the release build for both remote types. The website and README share `docs/clickpad.png` and `docs/glide.png` for Buttons. Add `-trackpad`, `-microphone`, `-transcriptions` or `-test` before the extension for the other views. Use 1444 × 1132 sRGB captures with sample data. If the native tabs move, realign `.app-tabs` in `docs/index.html`. Verify that clicking each tab or opening a feature selects the matching image on both remotes.

From a clean Git checkout, run `Scripts/source-release.sh`. It exports HEAD, runs `swift test` and `Scripts/build.sh --test`, then packages the default universal app with TinyASR. It compares models, licenses and credits in the downloaded app and installer payload and verifies both architectures for the app, helper, driver and installer tools.

The unpacked app’s `--verify-setup` check loads the bundled model and verifies the Microphone tab, an off-by-default microphone and an intact installer. It stages a temporary copy without opening Installer or accessing hardware. The script also checks both client signatures against the helper’s pins, checks for local paths and runs an offline benchmark. It leaves your local `dist/Glide.app` alone.

The build embeds an administrator-only removal package in the client before signing. It exercises removal in a non-root fixture directory with service and preference calls stubbed. The install package contains that signed client. This lets the helper pin both architecture signatures of the installed app. After adding the installer and its digest, the script signs the download again. A second component installs a root-owned copy of the same setup package and its digest for reinstall. It excludes itself and the Apple runtime. Changing the installed client requires rebuilding the package.

The [postinstall script](Microphone/Installer/postinstall) waits for launchd to remove the old job, registers the replacement and verifies its presence. Setup checks the running client’s access over XPC. Each capture checks its own connection before sending `begin`. After `begin`, only a positive cleanup reply from that connection can clear the hold.

Use the versioned `-macOS.zip` and `-source.zip` files and matching SHA-256 checksums from the [Developer ID](#developer-id) run in `dist/DeveloperID/`. The default CI run creates an ad hoc test build in `dist/`. Review the source, commit metadata and screenshots for personal data before publishing. Use generic sRGB for screenshots to avoid embedding display hardware profiles.

Once the release is public, download the published macOS ZIP and compare it with the tested archive. Update both README download links, release notes and checksums. Update `version` and `sha256` in `Casks/glide.rb` together using that ZIP’s SHA-256. The tap follows `main`, so publish the cask update only after the download works. Test the [Homebrew commands](README.md#homebrew) on a clean Mac and verify the app version before uninstalling. Keep microphone installation and removal in Glide so cask upgrades preserve the optional audio components.

The [GitHub Actions workflow](.github/workflows/check.yml) runs the minimal tests, TinyASR tests and universal build on both Apple silicon and Intel runners. Each runner exercises its native slice without Bluetooth hardware. The workflow has read-only repository access and does not publish releases. For a downloadable binary, review [Apple’s Developer ID and notarization guidance](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution) before distributing the app.
