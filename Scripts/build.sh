#!/bin/bash
# Build only. Never install the helper, register a driver or start a live test.
set -euo pipefail
cd "$(dirname "$0")/.."
umask 022

# The previous flags remain aliases for the same app and test suite.
case "${1:-}" in --microphone|--universal) shift ;; esac
# The normal download and Homebrew install are the same universal app.
# Keep the original preview path for scripts that explicitly use --tinyasr.
destination="$PWD/dist/Glide.app"
tinyasr="$PWD/.build/tinyasr"
case "${1:-}" in
    --tinyasr) destination="$PWD/dist/TinyASR/Glide.app"; shift ;;
    --without-tinyasr) tinyasr=""; destination="$PWD/dist/Minimal/Glide.app"; shift ;;
esac
if [[ -n "$tinyasr" ]]; then
    Scripts/prepare-tinyasr.sh
    native=(-Xswiftc "-I$tinyasr/include" -Xswiftc -DGLIDE_TINYASR -Xlinker "-L$tinyasr")
fi
if [[ "${1:-}" == --test ]]; then
    shift
    if [[ -n "$tinyasr" ]]; then
        # Generate synthetic speech locally. No live microphone or remote.
        say -v Samantha -o "$tinyasr/test.aiff" 'The quick brown fox jumps over the lazy dog.'
        afconvert -f WAVE -d LEI16@16000 -c 1 "$tinyasr/test.aiff" "$tinyasr/test.wav"
        say -v Samantha -o "$tinyasr/short.aiff" 'Test two'
        afconvert -f WAVE -d LEI16@16000 -c 1 "$tinyasr/short.aiff" "$tinyasr/short.wav"
        set -- "${native[@]}" "$@"
    fi
    exec swift test "$@"
fi
[[ $# == 0 ]] || { echo "Usage: Scripts/build.sh [--without-tinyasr|--tinyasr] [--test [swift test options]]" >&2; exit 2; }

identity="${GLIDE_SIGN_IDENTITY:-}"
if [[ -z "$identity" && -f .glide-sign-identity ]]; then
    identity="$(<.glide-sign-identity)"
fi
export GLIDE_SIGN_IDENTITY="${identity:--}"

# Speex embeds __FILE__ in its diagnostics. Map only dependency sources so
# stripping debug information also leaves no local paths in either slice.
args=(-c release --arch arm64 --arch x86_64
      -Xcc "-ffile-prefix-map=$PWD/.build/checkouts=Dependencies")
if [[ -n "$tinyasr" ]]; then args+=("${native[@]}"); fi
swift build "${args[@]}"
bin="$(swift build "${args[@]}" --show-bin-path)"
# Apple and LLVM lipo parse -verify_arch arguments differently.
for file in "$bin/Glide" "$bin/GlideMicHelper"; do
    architectures="$(lipo -archs "$file")"
    for arch in arm64 x86_64; do
        [[ " $architectures " == *" $arch "* ]] || { echo "Missing $arch in $file" >&2; exit 1; }
    done
done
stage="$(mktemp -d "$PWD/.build/stage.XXXXXXXX")"
trap '/bin/rm -rf "$stage"' EXIT
output="$stage/Glide"
app="$output/Glide.app"
icons="$stage/AppIcon.iconset"
mkdir -p "$icons" "$app/Contents/MacOS" "$app/Contents/Resources" dist
swift Scripts/Icon.swift "$icons"
iconutil -c icns "$icons" -o "$app/Contents/Resources/AppIcon.icns"
info="$app/Contents/Info.plist"
cp Resources/Info.plist "$info"
bundle_id="${GLIDE_BUNDLE_ID:-}"
if [[ -z "$bundle_id" && -f .glide-bundle-id ]]; then bundle_id="$(<.glide-bundle-id)"; fi
if [[ -n "$bundle_id" ]]; then
    [[ "$bundle_id" =~ ^[A-Za-z0-9.-]+$ ]] || { echo "Invalid .glide-bundle-id" >&2; exit 1; }
    plutil -replace CFBundleIdentifier -string "$bundle_id" "$info"
fi
plutil -lint "$info"
install -m 644 LICENSE Resources/Speex-LICENSE.txt "$app/Contents/Resources/"
if [[ -n "$tinyasr" ]]; then
    plutil -insert GlideTinyASR -bool YES "$info"
    assets="$app/Contents/Resources/TinyASR"
    mkdir -p "$assets"
    install -m 644 "$tinyasr/models/en-ru-uk.tzf" "$tinyasr/models/silero_vad.onnx" \
        "$tinyasr/source/LICENSE" Resources/Silero-LICENSE.txt Resources/TinyASR-Credits.txt "$assets/"
fi
install -m 755 "$bin/Glide" "$app/Contents/MacOS/Glide"
/usr/bin/strip -S "$app/Contents/MacOS/Glide"
/bin/bash Microphone/Installer/build-removal.sh "$app" "$stage/removal"
codesign --force --options runtime --timestamp=none --sign "$GLIDE_SIGN_IDENTITY" "$app"
codesign --verify --strict --all-architectures "$app"
Scripts/build-microphone.sh "$output" "$bin"

# Seal the installer inside the distributable app. The installer contains
# this same client before embedding, so it can pin both final client slices
# without a circular dependency on the package's own bytes.
installer="$app/Contents/Resources/Glide.pkg"
mv "$output/Glide.pkg" "$installer"
digest="$(shasum -a 256 "$installer" | awk '{print $1}')"
plutil -insert GlideInstallerSHA256 -string "$digest" "$info"
codesign --force --options runtime --timestamp=none --sign "$GLIDE_SIGN_IDENTITY" "$app"
codesign --verify --strict --all-architectures "$app"
"$app/Contents/MacOS/Glide" --verify-setup

mkdir -p "$(dirname "$destination")"
if [[ -e "$destination" || -L "$destination" ]]; then
    executable="$destination/Contents/MacOS/Glide"
    if [[ -L "$destination" || ! -f "$executable" ]]; then
        echo "Unexpected file at $destination" >&2
        exit 1
    fi
    if /usr/sbin/lsof -t "$executable" >/dev/null; then
        echo "Quit the running Glide in $destination before replacing it." >&2
        exit 1
    fi
    mv "$destination" "$stage/previous.app"
fi
if ! mv "$app" "$destination"; then
    if [[ -d "$stage/previous.app" ]]; then mv "$stage/previous.app" "$destination"; fi
    exit 1
fi
printf 'Built %s\n' "$destination"
