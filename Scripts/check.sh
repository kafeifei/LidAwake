#!/bin/zsh
set -euo pipefail

project_dir="${0:A:h:h}"
cd "$project_dir"

if /usr/bin/grep -n "/Users/" \
    Sources/**/*.swift \
    Scripts/check-installed-volume-keys.swift \
    Scripts/extract-release-notes.sh \
    Scripts/upload-r2.sh \
    Scripts/verify-appcast.swift \
    .github/workflows/*.yml \
    Resources/*.plist \
    Scripts/build-app.sh \
    Scripts/install-app.sh \
    Scripts/release.sh \
    Scripts/uninstall.sh \
    README.md \
    Package.swift; then
    print -u2 "Found a user-specific absolute path."
    exit 1
fi

/usr/bin/swift test -Xswiftc -warnings-as-errors
/usr/bin/swiftc -warnings-as-errors -typecheck Scripts/check-installed-volume-keys.swift
/usr/bin/swiftc -warnings-as-errors Scripts/verify-appcast.swift -o .build/verify-appcast
"$project_dir/.build/verify-appcast" --self-test
for script in Scripts/*.sh; do
    /bin/zsh -n "$script"
done
/bin/zsh Scripts/test-uninstall.sh

sample_notes="$("$project_dir/Scripts/extract-release-notes.sh" 0.2.7 "$project_dir/CHANGELOG.md")"
if [[ "$sample_notes" != *"Mac Studio"* ]]; then
    print -u2 "extract-release-notes.sh did not return expected 0.2.7 release notes."
    exit 1
fi
if "$project_dir/Scripts/extract-release-notes.sh" 99.99.99 "$project_dir/CHANGELOG.md" >/dev/null 2>&1; then
    print -u2 "extract-release-notes.sh should fail for a missing version."
    exit 1
fi

/usr/bin/osacompile -o .build/uninstall-privileged.scpt Scripts/uninstall-privileged.applescript
/usr/bin/plutil -lint \
    Resources/Info.plist \
    Resources/com.kafeifei.LidAwake.helper.plist

compare_versions_le() {
    /usr/bin/awk -v lhs="$1" -v rhs="$2" 'BEGIN {
        n = split(lhs, a, ".")
        m = split(rhs, b, ".")
        max = (n > m) ? n : m
        for (i = 1; i <= max; i++) {
            x = (i <= n) ? a[i] + 0 : 0
            y = (i <= m) ? b[i] + 0 : 0
            if (x < y) exit 0
            if (x > y) exit 1
        }
        exit 0
    }'
}

check_update_plist() {
    local plist="$1" feed key auto_checks auto_update interval key_len expected_feed
    expected_feed="https://lidawake.kaye.fly/appcast.xml"
    feed="$(/usr/bin/plutil -extract SUFeedURL raw -o - "$plist")"
    [[ "$feed" == "$expected_feed" ]] || { print -u2 "SUFeedURL must be $expected_feed in $plist (got $feed)"; exit 1; }
    key="$(/usr/bin/plutil -extract SUPublicEDKey raw -o - "$plist")"
    [[ -n "$key" ]] || { print -u2 "SUPublicEDKey is empty in $plist"; exit 1; }
    key_len="$(print -rn -- "$key" | /usr/bin/base64 -d 2>/dev/null | /usr/bin/wc -c | /usr/bin/tr -d ' ')"
    [[ "$key_len" == "32" ]] || { print -u2 "SUPublicEDKey must decode to 32 bytes in $plist (got $key_len)"; exit 1; }
    auto_checks="$(/usr/bin/plutil -extract SUEnableAutomaticChecks raw -o - "$plist")"
    [[ "$auto_checks" == "true" ]] || { print -u2 "SUEnableAutomaticChecks must be true in $plist"; exit 1; }
    auto_update="$(/usr/bin/plutil -extract SUAutomaticallyUpdate raw -o - "$plist")"
    [[ "$auto_update" == "true" ]] || { print -u2 "SUAutomaticallyUpdate must be true in $plist"; exit 1; }
    interval="$(/usr/bin/plutil -extract SUScheduledCheckInterval raw -o - "$plist")"
    (( interval >= 3600 )) || { print -u2 "SUScheduledCheckInterval must be >= 3600 in $plist"; exit 1; }
}

min_autoupdate_version="$(/usr/bin/sed -nE 's/.*helperMinimumAutoupdateVersion[[:space:]]*=[[:space:]]*"([^"]+)".*/\1/p' "$project_dir/Sources/LidAwakeCore/LidAwakeCore.swift" | /usr/bin/head -n 1)"
current_version="$(<"$project_dir/VERSION")"
[[ "$min_autoupdate_version" =~ '^[0-9]+(\.[0-9]+)*$' ]] || { print -u2 "Invalid helperMinimumAutoupdateVersion: $min_autoupdate_version"; exit 1; }
compare_versions_le "$min_autoupdate_version" "$current_version" || { print -u2 "helperMinimumAutoupdateVersion ($min_autoupdate_version) exceeds VERSION ($current_version)"; exit 1; }

