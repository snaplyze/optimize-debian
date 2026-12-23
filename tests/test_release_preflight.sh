#!/usr/bin/env bash
# Release preflight: every published script has a working --help locally, and with
# --tag <tag> (or RELEASE_TAG=<tag>) every script is available at the immutable raw URL
# of that tag and answers --help without root. The URL logic is tested offline with a
# mock curl before any real network request.
# shellcheck disable=SC1091,SC2016
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPTS=(
    optimize_vps.sh
    optimize_vps_universal.sh
    optimize_mini_pc.sh
    optimize_wsl2.sh
    upgrade-to-debian13.sh
)
BASE_URL="${RELEASE_BASE_URL:-https://raw.githubusercontent.com/snaplyze/optimize-debian}"
CURL_BIN="${CURL_BIN:-curl}"

fail() {
    printf 'FAIL: %s\n' "$*" >&2
    exit 1
}

check_script_help() {
    local script="$1" label="$2"
    local output status=0

    output="$(TUI_AUTO_INSTALL_GUM=false TUI_BACKEND=plain bash "$script" --help </dev/null 2>&1)" || status=$?
    [ "$status" -eq 0 ] || fail "$label $script --help exited $status: $output"
    grep -Eq '^(Usage|Использование): ' <<<"$output" || fail "$label $script --help printed no Usage line: $output"
}

check_local_scripts() {
    local script

    for script in "${SCRIPTS[@]}"; do
        [ -f "$ROOT_DIR/$script" ] || fail "missing script: $script"
        check_script_help "$ROOT_DIR/$script" "local"
    done
}

check_release_tag() {
    local tag="$1" tmp script output status

    [[ "$tag" =~ ^v[0-9]{4}\.[0-9]{2}\.[0-9]{2}(\.[0-9]+)?$ ]] ||
        fail "release tag must look like vYYYY.MM.DD or vYYYY.MM.DD.N: $tag"
    tmp="$(mktemp -d)" || fail "could not create a temporary directory"
    for script in "${SCRIPTS[@]}"; do
        if ! "$CURL_BIN" --fail --silent --show-error --location \
            --proto '=https' --proto-redir '=https' --connect-timeout 20 --max-time 120 \
            --output "$tmp/$script" "$BASE_URL/$tag/$script"; then
            rm -rf "$tmp"
            fail "release tag $tag: $script is not available at $BASE_URL/$tag/$script"
        fi
        if ! bash -n "$tmp/$script"; then
            rm -rf "$tmp"
            fail "release tag $tag: downloaded $script has a syntax error"
        fi
        status=0
        output="$(TUI_AUTO_INSTALL_GUM=false TUI_BACKEND=plain bash "$tmp/$script" --help </dev/null 2>&1)" || status=$?
        if [ "$status" -ne 0 ] || ! grep -Eq '^(Usage|Использование): ' <<<"$output"; then
            rm -rf "$tmp"
            fail "release tag $tag: $script --help failed (status $status): $output"
        fi
    done
    rm -rf "$tmp"
}

test_release_tag_check_with_mock() {
    local tmp mock

    tmp="$(mktemp -d)"
    mkdir -p "$tmp/remote"
    for script in "${SCRIPTS[@]}"; do
        cp "$ROOT_DIR/$script" "$tmp/remote/$script"
    done
    mock="$tmp/curl"
    cat >"$mock" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
out="" url=""
while [ $# -gt 0 ]; do
    case "$1" in
        --output|-o) out="$2"; shift 2 ;;
        --proto|--proto-redir|--connect-timeout|--max-time) shift 2 ;;
        --fail|--silent|--show-error|--location) shift ;;
        *) url="$1"; shift ;;
    esac
done
name="${url##*/}"
[ -f "${MOCK_REMOTE:?}/$name" ] || exit 22
cp "$MOCK_REMOTE/$name" "$out"
EOF
    chmod +x "$mock"
    MOCK_REMOTE="$tmp/remote" CURL_BIN="$mock" BASE_URL="https://example.test/repo" \
        check_release_tag v2026.12.23 || fail "a complete mock tag must pass the release check"
    rm "$tmp/remote/optimize_vps.sh"
    if (MOCK_REMOTE="$tmp/remote" CURL_BIN="$mock" BASE_URL="https://example.test/repo" \
        check_release_tag v2026.12.23) >/dev/null 2>&1; then
        rm -rf "$tmp"
        fail "a missing script at the tag URL must fail the release check"
    fi
    if (MOCK_REMOTE="$tmp/remote" CURL_BIN="$mock" check_release_tag latest) >/dev/null 2>&1; then
        rm -rf "$tmp"
        fail "a malformed tag must fail the release check"
    fi
    rm -rf "$tmp"
}

main() {
    local tag="${RELEASE_TAG:-}"

    while [ $# -gt 0 ]; do
        case "$1" in
        --tag)
            [ $# -ge 2 ] || fail "--tag needs a value"
            tag="$2"
            shift 2
            ;;
        --help | -h)
            printf 'Usage: %s [--tag vYYYY.MM.DD]\n' "${0##*/}"
            exit 0
            ;;
        *)
            fail "Unknown argument: $1"
            ;;
        esac
    done

    check_local_scripts
    test_release_tag_check_with_mock
    if [ -n "$tag" ]; then
        check_release_tag "$tag"
    else
        printf 'Release URL check skipped; pass --tag <tag> or RELEASE_TAG=<tag> to check a published tag.\n'
    fi
    printf 'tests/test_release_preflight.sh: OK\n'
}

main "$@"
