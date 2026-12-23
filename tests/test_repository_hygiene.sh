#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

fail() {
    printf 'FAIL: %s\n' "$*" >&2
    exit 1
}

test_no_crlf_in_shell_or_docs() {
    local file

    while IFS= read -r file; do
        if LC_ALL=C grep -q $'\r' "$ROOT_DIR/$file"; then
            fail "CRLF line endings are not allowed in $file"
        fi
    done < <(
        cd "$ROOT_DIR"
        find . \
            -path './.git' -prune -o \
            -type f \( -name '*.sh' -o -name '*.md' -o -name '*.yml' -o -name '*.yaml' -o -name '*.txt' \
                -o -name '.gitignore' -o -name '.gitattributes' -o -name '.editorconfig' \) \
            -printf '%P\n'
    )
}

source "$ROOT_DIR/tests/lib/repository_files.sh"

# Every file grep -I takes for text: no trailing whitespace, no blank line at the end of the file
# (what `git diff --check` reports as blank-at-eof).
test_no_trailing_whitespace() {
    local file lines
    local -a offenders=()

    while IFS= read -r file; do
        LC_ALL=C grep -Iq '' "$ROOT_DIR/$file" || continue
        # grep returns 1 for a clean file, which pipefail would turn into a failure.
        lines="$({ LC_ALL=C grep -nE '[[:space:]]+$' "$ROOT_DIR/$file" || true; } | cut -d: -f1 | paste -sd ',' -)"
        [ -z "$lines" ] || offenders+=("$file: trailing whitespace on lines $lines")
        if [ -z "$(tail -c 2 "$ROOT_DIR/$file" | tr -d '\n')" ]; then
            offenders+=("$file: blank line at the end of the file")
        fi
    done < <(list_repository_files "$ROOT_DIR")
    [ "${#offenders[@]}" -eq 0 ] || fail "whitespace errors:"$'\n'"$(printf '%s\n' "${offenders[@]}")"
}

test_shell_scripts_parse() {
    local file

    cd "$ROOT_DIR"
    # `bash -n a.sh b.sh` checks only a.sh (the rest become its arguments), so check each file.
    for file in *.sh lib/*.sh tests/*.sh tests/lib/*.sh; do
        [ -f "$file" ] || fail "no shell scripts matched: $file"
        bash -n "$file" || fail "syntax error in $file"
    done
}

test_optimizer_scripts_source_without_lib_directory() {
    local script
    local tmp_dir

    tmp_dir="$(mktemp -d)"
    trap 'rm -rf "${tmp_dir:-}"' RETURN

    for script in optimize_wsl2.sh optimize_vps.sh optimize_vps_universal.sh optimize_mini_pc.sh; do
        cp "$ROOT_DIR/$script" "$tmp_dir/$script"
        OPTIMIZE_SOURCE_ONLY=1 bash "$tmp_dir/$script"
    done
}

test_optimizer_scripts_source_from_process_substitution() {
    local script

    for script in optimize_wsl2.sh optimize_vps.sh optimize_vps_universal.sh optimize_mini_pc.sh; do
        SCRIPT="$ROOT_DIR/$script" OPTIMIZE_SOURCE_ONLY=1 bash -c 'source <(cat "$SCRIPT")'
    done
}

test_embedded_tui_auto_backend_matches_gum_style() {
    local script

    for script in optimize_wsl2.sh optimize_vps.sh optimize_mini_pc.sh; do
        SCRIPT="$ROOT_DIR/$script" OPTIMIZE_SOURCE_ONLY=1 bash -c '
            set -euo pipefail
            source "$SCRIPT"
            tmp_bin="$(mktemp -d)"
            trap "rm -rf \"$tmp_bin\"" EXIT

            printf "%s\n" "#!/usr/bin/env bash" "exit 0" > "$tmp_bin/whiptail"
            chmod +x "$tmp_bin/whiptail"
            [ "$(GUM=/nonexistent/gum TUI_AUTO_INSTALL_GUM=false PATH="$tmp_bin" tui_detect_backend)" = "plain" ]

            printf "%s\n" "#!/usr/bin/env bash" "exit 0" > "$tmp_bin/gum"
            chmod +x "$tmp_bin/gum"
            [ "$(GUM=/nonexistent/gum TUI_AUTO_INSTALL_GUM=false PATH="$tmp_bin" tui_detect_backend)" = "gum" ]
        '
    done
}

test_optimizer_visual_shell_uses_clean_style() {
    local script

    for script in optimize_wsl2.sh optimize_vps.sh optimize_vps_universal.sh optimize_mini_pc.sh; do
        if grep -Eq '(echo|printf).*(╔|╚|║|┌|└|│|═{3,}|─{6,})' "$ROOT_DIR/$script"; then
            fail "$script should not render old box-drawing panels"
        fi

        grep -q '^ui_clean_heading()' "$ROOT_DIR/$script" || \
            fail "$script should normalize visual headings"
        grep -q '^ui_message()' "$ROOT_DIR/$script" || \
            fail "$script should use aligned status labels"
    done

    grep -q '^print_header()' "$ROOT_DIR/optimize_wsl2.sh" || \
        fail "optimize_wsl2.sh should define a TUI-aware header"
    grep -q 'WSL2 Optimization for Debian 12/13' "$ROOT_DIR/optimize_wsl2.sh" || \
        fail "optimize_wsl2.sh header title is missing"
    grep -q '^ui_success_title()' "$ROOT_DIR/optimize_wsl2.sh" || \
        fail "optimize_wsl2.sh should use styled success titles"
}

# The table "Какой скрипт выбрать" in README.md names the version each script reports.
test_readme_lists_script_versions() {
    local script version readme_line

    for script in optimize_vps.sh optimize_vps_universal.sh optimize_mini_pc.sh optimize_wsl2.sh upgrade-to-debian13.sh; do
        version="$(sed -nE 's/^(readonly )?SCRIPT_VERSION="([^"]+)"$/\2/p' "$ROOT_DIR/$script")"
        [ -n "$version" ] || fail "$script must set SCRIPT_VERSION"
        grep -Fq -- "| \`$script\` |" "$ROOT_DIR/README.md" || fail "README.md must list $script"
        readme_line="$(grep -F -- "| \`$script\` |" "$ROOT_DIR/README.md" || true)"
        grep -Fq -- "| $version |" <<<"$readme_line" ||
            fail "README.md must give $script the version $version"
    done
}


# The old brand name must stay gone from the whole tracked tree (case-insensitive).
test_no_removed_vpn_brand() {
    local file brand="amnezia"
    brand+="vpn"

    while IFS= read -r file; do
        if LC_ALL=C grep -Iqi "$brand" "$ROOT_DIR/$file"; then
            fail "removed VPN brand still appears in $file"
        fi
        case "$file" in
            *.sh|tests/*|docs/plan.md|CHANGELOG.md) continue ;;
        esac
        if LC_ALL=C grep -Iqi 'amnezia' "$ROOT_DIR/$file"; then
            fail "removed VPN profile or brand still appears in $file"
        fi
    done < <(list_repository_files "$ROOT_DIR")
}

main() {
    test_no_crlf_in_shell_or_docs
    test_no_trailing_whitespace
    test_shell_scripts_parse
    test_optimizer_scripts_source_without_lib_directory
    test_optimizer_scripts_source_from_process_substitution
    test_embedded_tui_auto_backend_matches_gum_style
    test_optimizer_visual_shell_uses_clean_style
    test_readme_lists_script_versions
    test_no_removed_vpn_brand
    printf 'tests/test_repository_hygiene.sh: OK\n'
}

main "$@"
