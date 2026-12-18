#!/bin/zsh
# Runs Scripts/uninstall.sh against a throwaway app bundle and home directory, with the
# administrator step replaced by a stub, to check what is left behind when the
# authorization is cancelled and when it succeeds.
set -euo pipefail

project_dir="${0:A:h:h}"
work_dir="$(/usr/bin/mktemp -d)"
work_dir="${work_dir:A}"
trap '/bin/rm -rf "$work_dir"' EXIT

fail() {
    print -u2 "test-uninstall: $1"
    exit 1
}

# Without the stub hook the script under test would run the real administrator step and
# uninstall the helper from this Mac, so refuse to go on.
/usr/bin/grep -q 'privileged_runner="${LIDAWAKE_PRIVILEGED_RUNNER:-/usr/bin/osascript}"' \
    "$project_dir/Scripts/uninstall.sh" || fail "Scripts/uninstall.sh has no LIDAWAKE_PRIVILEGED_RUNNER hook"
if /usr/bin/grep -v '^privileged_runner=' "$project_dir/Scripts/uninstall.sh" | /usr/bin/grep -q 'osascript'; then
    fail "Scripts/uninstall.sh calls osascript outside the LIDAWAKE_PRIVILEGED_RUNNER hook"
fi

# Builds a fake installation in $1.
make_fixture() {
    local root="$1"
    local app="$root/LidAwake.app"
    /bin/mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" \
        "$root/home/Library/Application Support/LidAwake"
    /usr/libexec/PlistBuddy -c 'Add :CFBundleIdentifier string com.kafeifei.LidAwake' \
        "$app/Contents/Info.plist" >/dev/null
    print -r -- "#!/bin/zsh
print -r -- \"app \$*\" >> ${(q)root}/calls.log" > "$app/Contents/MacOS/LidAwake"
    /bin/chmod +x "$app/Contents/MacOS/LidAwake"
    /bin/cp "$project_dir/Scripts/uninstall.sh" "$project_dir/Scripts/uninstall-privileged.applescript" \
        "$app/Contents/Resources/"
    print '{"enabled":true}' > "$root/home/Library/Application Support/LidAwake/config.json"
    print -r -- "#!/bin/zsh
print -r -- \"privileged \$*\" >> ${(q)root}/calls.log
exit \$(<${(q)root}/runner-exit-code)" > "$root/runner"
    /bin/chmod +x "$root/runner"
}

run_uninstall() {
    local root="$1"
    HOME="$root/home" LIDAWAKE_PRIVILEGED_RUNNER="$root/runner" \
        /bin/zsh "$root/LidAwake.app/Contents/Resources/uninstall.sh" >/dev/null 2>&1
}

# Authorization cancelled: nothing may be removed and the login item must be put back.
cancelled="$work_dir/cancelled"
make_fixture "$cancelled"
print 1 > "$cancelled/runner-exit-code"
if run_uninstall "$cancelled"; then
    fail "a cancelled authorization must make the uninstall fail"
fi
[[ -x "$cancelled/LidAwake.app/Contents/MacOS/LidAwake" ]] || fail "cancelled: the app was removed"
[[ -f "$cancelled/home/Library/Application Support/LidAwake/config.json" ]] || fail "cancelled: the configuration was removed"
expected_calls="app --unregister-login-item
privileged $cancelled/LidAwake.app/Contents/Resources/uninstall-privileged.applescript
app --register-login-item"
[[ "$(<"$cancelled/calls.log")" == "$expected_calls" ]] || fail "cancelled: unexpected calls:
$(<"$cancelled/calls.log")"

# Authorization granted: the app and the configuration go away.
granted="$work_dir/granted"
make_fixture "$granted"
print 0 > "$granted/runner-exit-code"
run_uninstall "$granted" || fail "granted: the uninstall failed"
[[ ! -e "$granted/LidAwake.app" ]] || fail "granted: the app is still there"
[[ ! -e "$granted/home/Library/Application Support/LidAwake" ]] || fail "granted: the configuration is still there"
expected_calls="app --unregister-login-item
privileged $granted/LidAwake.app/Contents/Resources/uninstall-privileged.applescript"
[[ "$(<"$granted/calls.log")" == "$expected_calls" ]] || fail "granted: unexpected calls:
$(<"$granted/calls.log")"

print "uninstall script checks passed."
