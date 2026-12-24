#!/bin/bash
# Build only. Never install the helper, register a driver or start a live test.
set -euo pipefail
cd "$(dirname "$0")/.."
umask 022

if [[ $# -gt 0 && "$1" != --test ]]; then
    echo "Usage: Scripts/build.sh --microphone [--test [swift test options]]" >&2
    exit 2
fi

# Build from the same Glide sources, keeping the extra dependency and
# build settings isolated from the default Swift package.
workspace="$PWD/.build/Audio"
mkdir -p "$workspace/Sources/Glide" "$workspace/Tests/GlideTests"
for target in Sources/{GlideCore,GlideMicHelper,GlideMicIPC,MicBuffer,TouchBridge} Tests/{GlideCoreTests,GlideMicHelperTests}; do
    ln -sfn "../../../$target" "$workspace/$target"
done
for target in Sources/Glide Tests/GlideTests; do
    ln -sfn "../../../../$target" "$workspace/$target/Controls"
    ln -sfn "../../../../Microphone/$target" "$workspace/$target/Microphone"
done
if ! cmp -s Scripts/AudioPackage.swift "$workspace/Package.swift"; then
    cp Scripts/AudioPackage.swift "$workspace/Package.swift"
fi
if [[ "${1:-}" == --test ]]; then
    shift
    exec swift test --package-path "$workspace" "$@"
fi
identity="${GLIDE_SIGN_IDENTITY:-}"
if [[ -z "$identity" && -f .glide-sign-identity ]]; then
    identity="$(<.glide-sign-identity)"
fi
export GLIDE_SIGN_IDENTITY="${identity:--}"

swift build --package-path "$workspace" -c release
bin="$(swift build --package-path "$workspace" -c release --show-bin-path)"
stage="$(mktemp -d "$workspace/stage.XXXXXXXX")"
trap '/bin/rm -rf "$stage"' EXIT
output="$stage/Glide"
app="$output/Glide.app"
icons="$stage/AppIcon.iconset"
mkdir -p "$icons" "$app/Contents/MacOS" "$app/Contents/Resources" dist
swift Scripts/Icon.swift "$icons"
iconutil -c icns "$icons" -o "$app/Contents/Resources/AppIcon.icns"
info="$app/Contents/Info.plist"
cp Resources/Info.plist "$info"
if [[ -f .glide-bundle-id ]]; then
    bundle_id="$(<.glide-bundle-id)"
    [[ "$bundle_id" =~ ^[A-Za-z0-9.-]+$ ]] || { echo "Invalid .glide-bundle-id" >&2; exit 1; }
    plutil -replace CFBundleIdentifier -string "$bundle_id" "$info"
fi
plutil -lint "$info"
install -m 644 LICENSE Resources/Speex-LICENSE.txt "$app/Contents/Resources/"
install -m 755 "$bin/Glide" "$app/Contents/MacOS/Glide"
/usr/bin/strip -S "$app/Contents/MacOS/Glide"
codesign --force --options runtime --timestamp=none --sign "$GLIDE_SIGN_IDENTITY" "$app"
codesign --verify --strict "$app"
Scripts/build-microphone.sh "$output" "$bin"

# Keep an exact app and installer pair. The helper pins this app’s hash.
destination="$PWD/dist/Glide"
if [[ -e "$destination" || -L "$destination" ]]; then
    executable="$destination/Glide.app/Contents/MacOS/Glide"
    if [[ -L "$destination" || ! -f "$executable" ]] ||
       [[ -n "$(find "$destination" -mindepth 1 -maxdepth 1 ! -name Glide.app ! -name Glide.pkg ! -name .DS_Store -print)" ]]; then
        echo "Unexpected files in $destination" >&2
        exit 1
    fi
    if /usr/sbin/lsof -t "$executable" >/dev/null; then
        echo "Quit the running Glide in $destination before replacing it." >&2
        exit 1
    fi
    mv "$destination" "$stage/previous"
fi
if ! mv "$output" "$destination"; then
    if [[ -d "$stage/previous" ]]; then mv "$stage/previous" "$destination"; fi
    exit 1
fi
printf 'Built %s\n' "$destination"/*
