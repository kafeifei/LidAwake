#!/bin/zsh
set -euo pipefail

if (( $# < 1 || $# > 2 )); then
    print -u2 "Usage: extract-release-notes.sh <version> [changelog-path]"
    exit 1
fi

version="$1"
project_dir="${0:A:h:h}"
changelog_path="${2:-$project_dir/CHANGELOG.md}"

if [[ ! -f "$changelog_path" ]]; then
    print -u2 "Changelog not found: $changelog_path"
    exit 1
fi

extracted="$(/usr/bin/awk -v ver="$version" '
    function starts_with_version(line, target,    rest) {
        if (index(line, "## " target) != 1) {
            return 0
        }
        rest = substr(line, length("## " target) + 1)
        return rest == "" || substr(rest, 1, 1) ~ /[[:space:]]/
    }
    !in_section {
        if (starts_with_version($0, ver)) {
            in_section = 1
        }
        next
    }
    in_section && $0 ~ /^## / {
        exit
    }
    in_section {
        lines[++n] = $0
    }
    END {
        start = 1
        while (start <= n && lines[start] ~ /^[[:space:]]*$/) {
            start++
        }
        end = n
        while (end >= start && lines[end] ~ /^[[:space:]]*$/) {
            end--
        }
        for (i = start; i <= end; i++) {
            print lines[i]
        }
    }
' "$changelog_path")"

if [[ -z "${extracted//[[:space:]]/}" ]]; then
    print -u2 "No release notes found for version $version in $changelog_path"
    exit 1
fi

print -r -- "$extracted"
