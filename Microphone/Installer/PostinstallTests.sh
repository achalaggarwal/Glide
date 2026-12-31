#!/bin/bash
# Exercise the exact postinstall control flow with scripted command results.
set -euo pipefail
fixture="$(mktemp -d "${TMPDIR:-/tmp}/Glide-postinstall.XXXXXXXX")"
trap '/bin/rm -rf "$fixture"' EXIT
script="$fixture/postinstall"
cat > "$script" <<'MOCK'
simulate() {
    case "$*" in
        'postinstall / /'|'print system/local.glide.remote.Mic'|'bootout system/local.glide.remote.Mic'|\
        'bootstrap system /Library/LaunchDaemons/local.glide.remote.Mic.plist') ;;
        *) exit 98 ;;
    esac
    IFS=: read -r action code <&3 || exit 99
    [ "$action" = "$1" ] || exit 99
    return "$code"
}
MOCK
sed -e 's|^".*/InstallPacketLogger"|simulate|' -e 's|/bin/launchctl|simulate|g' \
    -e 's|/bin/sleep|:|g' "$(dirname "$0")/postinstall" >> "$script"
if grep -Eq '(/bin/launchctl|/InstallPacketLogger)' "$script"; then exit 1; fi

check() {
    local name="$1" expected="$2" result=0
    shift 2
    printf '%s\n' "$@" > "$fixture/plan"
    exec 3< "$fixture/plan"
    PATH=/nonexistent /bin/sh -p "$script" fixture.pkg / / 2>"$fixture/errors" || result=$?
    if [[ "$result" != "$expected" ]] || read -r _ <&3; then
        echo "Postinstall test '$name' failed (status $result, expected $expected)." >&2
        cat "$fixture/errors" >&2
        exit 1
    fi
    exec 3<&-
}

upgrade=(postinstall:0 print:0 bootout:0)
check fresh 0 postinstall:0 print:113 bootstrap:0 print:0
check asynchronous-bootout 0 "${upgrade[@]}" print:0 print:0 print:113 bootstrap:0 print:113 print:0
check removal-in-progress 0 "${upgrade[@]}" print:113 bootstrap:5 print:113 bootstrap:37 print:113 bootstrap:0 print:0
check invalid-payload 1 postinstall:1
check ambiguous-query 5 postinstall:0 print:5
check failed-bootout 1 postinstall:0 print:0 bootout:1
check lost-visibility 1 "${upgrade[@]}" print:1
check disabled-job 5 postinstall:0 print:113 bootstrap:5
check conflicting-job 5 "${upgrade[@]}" print:113 bootstrap:5 print:0
check denied 1 "${upgrade[@]}" print:113 bootstrap:1
check retry-limit 5 "${upgrade[@]}" print:113 bootstrap:5 print:113 bootstrap:5 print:113 bootstrap:5 print:113 bootstrap:5
check stuck-removal 1 "${upgrade[@]}" $(printf 'print:0 %.0s' {1..51})
check missing-registration 1 postinstall:0 print:113 bootstrap:0 $(printf 'print:113 %.0s' {1..51})
echo "Verified microphone helper registration with simulated launchctl"
