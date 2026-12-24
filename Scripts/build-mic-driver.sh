#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

source_dir=Microphone/Driver
output="${1:-$PWD/.build}"
flags=(-std=c11 -fblocks -mmacosx-version-min=14.0 -Wall -Wextra -Werror -Wno-unused-parameter -framework CoreFoundation)
client="${2:-}"
if [[ ! "$client" =~ ^[A-Za-z0-9.-]+$ ]]; then
    echo "Pass the signed main app identifier as the second argument." >&2
    exit 2
fi
bundle="$output/GlideRemoteMicrophone.driver"
flags+=("-DGLIDE_CLIENT_ID=\"$client\"")
executable="$bundle/Contents/MacOS/GlideMicrophone"
mkdir -p "$bundle/Contents/MacOS"
info="$bundle/Contents/Info.plist"
cp "$source_dir/Info.plist" "$info"
plutil -lint "$info"
xcrun clang "${flags[@]}" -O2 -fvisibility=hidden -bundle -framework CoreAudio \
    "$source_dir/Driver.c" "$source_dir/Properties.c" -o "$executable"
codesign --force --sign "${GLIDE_SIGN_IDENTITY:--}" "$bundle"
codesign --verify --strict "$bundle"

# Load the built bundle in a private process using a mock host. Never touch HAL.
xcrun clang "${flags[@]}" "$source_dir/DriverTests.c" -o "$output/GlideMicrophoneTests"
"$output/GlideMicrophoneTests" "$bundle"
printf 'Built %s\n' "$bundle"
