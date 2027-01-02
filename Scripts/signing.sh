#!/bin/bash
# Shared by the app and its installer builds. Only build.sh --developer-id
# sets the release team and resolves both identities before compiling.
glide_select_identity() {
    # codesign accepts a fingerprint. productbuild takes the full common name.
    awk -v kind="$1" -v team="$GLIDE_RELEASE_TEAM" '
        /^[[:space:]]*[0-9]+\)[[:space:]]+[[:xdigit:]]+[[:space:]]+"/ && length($2) == 40 {
            fingerprint = $2
            sub(/^[^"]*"/, "")
            if ($0 !~ "^Developer ID " kind ": .+ [(]" team "[)]\"$") next
            sub(/"$/, "")
            identity = kind == "Application" ? fingerprint : $0
            count++
        }
        END {
            if (count != 1) {
                printf "Expected one valid Developer ID %s identity for %s, found %d.\n", kind, team, count > "/dev/stderr"
                exit 1
            }
            print identity
        }'
}

glide_enable_developer_id() {
    GLIDE_RELEASE_TEAM="${GLIDE_DEVELOPER_ID_TEAM:-}"
    if [[ ! "$GLIDE_RELEASE_TEAM" =~ ^[A-Z0-9]{10}$ ]]; then
        echo "Set GLIDE_DEVELOPER_ID_TEAM to your 10-character Apple team ID." >&2
        exit 2
    fi
    GLIDE_SIGN_IDENTITY="$(/usr/bin/security find-identity -v -p codesigning | glide_select_identity Application)"
    # Installer identities are not code signing identities.
    GLIDE_INSTALLER_IDENTITY="$(/usr/bin/security find-identity -v | glide_select_identity Installer)"
    export GLIDE_RELEASE_TEAM GLIDE_SIGN_IDENTITY GLIDE_INSTALLER_IDENTITY
}

glide_sign_code() {
    local target="$1"
    shift
    if [[ -n "${GLIDE_RELEASE_TEAM:-}" ]]; then
        codesign --force --options runtime --timestamp --sign "${GLIDE_SIGN_IDENTITY:?}" "$@" "$target"
        local rule="anchor apple generic and certificate leaf[subject.OU] = \"$GLIDE_RELEASE_TEAM\""
        rule+=" and certificate 1[field.1.2.840.113635.100.6.2.6] exists"
        rule+=" and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"
        codesign --verify --strict --all-architectures -R="$rule" "$target"
    elif [[ "$target" == *.driver ]]; then
        codesign --force --sign "${GLIDE_SIGN_IDENTITY:--}" "$target"
    else
        codesign --force --options runtime --timestamp=none --sign "${GLIDE_SIGN_IDENTITY:--}" "$@" "$target"
    fi
}

glide_build_product() {
    local target="$1"
    shift
    if [[ -n "${GLIDE_RELEASE_TEAM:-}" ]]; then
        productbuild --sign "${GLIDE_INSTALLER_IDENTITY:?}" --timestamp "$@" "$target"
        LC_ALL=C pkgutil --check-signature "$target" | grep -F "1. $GLIDE_INSTALLER_IDENTITY"
    else
        productbuild "$@" "$target"
    fi
}
