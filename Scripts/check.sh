#!/bin/zsh
set -euo pipefail

project_dir="${0:A:h:h}"
cd "$project_dir"

if /usr/bin/grep -n "/Users/" \
    Sources/**/*.swift \
    Scripts/check-installed-volume-keys.swift \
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
for script in Scripts/*.sh; do
    /bin/zsh -n "$script"
done
/bin/zsh Scripts/test-uninstall.sh
/usr/bin/osacompile -o .build/uninstall-privileged.scpt Scripts/uninstall-privileged.applescript
/usr/bin/plutil -lint \
    Resources/Info.plist \
    Resources/com.kafeifei.LidAwake.helper.plist

"$project_dir/Scripts/build-app.sh" release
/usr/bin/codesign --verify --deep --strict "$project_dir/.build/LidAwake.app"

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
