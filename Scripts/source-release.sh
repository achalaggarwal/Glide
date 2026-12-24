#!/bin/bash
# Build both downloads from the same source snapshot, without local overrides.
set -euo pipefail
cd "$(dirname "$0")/.."

commit=$(git rev-parse --verify HEAD)
git diff --quiet "$commit" -- || { echo "Commit your changes before packaging." >&2; exit 1; }
version=$(git show "$commit:Resources/Info.plist" | plutil -extract CFBundleShortVersionString raw -o - -)
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || { echo "Expected a three-part version." >&2; exit 1; }
name="Glide-$version"
archive="$name-source.zip"
binary="$name-macOS.zip"
mkdir -p .build dist
stage="$(mktemp -d "$PWD/.build/GlideSource.XXXXXXXX")"
trap '/bin/rm -rf "$stage"' EXIT

# A tree ID avoids embedding the private commit ID as the ZIP comment.
# Limit the export to project files even if other files get committed later.
TZ=UTC git archive --format=zip --prefix="$name/" --mtime="$(git show -s --format=%cI "$commit")" \
    -o "$stage/$archive" "$commit^{tree}" -- \
    .gitattributes .gitignore .github/workflows/check.yml LICENSE README.md CONTRIBUTING.md \
    Package.swift Resources/Info.plist Scripts/Icon.swift Scripts/build.sh Scripts/source-release.sh \
    Sources/Glide Sources/GlideCore Sources/TouchBridge Tests/GlideTests Tests/GlideCoreTests \
    Resources/Speex-LICENSE.txt Scripts/AudioPackage.swift Scripts/build-audio.sh \
    Scripts/build-microphone.sh Scripts/build-mic-driver.sh Sources/GlideMicHelper \
    Sources/GlideMicIPC Sources/MicBuffer Tests/GlideMicHelperTests Microphone/README.md \
    Microphone/Driver Microphone/Installer Microphone/Sources/Glide Microphone/Tests/GlideTests \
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
    unset GLIDE_SIGN_IDENTITY
    swift test
    ./Scripts/build.sh --universal
    codesign --verify --strict dist/Glide.app
    cmp LICENSE dist/Glide.app/Contents/Resources/LICENSE
    test "$(plutil -extract CFBundleShortVersionString raw dist/Glide.app/Contents/Info.plist)" = "$version"
    test "$(plutil -extract CFBundleIdentifier raw dist/Glide.app/Contents/Info.plist)" = local.glide.remote
    # Verify the optional source build without running the app or installing
    # the package. Only the standard universal bundle goes into the download.
    ./Scripts/build.sh --microphone --test
    ./Scripts/build.sh --microphone
    test -s dist/Glide/Glide.pkg
    cmp Resources/Speex-LICENSE.txt dist/Glide/Glide.app/Contents/Resources/Speex-LICENSE.txt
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
    architectures="$(lipo -archs "$executable")"
    for arch in arm64 x86_64; do
        [[ " $architectures " == *" $arch "* ]] || { echo "Missing $arch executable." >&2; exit 1; }
    done
    if LC_ALL=C grep -aEq '/Users/|/private/(tmp|var/folders)/|/\.build/' "$executable"; then
        echo "Unexpected local path in release executable." >&2
        exit 1
    fi
    "$executable" --benchmark
)
mv "$stage/$archive" "$stage/$archive.sha256" "$stage/$binary" "$stage/$binary.sha256" dist/
printf 'Verified dist/%s and dist/%s\n' "$archive" "$binary"
