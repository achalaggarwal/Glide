#!/bin/bash
# Seal the removal package into both the downloaded and the installed client
# before computing the two client hashes trusted by the audio helper.
set -euo pipefail
base="$PWD/Microphone/Installer"
app="$1"
stage="$2"
scripts="$stage/scripts"
label=local.glide.remote.Mic.Remove
flags=(-std=c11 -O2 -Wall -Wextra -Werror -mmacosx-version-min=14.0 -framework CoreFoundation -framework Security)
mkdir -p "$scripts" "$stage/resources"
xcrun clang "${flags[@]}" "$base/RemoveMicrophoneTests.c" -o "$stage/RemoveMicrophoneTests"
(cd "$stage" && ./RemoveMicrophoneTests)
xcrun clang "${flags[@]}" -arch arm64 -arch x86_64 "$base/RemoveMicrophone.c" -o "$scripts/RemoveMicrophone"
codesign --force --options runtime --timestamp=none --sign "${GLIDE_SIGN_IDENTITY:--}" "$scripts/RemoveMicrophone"
cat > "$scripts/postinstall" <<'POSTINSTALL'
#!/bin/sh -p
set -eu
exec "${0%/*}/RemoveMicrophone" "$2" "$3"
POSTINSTALL
chmod 755 "$scripts/postinstall"
pkgbuild --nopayload --scripts "$scripts" --identifier "$label" --version 1 --install-location / "$stage/Removal.pkg"
install -m 644 "$base/RemoveWelcome.html" "$base/RemoveFinish.html" "$stage/resources/"
cat > "$stage/Distribution" <<EOF_DIST
<?xml version="1.0" encoding="utf-8"?>
<installer-gui-script minSpecVersion="2">
    <title>Uninstall Glide Microphone</title>
    <options customize="never" require-scripts="false" hostArchitectures="arm64,x86_64"/>
    <domains enable_anywhere="false" enable_currentUserHome="false" enable_localSystem="true"/>
    <volume-check><allowed-os-versions><os-version min="14.0"/></allowed-os-versions></volume-check>
    <welcome file="RemoveWelcome.html" mime-type="text/html"/>
    <conclusion file="RemoveFinish.html" mime-type="text/html"/>
    <choices-outline><line choice="remove"/></choices-outline>
    <choice id="remove" title="Uninstall Glide Microphone" visible="false"><pkg-ref id="$label"/></choice>
    <pkg-ref id="$label">Removal.pkg</pkg-ref>
</installer-gui-script>
EOF_DIST
target="$app/Contents/Resources/Uninstall Glide Microphone.pkg"
productbuild --distribution "$stage/Distribution" --resources "$stage/resources" --package-path "$stage" "$target"
pkgutil --expand-full "$target" "$stage/verify"
expanded="$stage/verify/Removal.pkg"
test ! -e "$expanded/Payload"
cmp "$expanded/Scripts/postinstall" "$scripts/postinstall"
cmp "$expanded/Scripts/RemoveMicrophone" "$scripts/RemoveMicrophone"
codesign --verify --strict --all-architectures "$expanded/Scripts/RemoveMicrophone"
for arch in arm64 x86_64; do
    [[ " $(lipo -archs "$expanded/Scripts/RemoveMicrophone") " == *" $arch "* ]]
done
digest="$(shasum -a 256 "$target" | awk '{print $1}')"
plutil -insert GlideUninstallerSHA256 -string "$digest" "$app/Contents/Info.plist"