check_update_plist "$project_dir/Resources/Info.plist"

if ! /usr/bin/grep -Fq 'https://lidawake.kaye.fly/releases/v$version/' "$project_dir/Scripts/release.sh"; then
    print -u2 "Scripts/release.sh must default LIDAWAKE_DOWNLOAD_URL_PREFIX to https://lidawake.kaye.fly/releases/v\$version/"
    exit 1
fi

r2_test_dir="$project_dir/.build/r2-dry-run-test"
/bin/rm -rf "$r2_test_dir"
/bin/mkdir -p "$r2_test_dir"
print "zip" > "$r2_test_dir/LidAwake-0.2.7.zip"
print "sha" > "$r2_test_dir/LidAwake-0.2.7.zip.sha256"
print "xml" > "$r2_test_dir/appcast.xml"
for r2_tool in cf wrangler; do
    r2_dry_run_output="$(LIDAWAKE_R2_BUCKET=lidawake-test LIDAWAKE_R2_TOOL="$r2_tool" "$project_dir/Scripts/upload-r2.sh" --dry-run --skip-verify --dist-dir "$r2_test_dir" 0.2.7)"
    r2_lines=(${(f)r2_dry_run_output})
    if (( ${#r2_lines} != 3 )) ||
        [[ "${r2_lines[1]}" != *"DRY-RUN $r2_tool "*"releases/v0.2.7/LidAwake-0.2.7.zip application/zip"*"immutable"* ]] ||
        [[ "${r2_lines[2]}" != *"DRY-RUN $r2_tool "*"releases/v0.2.7/LidAwake-0.2.7.zip.sha256 text/plain; charset=utf-8"*"immutable"* ]] ||
        [[ "${r2_lines[3]}" != *"DRY-RUN $r2_tool "*"appcast.xml application/xml; charset=utf-8"*"max-age=300"* ]]; then
        print -u2 "Unexpected upload-r2.sh dry-run output for $r2_tool:"
        print -u2 "$r2_dry_run_output"
        /bin/rm -rf "$r2_test_dir"
        exit 1
    fi
done
/bin/rm -rf "$r2_test_dir"

"$project_dir/Scripts/build-app.sh" release
/usr/bin/codesign --verify --deep --strict "$project_dir/.build/LidAwake.app"
check_update_plist "$project_dir/.build/LidAwake.app/Contents/Info.plist"

sparkle_version_dir="$project_dir/.build/LidAwake.app/Contents/Frameworks/Sparkle.framework/Versions/B"
for sparkle_component in \
    "$sparkle_version_dir/Autoupdate" \
    "$sparkle_version_dir/Updater.app" \
    "$sparkle_version_dir/XPCServices/Downloader.xpc" \
    "$sparkle_version_dir/XPCServices/Installer.xpc"; do
    [[ -e "$sparkle_component" ]] || { print -u2 "Missing Sparkle component: $sparkle_component"; exit 1; }
done

# A disabled switch is insufficient. The released executable must not even
# link event interception, synthetic input, or Accessibility control APIs.
symbols="$(/usr/bin/nm -u "$project_dir/.build/LidAwake.app/Contents/MacOS/LidAwake")"
if /usr/bin/grep -E '_(CGEventTapCreate|CGEventPost|CG(Preflight|Request)(Listen|Post)EventAccess|AXIsProcessTrusted|AXUIElement|IOHID(RequestAccess|ManagerRegisterInput|DeviceRegisterInput))' <<< "$symbols" ||
    /usr/bin/grep -nE 'addGlobalMonitorForEvents|Privacy_Accessibility|Privacy_ListenEvent' Sources/LidAwakeApp/**/*.swift; then
    print -u2 "Unexpected global input or application control API."
    exit 1
fi

# The display name is shared by every locale. Keep the existing bundle
# identity and executable path so installed copies can update in place.
info="$project_dir/.build/LidAwake.app/Contents/Info.plist"
check_info() {
    if [[ "$(/usr/bin/plutil -extract "$1" raw -o - "$info")" != "$2" ]]; then
        print -u2 "Unexpected $1 in the built application."
        exit 1
    fi
}
check_info CFBundleDisplayName lidawake
check_info CFBundleName lidawake
check_info CFBundleIdentifier com.kafeifei.LidAwake
check_info CFBundleExecutable LidAwake
check_info CFBundleShortVersionString "$(<VERSION)"
check_info CFBundleVersion "${LIDAWAKE_BUILD_NUMBER:-$(<VERSION)}"

print "lidawake checks passed."
