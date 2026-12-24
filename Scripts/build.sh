#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

# Keep the default build independent of CSpeex, the helper and the driver.
if [[ "${1:-}" == --microphone ]]; then
    shift
    exec Scripts/build-audio.sh "$@"
fi

# Read overrides as data. Never source shell commands from the checkout.
identity="${GLIDE_SIGN_IDENTITY:-}"
if [[ -z "$identity" && -f .glide-sign-identity ]]; then
    identity="$(<.glide-sign-identity)"
fi

case "$*" in
    "") set -- ;;
    --universal) set -- --arch arm64 --arch x86_64 ;;
    *) echo "Usage: Scripts/build.sh [--universal | --microphone [--test]]" >&2; exit 2 ;;
esac
swift build -c release "$@" --product Glide
bin="$(swift build -c release "$@" --show-bin-path)"
stage="$(mktemp -d "$PWD/.build/GlideApp.XXXXXXXX")"
trap '/bin/rm -rf "$stage"' EXIT
app="$stage/Glide.app"
icons="$stage/AppIcon.iconset"
mkdir -p "$icons" "$app/Contents/MacOS" "$app/Contents/Resources" dist
swift Scripts/Icon.swift "$icons"
iconutil -c icns "$icons" -o "$app/Contents/Resources/AppIcon.icns"
cp Resources/Info.plist "$app/Contents/Info.plist"
if [[ -f .glide-bundle-id ]]; then
    bundle_id="$(<.glide-bundle-id)"
    [[ "$bundle_id" =~ ^[A-Za-z0-9.-]+$ ]] || { echo "Invalid .glide-bundle-id" >&2; exit 1; }
    plutil -replace CFBundleIdentifier -string "$bundle_id" "$app/Contents/Info.plist"
fi
plutil -lint "$app/Contents/Info.plist"
cp LICENSE "$app/Contents/Resources/"
install -m 755 "$bin/Glide" "$app/Contents/MacOS/Glide"
# Swift's object map embeds absolute build paths, including the home directory.
/usr/bin/strip -S "$app/Contents/MacOS/Glide"
codesign --force --options runtime --sign "${identity:--}" "$app"
codesign --verify --strict "$app"

# Install only the freshly verified bundle. Do not sign leftover resources
# in an existing app, or overwrite unrelated content in dist.
destination="$PWD/dist/Glide.app"
if [[ -e "$destination" || -L "$destination" ]]; then
    if [[ -L "$destination" || ! -f "$destination/Contents/MacOS/Glide" ]]; then
        echo "Unexpected file at $destination" >&2
        exit 1
    fi
    mv "$destination" "$stage/previous.app"
fi
if ! mv "$app" "$destination"; then
    if [[ -d "$stage/previous.app" ]]; then mv "$stage/previous.app" "$destination"; fi
    exit 1
fi
printf 'Built %s\n' "$destination"
