#!/bin/zsh
set -euo pipefail

project_dir="${0:A:h:h}"
dry_run=false
skip_verify=false
dist_dir="$project_dir/dist"
info_plist="$project_dir/.build/LidAwake.app/Contents/Info.plist"
version=""

usage() {
    print -u2 "Usage: LIDAWAKE_R2_BUCKET=<bucket> Scripts/upload-r2.sh [--dry-run] [--skip-verify] [--dist-dir <dir>] [--info-plist <path>] [version]"
    exit 1
}

while (( $# > 0 )); do
    case "$1" in
        --dry-run)
            dry_run=true
            shift
            ;;
        --skip-verify)
            skip_verify=true
            shift
            ;;
        --dist-dir)
            (( $# >= 2 )) || usage
            dist_dir="$2"
            shift 2
            ;;
        --info-plist)
            (( $# >= 2 )) || usage
            info_plist="$2"
            shift 2
            ;;
        -h|--help)
            usage
            ;;
        --*)
            print -u2 "Unknown option: $1"
            usage
            ;;
        *)
            if [[ -n "$version" ]]; then
                print -u2 "Unexpected extra argument: $1"
                usage
            fi
            version="$1"
            shift
            ;;
    esac
done

if [[ -z "$version" ]]; then
    version="$(<"$project_dir/VERSION")"
fi
if [[ -z "${LIDAWAKE_R2_BUCKET:-}" ]]; then
    print -u2 "Set LIDAWAKE_R2_BUCKET to the Cloudflare R2 bucket name."
    exit 1
fi
if [[ "$LIDAWAKE_R2_BUCKET" == */* || "$LIDAWAKE_R2_BUCKET" == *[[:space:]]* ]]; then
    print -u2 "Invalid LIDAWAKE_R2_BUCKET: $LIDAWAKE_R2_BUCKET"
    exit 1
fi

build_number="${LIDAWAKE_BUILD_NUMBER:-$version}"
download_url_prefix="${LIDAWAKE_DOWNLOAD_URL_PREFIX:-https://lidawake.kaye.fly/releases/v$version/}"
if [[ "$download_url_prefix" != https://*/ ]]; then
    print -u2 "LIDAWAKE_DOWNLOAD_URL_PREFIX must start with https:// and end with '/': $download_url_prefix"
    exit 1
fi

if [[ -n "${LIDAWAKE_MIN_AUTOUPDATE_VERSION:-}" ]]; then
    min_autoupdate_version="$LIDAWAKE_MIN_AUTOUPDATE_VERSION"
else
    min_autoupdate_version="$(/usr/bin/sed -nE 's/.*helperMinimumAutoupdateVersion[[:space:]]*=[[:space:]]*"([^"]+)".*/\1/p' "$project_dir/Sources/LidAwakeCore/LidAwakeCore.swift" | /usr/bin/head -n 1)"
fi

archive_path="$dist_dir/LidAwake-$version.zip"
sha_path="$archive_path.sha256"
appcast_path="$dist_dir/appcast.xml"

for required_file in "$archive_path" "$sha_path" "$appcast_path"; do
    if [[ ! -s "$required_file" ]]; then
        print -u2 "Required release file is missing or empty: $required_file"
        exit 1
    fi
done

if [[ "$skip_verify" == false ]]; then
    if [[ ! -f "$info_plist" ]]; then
        print -u2 "Info.plist not found for appcast verification: $info_plist"
        exit 1
    fi
    verify_appcast_bin="$project_dir/.build/verify-appcast"
    if [[ ! -x "$verify_appcast_bin" || "$project_dir/Scripts/verify-appcast.swift" -nt "$verify_appcast_bin" ]]; then
        /bin/mkdir -p "$project_dir/.build"
        /usr/bin/swiftc -warnings-as-errors "$project_dir/Scripts/verify-appcast.swift" -o "$verify_appcast_bin"
    fi
    "$verify_appcast_bin" \
        "$appcast_path" \
        "$archive_path" \
        "$info_plist" \
        "$version" \
        "$build_number" \
        "$min_autoupdate_version" \
        "$download_url_prefix"
fi

tool="${LIDAWAKE_R2_TOOL:-}"
if [[ -z "$tool" ]]; then
    if command -v cf >/dev/null 2>&1; then
        tool="cf"
    elif command -v wrangler >/dev/null 2>&1; then
        tool="wrangler"
    elif command -v aws >/dev/null 2>&1; then
        tool="aws"
    elif [[ "$dry_run" == true ]]; then
        tool="cf"
    else
        print -u2 "Install 'cf', 'wrangler', or 'aws' CLI (or set LIDAWAKE_R2_TOOL) to upload to Cloudflare R2."
        exit 1
    fi
fi

case "$tool" in
    cf|wrangler|aws) ;;
    *)
        print -u2 "Unsupported LIDAWAKE_R2_TOOL: $tool (expected 'cf', 'wrangler', or 'aws')"
        exit 1
        ;;
esac

if [[ "$tool" == aws ]]; then
    if [[ -z "${CLOUDFLARE_ACCOUNT_ID:-}" ]]; then
        if [[ "$dry_run" == true ]]; then
            account_id="<account-id>"
        else
            print -u2 "Set CLOUDFLARE_ACCOUNT_ID when uploading via aws CLI."
            exit 1
        fi
    else
        account_id="$CLOUDFLARE_ACCOUNT_ID"
    fi
fi

upload_object() {
    local key="$1" file="$2" content_type="$3" cache_control="$4"
    if [[ "$dry_run" == true ]]; then
        print "DRY-RUN $tool $LIDAWAKE_R2_BUCKET/$key $content_type $cache_control <- $file"
        return 0
    fi
    case "$tool" in
        cf)
            cf r2 objects put "$key" \
                --bucket-name "$LIDAWAKE_R2_BUCKET" \
                --file "$file" \
                --content-type "$content_type"
            ;;
        wrangler)
            wrangler r2 object put "$LIDAWAKE_R2_BUCKET/$key" \
                --remote \
                --file "$file" \
                --content-type "$content_type" \
                --cache-control "$cache_control"
            ;;
        aws)
            aws s3api put-object \
                --endpoint-url "https://${account_id}.r2.cloudflarestorage.com" \
                --bucket "$LIDAWAKE_R2_BUCKET" \
                --key "$key" \
                --body "$file" \
                --content-type "$content_type" \
                --cache-control "$cache_control"
            ;;
    esac
}

# Upload immutable versioned artifacts first, then switch appcast.xml last so clients
# never observe an appcast pointing to an archive that has not finished uploading.
upload_object \
    "releases/v$version/LidAwake-$version.zip" \
    "$archive_path" \
    "application/zip" \
    "public, max-age=31536000, immutable"

upload_object \
    "releases/v$version/LidAwake-$version.zip.sha256" \
    "$sha_path" \
    "text/plain; charset=utf-8" \
    "public, max-age=31536000, immutable"

upload_object \
    "appcast.xml" \
    "$appcast_path" \
    "application/xml; charset=utf-8" \
    "public, max-age=300"
