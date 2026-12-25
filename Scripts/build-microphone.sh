#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
umask 022

# Called with the freshly signed universal app.
[[ $# == 2 ]] || { echo "Use Scripts/build.sh" >&2; exit 2; }
output="$1"
bin="$2"
app="$output/Glide.app"
label=local.glide.remote.Mic
driver_name=GlideRemoteMicrophone.driver
client="$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")"
if [[ ! "$client" =~ ^[A-Za-z0-9.-]+$ ]]; then
    echo "Invalid Glide app identifier" >&2
    exit 1
fi
source_dir="$PWD/Microphone/Installer"
identity="${GLIDE_SIGN_IDENTITY:--}"

# Each signed slice has a distinct CDHash. Pin both after the final signing pass.
client_hash() {
    codesign --display --arch "$1" --verbose=4 "$app" 2>&1 |
        awk -F= '$1 == "CDHash" {print tolower($2)}'
}
arm_hash="$(client_hash arm64)"
intel_hash="$(client_hash x86_64)"
if [[ ! "$arm_hash" =~ ^[0-9a-f]{40}$ || ! "$intel_hash" =~ ^[0-9a-f]{40}$ || "$arm_hash" == "$intel_hash" ]]; then
    echo "Expected one distinct Glide CDHash per architecture." >&2
    exit 1
fi
client_rule="identifier \"$client\" and (cdhash H\"$arm_hash\" or cdhash H\"$intel_hash\")"
codesign --verify --strict --all-architectures -R="$client_rule" "$app"

stage="$(mktemp -d "$PWD/.build/GlidePackage.XXXXXXXX")"
trap '/bin/rm -rf "$stage"' EXIT

root="$stage/root"
scripts="$stage/scripts"
tools="/Library/PrivilegedHelperTools/$label"
plist="$root/Library/LaunchDaemons/$label.plist"
mkdir -p "$root$tools" "$root/Library/LaunchDaemons" "$scripts"
chmod 1755 "$root/Library/PrivilegedHelperTools"

install -m 755 "$bin/GlideMicHelper" "$root$tools/GlideMicHelper"
/usr/bin/strip -S "$root$tools/GlideMicHelper"
codesign --force --options runtime --timestamp=none --identifier "$label" --sign "$identity" "$root$tools/GlideMicHelper"
codesign --verify --strict --all-architectures "$root$tools/GlideMicHelper"
cat > "$plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key><string>$label</string>
    <key>MachServices</key><dict><key>$label</key><true/></dict>
    <key>ProgramArguments</key>
    <array>
        <string>$tools/GlideMicHelper</string>
        <string>$arm_hash</string>
        <string>$intel_hash</string>
    </array>
</dict>
</plist>
EOF
plutil -lint "$plist"
install -m 755 "$source_dir/preinstall" "$scripts/"

file_hash() {
    /usr/bin/shasum -a 256 "$1" | awk '{print $1}'
}

cat > "$scripts/postinstall" <<EOF
#!/bin/sh -p
set -eu
"\${0%/*}/InstallPacketLogger" postinstall "\$2" "\$3"
# Refresh a prior registration so launchd reads both client hashes.
if /bin/launchctl print system/$label >/dev/null 2>&1; then
    /bin/launchctl bootout system/$label
fi
exec /bin/launchctl bootstrap system /Library/LaunchDaemons/$label.plist
EOF
chmod 755 "$scripts/postinstall"

# Register only the verified helper and daemon definition,
# including the two slices of the one client this package trusts.
plist_hash="$(file_hash "$plist")"
helper_hash="$(file_hash "$root$tools/GlideMicHelper")"
build_package() {
    local name="$1" identifier="$2"
    shift 2
    local flags=(-Wall -Wextra -Werror -O2 -std=c11 -mmacosx-version-min=14.0 -arch arm64 -arch x86_64
        "-DGLIDE_PLIST_HASH=\"$plist_hash\"" "-DGLIDE_HELPER_HASH=\"$helper_hash\"")
    flags+=("-DGLIDE_APP_ID=\"$client\"" "-DGLIDE_APP_ARM_HASH=\"$arm_hash\"" "-DGLIDE_APP_INTEL_HASH=\"$intel_hash\"")
    xcrun clang "${flags[@]}" -framework CoreFoundation -framework Security \
        "$source_dir/InstallPacketLogger.c" -o "$scripts/InstallPacketLogger"
    codesign --force --options runtime --timestamp=none --sign "$identity" "$scripts/InstallPacketLogger"
    codesign --verify --strict --all-architectures "$scripts/InstallPacketLogger"
    pkgbuild --identifier "$identifier" --version 1 --install-location / --ownership recommended \
        --root "$root" --scripts "$scripts" "$@" "$stage/$name.pkg"

    # Inspect only the archive. Installation requires a separate administrator action.
    pkgutil --expand-full "$stage/$name.pkg" "$stage/$identifier"
    local payload="$stage/$identifier/Payload"
    cmp "$payload/Library/LaunchDaemons/$label.plist" "$plist"
    cmp "$payload$tools/GlideMicHelper" "$root$tools/GlideMicHelper"
    local checker="$stage/$identifier/Scripts/InstallPacketLogger"
    cmp "$checker" "$scripts/InstallPacketLogger"
    for file in "$payload/Applications/Glide.app/Contents/MacOS/Glide" "$payload$tools/GlideMicHelper" \
                "$payload/$driver/Contents/MacOS/GlideMicrophone" "$checker"; do
        local architectures
        architectures="$(lipo -archs "$file")"
        for arch in arm64 x86_64; do
            [[ " $architectures " == *" $arch "* ]] || { echo "Missing $arch in $file" >&2; exit 1; }
        done
    done
    codesign --verify --strict --all-architectures "$payload$tools/GlideMicHelper"
    codesign --verify --strict --all-architectures -R="$client_rule" "$payload/Applications/Glide.app"
    if find "$payload" \( -iname '*packetlogger*' -o -iname 'PacketDecoder*' -o -iname '*.mobileconfig' \) -print -quit | grep -q .; then
        echo "Refusing to distribute Apple tools or a configuration profile." >&2
        exit 1
    fi
    codesign --verify --strict --all-architectures "$payload/$driver"
    lsbom -p fugM "$stage/$identifier/Bom" | awk '
        $(NF-2) != 0 || $(NF-1) != 0 || $NF !~ /^[-d]rwxr-xr-[tx]$|^-rw-r--r--$/ { print "Unexpected payload permissions:", $0; bad=1 }
        END { if (bad || !NR) exit 1 }
    '
}

components="$stage/components.plist"
cp "$source_dir/components.plist" "$components"
driver="Library/Audio/Plug-Ins/HAL/$driver_name"
mkdir -p "$root/Applications"
/usr/bin/ditto --norsrc --noextattr --noacl "$app" "$root/Applications/Glide.app"
plutil -replace 0.RootRelativeBundlePath -string "$driver" "$components"
plutil -insert 1 -json '{"RootRelativeBundlePath":"Applications/Glide.app","BundleIsRelocatable":false,"BundleIsVersionChecked":false,"BundleHasStrictIdentifier":true,"BundleOverwriteAction":"upgrade"}' "$components"
Scripts/build-mic-driver.sh "$stage/driver" "$client"
plutil -lint "$components"
bundle="$stage/driver/$driver_name/Contents"
mkdir -p "$root/$driver/Contents/MacOS" "$root/$driver/Contents/_CodeSignature"
install -m 644 "$bundle/Info.plist" "$root/$driver/Contents/"
install -m 644 "$bundle/_CodeSignature/CodeResources" "$root/$driver/Contents/_CodeSignature/"
install -m 755 "$bundle/MacOS/GlideMicrophone" "$root/$driver/Contents/MacOS/"
codesign --verify --strict "$root/$driver"
build_package "Glide Microphone" "$label" --component-plist "$components"

# Give people the Apple download link before asking for admin approval.
# The signed runtime is checked again in preinstall before any file changes.
mkdir -p "$stage/resources"
install -m 644 "$source_dir/Welcome.html" "$source_dir/Finish.html" "$stage/resources/"
mv "$stage/Glide Microphone.pkg" "$stage/GlideAudio.pkg"
setup_label="$label.Setup"
build_product() {
    local destination="$1" check="$2" setup_ref="" setup_file=""
    if [[ "$3" == "with-cache" ]]; then
        setup_ref="<pkg-ref id=\"$setup_label\"/>"
        setup_file="<pkg-ref id=\"$setup_label\">GlideSetup.pkg</pkg-ref>"
    fi
    cat > "$stage/Distribution" <<EOF
<?xml version="1.0" encoding="utf-8"?>
<installer-gui-script minSpecVersion="2">
    <title>Glide</title>
    <options customize="never" require-scripts="false" hostArchitectures="arm64,x86_64"/>
    <domains enable_anywhere="false" enable_currentUserHome="false" enable_localSystem="true"/>
    <volume-check><allowed-os-versions><os-version min="14.0"/></allowed-os-versions></volume-check>
    <welcome file="Welcome.html" mime-type="text/html"/>
    <conclusion file="Finish.html" mime-type="text/html"/>
    <choices-outline><line choice="glide"/></choices-outline>
    <choice id="glide" title="Glide" visible="false"><pkg-ref id="$label"/>$setup_ref</choice>
    <pkg-ref id="$label">GlideAudio.pkg</pkg-ref>
    $setup_file
</installer-gui-script>
EOF
    productbuild --distribution "$stage/Distribution" --resources "$stage/resources" \
        --package-path "$stage" "$destination"
    pkgutil --expand-full "$destination" "$check"
    cmp "$check/Resources/Welcome.html" "$source_dir/Welcome.html"
    cmp "$check/Resources/Finish.html" "$source_dir/Finish.html"
    diff -r "$stage/$label/Payload" "$check/GlideAudio.pkg/Payload"
    diff -r "$stage/$label/Scripts" "$check/GlideAudio.pkg/Scripts"
    if LC_ALL=C grep -arEl '/Users/|/private/(tmp|var/folders)/|/\.build/' "$check"; then
        echo "Unexpected local path in microphone installer." >&2
        exit 1
    fi
}

# Both products install the same pinned client. Only the download adds a
# separate receipt for reinstalling after the helper and driver are removed.
setup_root="$stage/setup-root"
setup_scripts="$stage/setup-scripts"
cache="$setup_root/Glide/Microphone"
mkdir -p "$cache" "$setup_scripts"
build_product "$cache/Glide.pkg" "$stage/reinstall" audio-only
test ! -e "$stage/reinstall/GlideSetup.pkg"
setup_hash="$(file_hash "$cache/Glide.pkg")"
manifest="$cache/Info.plist"
plutil -create xml1 "$manifest"
plutil -insert SHA256 -string "$setup_hash" "$manifest"
plutil -insert ClientHashes -json "[\"$arm_hash\",\"$intel_hash\"]" "$manifest"
plutil -lint "$manifest"
chmod 644 "$cache/Glide.pkg" "$manifest"
info_hash="$(file_hash "$manifest")"

# Install only under Application Support, leaving its ownership untouched.
# Validate each ancestor before writing and both files again after installation.
xcrun clang -Wall -Wextra -Werror -O2 -std=c11 -mmacosx-version-min=14.0 -arch arm64 -arch x86_64 \
    "-DGLIDE_SETUP_HASH=\"$setup_hash\"" "-DGLIDE_SETUP_INFO_HASH=\"$info_hash\"" \
    "$source_dir/CheckSetupCache.c" -o "$setup_scripts/CheckSetupCache"
codesign --force --options runtime --timestamp=none --sign "$identity" "$setup_scripts/CheckSetupCache"
for phase in preinstall postinstall; do
    cat > "$setup_scripts/$phase" <<EOF
#!/bin/sh -p
set -eu
exec "\${0%/*}/CheckSetupCache" "$phase" "\$2" "\$3"
EOF
    chmod 755 "$setup_scripts/$phase"
done
pkgbuild --identifier "$setup_label" --version 1 --install-location "/Library/Application Support" \
    --root "$setup_root" --ownership recommended --scripts "$setup_scripts" "$stage/GlideSetup.pkg"

build_product "$output/Glide.pkg" "$stage/verified" with-cache
verified="$stage/verified/GlideSetup.pkg"
diff -r "$setup_root" "$verified/Payload"
diff -r "$setup_scripts" "$verified/Scripts"
codesign --verify --strict --all-architectures "$verified/Scripts/CheckSetupCache"
architectures="$(lipo -archs "$verified/Scripts/CheckSetupCache")"
for arch in arm64 x86_64; do
    [[ " $architectures " == *" $arch "* ]] || { echo "Missing $arch in cache checker" >&2; exit 1; }
done
lsbom -p fugM "$verified/Bom" | awk '
    $(NF-2) != 0 || $(NF-1) != 0 || $NF !~ /^drwxr-xr-x$|^-rw-r--r--$/ { print "Unexpected cache permissions:", $0; bad=1 }
    $NF == "-rw-r--r--" && $1 !~ /\/\._/ { files++ }
    END { if (bad || files != 2) exit 1 }
'
