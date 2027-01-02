#!/bin/bash
# Build both downloads from the same source snapshot, without local overrides.
set -euo pipefail
cd "$(dirname "$0")/.."

output="$PWD/dist"
notary_profile=""
if [[ $# != 0 ]]; then
    if [[ $# != 2 || "$1" != --notarize || -z "${2:-}" ]]; then
        echo "Usage: Scripts/source-release.sh [--notarize KEYCHAIN_PROFILE]" >&2
        exit 2
    fi
    : "${GLIDE_DEVELOPER_ID_TEAM:?Set the Apple team ID for distribution}"
    notary_profile="$2"
    output="$output/DeveloperID"
fi

commit=$(git rev-parse --verify HEAD)
git diff --quiet "$commit" -- || { echo "Commit your changes before packaging." >&2; exit 1; }
version=$(git show "$commit:Resources/Info.plist" | plutil -extract CFBundleShortVersionString raw -o - -)
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Expected a three-part version." >&2; exit 1; }
name="Glide-$version"
archive="$name-source.zip"
binary="$name-macOS.zip"
mkdir -p .build "$output"
stage="$(mktemp -d "$PWD/.build/GlideSource.XXXXXXXX")"
trap '/bin/rm -rf "$stage"' EXIT

# A tree ID avoids embedding the private commit ID as the ZIP comment.
# Limit the export to project files even if other files get committed later.
TZ=UTC git archive --format=zip --prefix="$name/" --mtime="$(git show -s --format=%cI "$commit")" \
    -o "$stage/$archive" "$commit^{tree}" -- \
    .gitattributes .gitignore .github/workflows/check.yml LICENSE README.md CONTRIBUTING.md \
    Package.swift Package.resolved Resources/Info.plist Scripts/Icon.swift Scripts/build.sh Scripts/signing.sh Scripts/source-release.sh \
    Sources/Glide Sources/GlideCore Sources/TouchBridge Tests/GlideTests Tests/GlideCoreTests \
    Resources/Speex-LICENSE.txt Resources/Silero-LICENSE.txt Resources/TinyASR-Credits.txt Scripts/prepare-tinyasr.sh \
    Scripts/build-microphone.sh Scripts/build-mic-driver.sh Sources/GlideMicHelper \
    Sources/GlideMicIPC Sources/MicBuffer Tests/GlideMicHelperTests Microphone/README.md \
    Microphone/Driver Microphone/Installer \
    docs/glide.png docs/clickpad.png
(
    cd "$stage"
    shasum -a 256 "$archive" > "$archive.sha256"
    ditto -x -k "$archive" .
    cd "$name"
    for path in .git .glide-bundle-id .glide-sign-identity .build dist; do
        if [[ -e "$path" ]]; then echo "Unexpected file in archive: $path" >&2; exit 1; fi
    done
    test -s LICENSE && test -s docs/glide.png && test -s docs/clickpad.png && test -s CONTRIBUTING.md || exit 1
    test -x Microphone/Installer/preinstall
    test -s Resources/Speex-LICENSE.txt
    if [[ -n "$(find . \( -type l -o -iname '*.app' -o -iname '*.pkg' -o -iname '*.mobileconfig' -o -iname '*.pklg' -o -iname '*.framework' -o -iname packetlogger \) -print -quit)" ]]; then
        echo "Unexpected link, bundle, trace or runtime in source archive" >&2
        exit 1
    fi
    unset GLIDE_SIGN_IDENTITY GLIDE_BUNDLE_ID
    swift test
    ./Scripts/build.sh --test
    if [[ -n "$notary_profile" ]]; then
        ./Scripts/build.sh --developer-id
        mv dist/DeveloperID/Glide.app dist/Glide.app
    else
        ./Scripts/build.sh
    fi
    codesign --verify --strict dist/Glide.app
    cmp LICENSE dist/Glide.app/Contents/Resources/LICENSE
    test "$(plutil -extract CFBundleShortVersionString raw dist/Glide.app/Contents/Info.plist)" = "$version"
    test "$(plutil -extract CFBundleIdentifier raw dist/Glide.app/Contents/Info.plist)" = local.glide.remote
    test -s dist/Glide.app/Contents/Resources/Glide.pkg
    cmp Resources/Speex-LICENSE.txt dist/Glide.app/Contents/Resources/Speex-LICENSE.txt
    assets=dist/Glide.app/Contents/Resources/TinyASR
    cmp Resources/Silero-LICENSE.txt "$assets/Silero-LICENSE.txt"
    cmp Resources/TinyASR-Credits.txt "$assets/TinyASR-Credits.txt"
    cmp .build/tinyasr/source/LICENSE "$assets/LICENSE"
    for model in en-ru-uk.tzf silero_vad.onnx; do
        cmp ".build/tinyasr/models/$model" "$assets/$model"
    done
    cd dist
    /usr/bin/zip -Xqr "$stage/$binary" Glide.app
)
(
    cd "$stage"
    shasum -a 256 "$binary" > "$binary.sha256"
    ditto -x -k "$binary" .
    codesign --verify --strict --all-architectures Glide.app
    executable=Glide.app/Contents/MacOS/Glide
    test -x "$executable"
    verify_universal() {
        local file="$1" architectures arch
        architectures="$(lipo -archs "$file")"
        for arch in arm64 x86_64; do
            [[ " $architectures " == *" $arch "* ]] || { echo "Missing $arch in $file." >&2; exit 1; }
        done
    }
    verify_universal "$executable"
    if LC_ALL=C grep -aEq '/Users/|/private/(tmp|var/folders)/|/\.build/' "$executable"; then
        echo "Unexpected local path in release executable." >&2
        exit 1
    fi
    # Exercise the actual ZIP before publication. This mode never starts
    # remote access, opens Installer, loads an audio driver or captures sound.
    build="$(plutil -extract CFBundleVersion raw "Glide.app/Contents/Info.plist")"
    test "$("$executable" --version)" = "Glide $version (build $build)"
    test "$(plutil -extract GlideTinyASR raw Glide.app/Contents/Info.plist)" = true
    test "$("$executable" --verify-setup)" = $'Verified TinyASR English model\nVerified Glide microphone setup'
    pkgutil --expand-full Glide.app/Contents/Resources/Glide.pkg verified
    payload=verified/GlideAudio.pkg/Payload
    installed="$payload/Applications/Glide.app"
    plist="$payload/Library/LaunchDaemons/local.glide.remote.Mic.plist"
    helper="$payload/Library/PrivilegedHelperTools/local.glide.remote.Mic/GlideMicHelper"
    driver="$payload/Library/Audio/Plug-Ins/HAL/GlideRemoteMicrophone.driver"
    for item in "$installed" "$helper" "$driver" verified/GlideAudio.pkg/Scripts/InstallPacketLogger; do
        codesign --verify --strict --all-architectures "$item"
    done
    test ! -e "$installed/Contents/Resources/Glide.pkg"
    remover="Contents/Resources/Uninstall Glide Microphone.pkg"
    cmp "Glide.app/$remover" "$installed/$remover"
    pkgutil --expand-full "$installed/$remover" removal
    test ! -e removal/Removal.pkg/Payload
    codesign --verify --strict --all-architectures removal/Removal.pkg/Scripts/RemoveMicrophone
    verify_universal "$installed/Contents/MacOS/Glide"
    verify_universal "$helper"
    verify_universal "$driver/Contents/MacOS/GlideMicrophone"
    verify_universal verified/GlideAudio.pkg/Scripts/InstallPacketLogger
    verify_universal removal/Removal.pkg/Scripts/RemoveMicrophone
    diff -r Glide.app/Contents/Resources/TinyASR "$installed/Contents/Resources/TinyASR"
    cache="verified/GlideSetup.pkg/Payload/Glide/Microphone"
    test "$(shasum -a 256 "$cache/Glide.pkg" | awk '{print $1}')" = \
         "$(plutil -extract SHA256 raw "$cache/Info.plist")"
    pkgutil --expand-full "$cache/Glide.pkg" reinstall
    test ! -e reinstall/GlideSetup.pkg
    diff -r verified/GlideAudio.pkg/Payload reinstall/GlideAudio.pkg/Payload
    diff -r verified/GlideAudio.pkg/Scripts reinstall/GlideAudio.pkg/Scripts
    for field in CFBundleVersion CFBundleShortVersionString CFBundleIdentifier GlideTinyASR; do
        test "$(plutil -extract "$field" raw "$installed/Contents/Info.plist")" = \
             "$(plutil -extract "$field" raw Glide.app/Contents/Info.plist)"
    done
    index=1
    for arch in arm64 x86_64; do
        expected="$(plutil -extract "ProgramArguments.$index" raw "$plist")"
        signer="$(codesign -d --arch "$arch" --verbose=4 "$installed" 2>&1 | awk -F= '$1 == "CDHash" {print $2}')"
        test -n "$signer" && test "$signer" = "$expected" || exit 1
        test "$signer" = "$(plutil -extract "ClientHashes.$((index - 1))" raw "$cache/Info.plist")"
        index=$((index + 1))
    done
    if LC_ALL=C grep -arEl '/Users/|/private/(tmp|var/folders)/|/\.build/' verified; then
        echo "Unexpected local path in embedded installer." >&2
        exit 1
    fi
    "$executable" --benchmark
    if [[ -n "$notary_profile" ]]; then
        # Submit only the verified binary. Stapling inner packages would
        # invalidate the digests sealed into the app and setup cache.
        xcrun notarytool submit "$binary" --keychain-profile "$notary_profile" \
            --wait --output-format json | tee notarization.json
        if [[ "$(plutil -extract status raw notarization.json)" != Accepted ]]; then
            echo "Apple did not accept the submission. Check the submission ID with xcrun notarytool log." >&2
            exit 1
        fi
        xcrun stapler staple Glide.app
        mkdir stapled
        ditto -c -k --keepParent Glide.app "stapled/$binary"
        cd stapled
        ditto -x -k "$binary" .
        xcrun stapler validate Glide.app
        codesign --verify --strict --all-architectures Glide.app
        spctl --assess --type execute --verbose=2 Glide.app
        Glide.app/Contents/MacOS/Glide --verify-setup
        shasum -a 256 "$binary" > "$binary.sha256"
        mv "$binary" "$binary.sha256" "$stage/"
    fi
)
mv "$stage/$archive" "$stage/$archive.sha256" "$stage/$binary" "$stage/$binary.sha256" "$output/"
printf 'Verified %s/%s and %s/%s\n' "$output" "$archive" "$output" "$binary"
