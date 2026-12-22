#!/bin/zsh
set -euo pipefail

project_dir="${0:A:h:h}"
version="$(<"$project_dir/VERSION")"
build_number="${LIDAWAKE_BUILD_NUMBER:-$version}"
download_url_prefix="${LIDAWAKE_DOWNLOAD_URL_PREFIX:-https://lidawake.kaye.fly/releases/v$version/}"
if [[ "$download_url_prefix" != https://*/ ]]; then
    print -u2 "LIDAWAKE_DOWNLOAD_URL_PREFIX must start with https:// and end with '/': $download_url_prefix"
    exit 1
fi
output_directory="$project_dir/dist"
archive_path="$output_directory/LidAwake-$version.zip"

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

if [[ -n "${LIDAWAKE_MIN_AUTOUPDATE_VERSION:-}" ]]; then
    min_autoupdate_version="$LIDAWAKE_MIN_AUTOUPDATE_VERSION"
else
    min_autoupdate_version="$(/usr/bin/sed -nE 's/.*helperMinimumAutoupdateVersion[[:space:]]*=[[:space:]]*"([^"]+)".*/\1/p' "$project_dir/Sources/LidAwakeCore/LidAwakeCore.swift" | /usr/bin/head -n 1)"
fi
if [[ ! "$min_autoupdate_version" =~ '^[0-9]+(\.[0-9]+)*$' ]]; then
    print -u2 "Invalid minimum autoupdate version: $min_autoupdate_version"
    exit 1
fi
if ! compare_versions_le "$min_autoupdate_version" "$build_number"; then
    print -u2 "Minimum autoupdate version ($min_autoupdate_version) exceeds build number ($build_number)."
    exit 1
fi

if [[ -z "${LIDAWAKE_SIGN_IDENTITY:-}" ]]; then
    print -u2 "Set LIDAWAKE_SIGN_IDENTITY to a Developer ID Application certificate."
    exit 1
fi
if [[ -z "${LIDAWAKE_NOTARY_PROFILE:-}" ]]; then
    print -u2 "Set LIDAWAKE_NOTARY_PROFILE to a notarytool keychain profile."
    exit 1
fi

case "$output_directory" in
    "$project_dir"/dist) ;;
    *) print -u2 "Unexpected output directory: $output_directory"; exit 1 ;;
esac

if [[ -n "${LIDAWAKE_SPARKLE_BIN:-}" ]]; then
    generate_appcast="$LIDAWAKE_SPARKLE_BIN/generate_appcast"
else
    /usr/bin/swift package --package-path "$project_dir" resolve
    typeset -a generate_appcast_matches
    generate_appcast_matches=($project_dir/.build/artifacts/**/bin/generate_appcast(N.))
    if (( ${#generate_appcast_matches} != 1 )); then
        print -u2 "Expected exactly one generate_appcast under .build/artifacts, found ${#generate_appcast_matches}."
        print -u2 "Set LIDAWAKE_SPARKLE_BIN to the directory holding Sparkle's generate_appcast."
        exit 1
    fi
    generate_appcast="${generate_appcast_matches[1]}"
fi
if [[ ! -x "$generate_appcast" ]]; then
    print -u2 "generate_appcast is not executable: $generate_appcast"
    exit 1
fi

LIDAWAKE_ARCHS="arm64 x86_64" "$project_dir/Scripts/build-app.sh" release
/bin/mkdir -p "$output_directory"
/bin/rm -f "$archive_path"
/usr/bin/ditto -c -k --keepParent "$project_dir/.build/LidAwake.app" "$archive_path"

/usr/bin/codesign --verify --deep --strict --verbose=2 "$project_dir/.build/LidAwake.app"
/usr/bin/xcrun notarytool submit "$archive_path" \
    --keychain-profile "$LIDAWAKE_NOTARY_PROFILE" \
    --wait
/usr/bin/xcrun stapler staple "$project_dir/.build/LidAwake.app"
/bin/rm -f "$archive_path"
/usr/bin/ditto -c -k --keepParent "$project_dir/.build/LidAwake.app" "$archive_path"
/usr/sbin/spctl --assess --type execute --verbose=4 "$project_dir/.build/LidAwake.app"
(cd "$output_directory" && /usr/bin/shasum -a 256 "$(basename "$archive_path")" > "$archive_path.sha256")

appcast_path="$output_directory/appcast.xml"
# generate_appcast signs every archive it finds, so scan a staging directory holding only
# this run's archive; older releases left in dist/ would otherwise add bogus appcast items
# and binary deltas.
staging_directory="$output_directory/appcast-staging"
case "$staging_directory" in
    "$project_dir"/dist/appcast-staging) ;;
    *) print -u2 "Unexpected staging directory: $staging_directory"; exit 1 ;;
esac
/bin/rm -rf "$staging_directory"
/bin/mkdir -p "$staging_directory"
/bin/ln "$archive_path" "$staging_directory/" 2>/dev/null || /bin/cp "$archive_path" "$staging_directory/"
# An appcast left by an earlier run would otherwise keep contributing its stale items.
/bin/rm -f "$appcast_path"
typeset -a appcast_args
appcast_args=(
    --download-url-prefix "$download_url_prefix"
    --link "https://github.com/kafeifei/LidAwake/releases"
    --full-release-notes-url "https://github.com/kafeifei/LidAwake/releases"
    --major-version "$min_autoupdate_version"
    --ignore-skipped-upgrades-below-version "$build_number"
)
notes_path="$staging_directory/LidAwake-$version.md"
if "$project_dir/Scripts/extract-release-notes.sh" "$version" "$project_dir/CHANGELOG.md" > "$notes_path" 2>/dev/null; then
    appcast_args+=(--embed-release-notes)
else
    /bin/rm -f "$notes_path"
fi
# The EdDSA private key comes from the login keychain.
"$generate_appcast" \
    "${appcast_args[@]}" \
    -o "$appcast_path" \
    "$staging_directory"
/bin/rm -rf "$staging_directory"

verify_appcast_bin="$project_dir/.build/verify-appcast"
/usr/bin/swiftc -warnings-as-errors "$project_dir/Scripts/verify-appcast.swift" -o "$verify_appcast_bin"
"$verify_appcast_bin" \
    "$appcast_path" \
    "$archive_path" \
    "$project_dir/.build/LidAwake.app/Contents/Info.plist" \
    "$version" \
    "$build_number" \
    "$min_autoupdate_version" \
    "$download_url_prefix"

if [[ -n "${LIDAWAKE_R2_BUCKET:-}" ]]; then
    "$project_dir/Scripts/upload-r2.sh" --skip-verify "$version"
fi

print "$archive_path"
print "$archive_path.sha256"
print "$appcast_path"
# If LIDAWAKE_R2_BUCKET was not set, publish to Cloudflare R2 (https://lidawake.kaye.fly) with:
#   LIDAWAKE_R2_BUCKET=<bucket> ./Scripts/upload-r2.sh "$version"
# Optionally attach appcast.xml (and ZIP/SHA-256 as archive) to GitHub Release v$version so
# older 0.2.1–0.3.0 clients seamlessly migrate onto https://lidawake.kaye.fly/appcast.xml.
