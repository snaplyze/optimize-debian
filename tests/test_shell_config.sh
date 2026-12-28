#!/usr/bin/env bash
# Tests of the shell configuration helpers in lib/common.sh: the Fish and Bash configs of the
# vps, mini and wsl2 profiles and their setup in a user's home. The embedded copies in
# optimize_*.sh are compared with lib/ by tests/test_embedded_copies.sh.
# The expected lines are literal config text (SC2016).
# shellcheck disable=SC1091,SC2016
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../lib/common.sh
source "$ROOT_DIR/lib/common.sh"

TEST_DIR="$(mktemp -d)"
trap 'rm -rf "${TEST_DIR:-}"' EXIT
MSGS="$TEST_DIR/messages.log"
: > "$MSGS"

fail() {
    printf 'FAIL: %s\n' "$*" >&2
    exit 1
}

log() { printf 'LOG: %s\n' "$1" >> "$MSGS"; }
warn() { printf 'WARN: %s\n' "$1" >> "$MSGS"; }

has_line() {
    grep -qxF -- "$2" <<<"$1"
}

test_profiles_render() {
    local profile fish bashrc

    for profile in vps mini wsl2; do
        fish="$(common_render_fish_config "$profile")" || fail "$profile: no Fish config"
        bashrc="$(common_render_bashrc "$profile")" || fail "$profile: no Bash config"

        bash -n <<<"$bashrc" || fail "$profile: the Bash config must parse"
        if command -v fish >/dev/null 2>&1; then
            fish -n <<<"$fish" || fail "$profile: the Fish config must parse"
        elif [ -n "${CI:-}" ]; then
            fail "$profile: fish is required in CI"
        fi

        # Shared parts: Starship in both shells, fnm hooks, and Fish for interactive Bash.
        grep -qF "starship init fish | source" <<<"$fish" || fail "$profile: Fish must start Starship"
        grep -qF "zoxide init fish | source" <<<"$fish" || fail "$profile: Fish must load zoxide when available"
        grep -qF "direnv hook fish | source" <<<"$fish" || fail "$profile: Fish must load direnv when available"
        grep -qF "abbr -a -- ll 'eza -la --icons --git'" <<<"$fish" || fail "$profile: Fish must have the Noctalia eza abbreviation"
        has_line "$fish" "    fnm env --use-on-cd --shell fish | source" || fail "$profile: Fish must load fnm"
        has_line "$fish" '    set -gx FNM_PATH "$HOME/.local/share/fnm"' || fail "$profile: Fish must set FNM_PATH"
        has_line "$fish" '    fish_add_path -g "$FNM_PATH"' || fail "$profile: Fish must add FNM_PATH"
        has_line "$fish" 'alias ports="ss -tulpn"' || fail "$profile: Fish ports alias must use ss"
        has_line "$bashrc" "    exec fish" || fail "$profile: interactive Bash must switch to Fish"
        has_line "$bashrc" 'if [ -z "${XDG_RUNTIME_DIR:-}" ]; then' || fail "$profile: Bash must keep a set XDG_RUNTIME_DIR"
        has_line "$bashrc" '    chmod 700 "$XDG_RUNTIME_DIR" 2>/dev/null || true' || fail "$profile: Bash fnm runtime must be mode 700"
        [ "$(grep -c 'exec fish' <<<"$bashrc")" = 1 ] || fail "$profile: Bash must switch to Fish once"
        has_line "$bashrc" '    eval "$(starship init bash)"' || fail "$profile: Bash must start Starship"
        has_line "$bashrc" "alias ports='ss -tulpn'" || fail "$profile: Bash ports alias must use ss (net-tools is not installed everywhere)"
        if grep -q netstat <<<"$bashrc$fish"; then
            fail "$profile: configs must not need netstat"
        fi
    done

    # Profile parts.
    has_line "$(common_render_fish_config mini)" 'alias temp="sensors"' || fail "mini: Fish must have the hardware aliases"
    if grep -q 'alias temp=' <<<"$(common_render_fish_config vps)"; then
        fail "vps: Fish must not have the mini-PC hardware aliases"
    fi
    has_line "$(common_render_fish_config wsl2)" "function explorer" || fail "wsl2: Fish must have the Windows helpers"
    has_line "$(common_render_bashrc wsl2)" "export EDITOR='code'" || fail "wsl2: Bash must use the Windows editor"
    has_line "$(common_render_bashrc vps)" "export EDITOR='vim'" || fail "vps: Bash must use vim"
    has_line "$(common_render_bashrc mini)" "export GOROOT=/usr/local/go" || fail "mini: Bash must set up Go"
    if grep -q 'explorer.exe' <<<"$(common_render_bashrc vps)$(common_render_fish_config mini)"; then
        fail "vps and mini must not have the WSL2 helpers"
    fi
    grep -qxF "# Mini PC Optimized Bash Configuration" <<<"$(head -n 1 <<<"$(common_render_bashrc mini)")" || fail "mini: Bash header changed"

    if common_render_fish_config other >/dev/null 2>&1 || common_render_bashrc other >/dev/null 2>&1; then
        fail "an unknown profile must fail"
    fi
}

test_terminal_profile_render() {
    local starship kitty theme fonts atuin

    starship="$(common_render_starship_config)" || fail "no Starship config"
    kitty="$(common_render_kitty_config)" || fail "no kitty config"
    theme="$(common_render_kitty_theme)" || fail "no kitty theme"
    fonts="$(common_render_fontconfig)" || fail "no fontconfig config"
    atuin="$(common_render_atuin_config)" || fail "no atuin config"

    grep -qxF 'palette = "noctalia"' <<<"$starship" || fail "Starship must use the noctalia palette"
    grep -qxF 'add_newline = false' <<<"$starship" || fail "Starship must disable add_newline"
    grep -qxF '[palettes.noctalia]' <<<"$starship" || fail "Starship must define palettes.noctalia"
    grep -qxF 'base      = "#101214"' <<<"$starship" || fail "Starship must use the LightGray base surface"
    grep -qxF 'text      = "#e6e8ea"' <<<"$starship" || fail "Starship must use the LightGray text color"
    grep -Fq 'JetBrainsMono Nerd Font Mono' <<<"$kitty" || fail "kitty must use JetBrainsMono Nerd Font Mono"
    grep -qxF 'shell /usr/bin/fish' <<<"$kitty" || fail "kitty must start Fish"
    grep -qxF 'include themes/noctalia.conf' <<<"$kitty" || fail "kitty must include the Noctalia theme"
    grep -qxF 'background            #101214' <<<"$theme" || fail "kitty theme must set the LightGray background"
    grep -qxF 'foreground            #e6e8ea' <<<"$theme" || fail "kitty theme must set the LightGray foreground"
    grep -qF '<family>monospace</family>' <<<"$fonts" || fail "fontconfig must configure monospace"
    grep -qF '<family>JetBrains Mono</family>' <<<"$fonts" || fail "fontconfig must prefer JetBrains Mono"
    grep -qxF 'auto_sync = false' <<<"$atuin" || fail "atuin must stay local-only"
    if grep -q 'starship preset' <<<"$starship"; then
        fail "Starship config must not depend on runtime starship preset"
    fi
}

test_kitty_config_uses_only_keys_supported_by_debian_kitty() {
    local kitty theme fixture version keys key

    kitty="$(common_render_kitty_config)" || fail "no kitty config"
    theme="$(common_render_kitty_theme)" || fail "no kitty theme"
    keys="$(printf '%s\n%s\n' "$kitty" "$theme" | awk '
        /^[[:space:]]*#/ { next }
        /^[[:space:]]*$/ { next }
        { print $1 }
    ' | grep -vxF 'include' | sort -u)"

    for version in 0.26.5 0.41.1; do
        fixture="$ROOT_DIR/tests/lib/kitty-options-$version.txt"
        [ -s "$fixture" ] || fail "missing kitty option list for $version"
        while IFS= read -r key; do
            grep -qxF -- "$key" "$fixture" || fail "kitty $version does not support config key '$key'"
        done <<<"$keys"
    done
}

test_setup_writes_once() {
    local user group home="$TEST_DIR/home" starship_mtime

    user="$(id -un)"
    group="$(id -gn)"
    mkdir -p "$home"
    printf '# the distribution .bashrc\n' > "$home/.bashrc"
    chmod 644 "$home/.bashrc"

    common_setup_fish "$user" "$home" vps || fail "the Fish setup must succeed"
    [ "$(cat "$home/.config/fish/config.fish")" = "$(common_render_fish_config vps)" ] || fail "config.fish must hold the vps config"
    [ "$(cat "$home/.config/starship.toml")" = "$(common_render_starship_config)" ] || fail "starship.toml must hold the Noctalia config"
    [ "$(cat "$home/.config/kitty/kitty.conf")" = "$(common_render_kitty_config)" ] || fail "kitty.conf must hold the Noctalia config"
    [ "$(cat "$home/.config/kitty/themes/noctalia.conf")" = "$(common_render_kitty_theme)" ] || fail "kitty theme must hold the Noctalia palette"
    [ "$(cat "$home/.config/fontconfig/fonts.conf")" = "$(common_render_fontconfig)" ] || fail "fontconfig must configure the Noctalia fonts"
    [ "$(cat "$home/.config/atuin/config.toml")" = "$(common_render_atuin_config)" ] || fail "atuin config must stay local-only"
    [ "$(cat "$home/.bashrc")" = "# the distribution .bashrc" ] || fail "the Fish setup must not write .bashrc"
    [ "$(stat -c %a "$home/.config/fish/config.fish")" = 644 ] || fail "config.fish must be mode 644"
    [ "$(stat -c %U:%G "$home/.config/starship.toml")" = "$user:$group" ] || fail "starship.toml must belong to the user"

    # A tight umask shows that the copy keeps the mode of the original rather than getting a new one.
    (umask 077 && common_setup_bashrc "$user" "$home" vps) || fail "the Bash setup must succeed"
    [ "$(cat "$home/.bashrc")" = "$(common_render_bashrc vps)" ] || fail ".bashrc must hold the vps config"
    [ "$(find "$home" -maxdepth 1 -name '.bashrc.backup.*' | wc -l)" = 1 ] || fail "a foreign .bashrc must be copied once"
    [ "$(cat "$home"/.bashrc.backup.*)" = "# the distribution .bashrc" ] || fail "the copy must hold the original .bashrc"
    [ "$(stat -c %a "$home"/.bashrc.backup.*)" = 644 ] || fail "the copy must keep the mode of the original"
    [ "$(stat -c %U:%G "$home/.bashrc")" = "$user:$group" ] || fail ".bashrc must belong to the user"

    # A repeated run rewrites its own files and makes no new copy.
    common_setup_fish "$user" "$home" vps
    common_setup_bashrc "$user" "$home" vps
    [ "$(find "$home" -maxdepth 1 -name '.bashrc.backup.*' | wc -l)" = 1 ] || fail "a repeated run must not copy .bashrc again"

    # Foreign terminal configs are backed up once; our own files are not copied again.
    printf '# custom starship\n' > "$home/.config/starship.toml"
    printf '# custom kitty\n' > "$home/.config/kitty/kitty.conf"
    chmod 600 "$home/.config/starship.toml"
    common_setup_fish "$user" "$home" vps || fail "foreign terminal configs must be backed up and replaced"
    [ "$(cat "$home/.config/starship.toml")" = "$(common_render_starship_config)" ] || fail "starship.toml must be restored after backup"
    [ "$(find "$home/.config" -maxdepth 1 -name 'starship.toml.backup.*' | wc -l)" = 1 ] || fail "foreign starship.toml must be copied once"
    [ "$(cat "$home"/.config/starship.toml.backup.*)" = "# custom starship" ] || fail "starship backup must hold the original"
    [ "$(stat -c %a "$home"/.config/starship.toml.backup.*)" = 600 ] || fail "starship backup must keep the original mode"
    [ "$(find "$home/.config/kitty" -maxdepth 1 -name 'kitty.conf.backup.*' | wc -l)" = 1 ] || fail "foreign kitty.conf must be copied once"
    starship_mtime="$(stat -c %Y "$home/.config/starship.toml")"
    common_setup_fish "$user" "$home" vps || fail "repeated setup must succeed"
    [ "$(stat -c %Y "$home/.config/starship.toml")" = "$starship_mtime" ] || fail "identical terminal config must not be rewritten"
    [ "$(find "$home/.config" -maxdepth 1 -name 'starship.toml.backup.*' | wc -l)" = 1 ] || fail "repeated setup must not create another backup"

    # A symlink is replaced, not followed: the target outside the home stays intact.
    printf 'outside-original\n' > "$TEST_DIR/outside-starship"
    rm -f "$home/.config/starship.toml"
    ln -s "$TEST_DIR/outside-starship" "$home/.config/starship.toml"
    common_setup_fish "$user" "$home" vps || fail "symlink replacement must succeed"
    [ ! -L "$home/.config/starship.toml" ] || fail "starship config must replace a symlink"
    [ "$(cat "$home/.config/starship.toml")" = "$(common_render_starship_config)" ] || fail "symlink must become our starship config"
    [ "$(cat "$TEST_DIR/outside-starship")" = "outside-original" ] || fail "symlink target must stay unchanged"

    # A failed backup leaves the foreign file untouched.
    printf '# custom kitty\n' > "$home/.config/kitty/kitty.conf"
    if (
        # shellcheck disable=SC2329 # Invoked by common_write_user_config.
        mktemp() {
            case "${1:-}" in
                *kitty.conf.backup.*) return 1 ;;
                *) command mktemp "$@" ;;
            esac
        }
        common_setup_fish "$user" "$home" vps
    ) >/dev/null 2>&1; then
        fail "a failed backup must fail the terminal setup"
    fi
    [ "$(cat "$home/.config/kitty/kitty.conf")" = "# custom kitty" ] || fail "without a backup kitty.conf must stay as it is"

    # Another profile's file is ours too: switching profiles needs no copy either.
    common_setup_bashrc "$user" "$home" wsl2
    common_setup_bashrc "$user" "$home" mini
    common_setup_bashrc "$user" "$home" vps
    [ "$(find "$home" -maxdepth 1 -name '.bashrc.backup.*' | wc -l)" = 1 ] || fail "a .bashrc of another profile is ours and needs no copy"
    # Copies made within one second share a name: the content shows that none was made again.
    [ "$(cat "$home"/.bashrc.backup.*)" = "# the distribution .bashrc" ] || fail "the copy must still hold the original .bashrc"

    [ -f "$(find "$home" -maxdepth 1 -name '.bashrc.backup.*')" ] && [ ! -L "$(find "$home" -maxdepth 1 -name '.bashrc.backup.*')" ] || \
        fail "the copy must be a new regular file"

    # A missing home is reported and left alone: root does not create it here.
    : > "$MSGS"
    if common_setup_fish "$user" "$TEST_DIR/missing" vps || common_setup_bashrc "$user" "$TEST_DIR/missing" vps; then
        fail "a missing home must fail the setup"
    fi
    [ ! -e "$TEST_DIR/missing" ] || fail "a missing home must not be created"
    grep -q "Home directory $TEST_DIR/missing of $user is missing; its Fish configuration is skipped" "$MSGS" || fail "Fish must report the missing home"
    grep -q "Home directory $TEST_DIR/missing of $user is missing; its Bash configuration is skipped" "$MSGS" || fail "Bash must report the missing home"

    # No copy can be made: the user's own .bashrc stays as it is.
    printf '# another distribution .bashrc\n' > "$home/.bashrc"
    if (
        # shellcheck disable=SC2329 # Invoked by common_setup_bashrc.
        mktemp() { return 1; }
        common_setup_bashrc "$user" "$home" vps
    ) >/dev/null 2>&1; then
        fail "a failed copy must fail the setup"
    fi
    [ "$(cat "$home/.bashrc")" = "# another distribution .bashrc" ] || fail "without a copy the .bashrc must stay as it is"
}

test_symlinked_home_paths_are_rejected() {
    local user home outside
    user="$(id -un)"
    home="$TEST_DIR/symlink-home"
    outside="$TEST_DIR/outside-config"
    mkdir -p "$home" "$outside"
    ln -s "$outside" "$home/.config"
    if common_setup_fish "$user" "$home" vps >/dev/null 2>&1; then
        fail "a symlinked .config must be rejected"
    fi
    [ -z "$(ls -A "$outside")" ] || fail "nothing may be written through a symlinked .config: $(ls -A "$outside")"
    rm -f "$home/.config"
    mkdir -p "$home/.config" "$outside/kitty"
    ln -s "$outside/kitty" "$home/.config/kitty"
    if common_setup_fish "$user" "$home" vps >/dev/null 2>&1; then
        fail "a symlinked .config/kitty must be rejected"
    fi
    [ -z "$(ls -A "$outside/kitty")" ] || fail "nothing may be written through a symlinked kitty dir"

    # .bashrc: a symlink is replaced, not followed.
    rm -rf "$home/.config"
    mkdir -p "$home"
    printf 'outside-bashrc\n' > "$TEST_DIR/outside-bashrc"
    ln -s "$TEST_DIR/outside-bashrc" "$home/.bashrc"
    common_setup_bashrc "$user" "$home" vps || fail "a symlinked .bashrc must be replaced atomically"
    [ ! -L "$home/.bashrc" ] || fail ".bashrc must replace the symlink"
    [ "$(cat "$home/.bashrc")" = "$(common_render_bashrc vps)" ] || fail ".bashrc must hold the vps config"
    [ "$(cat "$TEST_DIR/outside-bashrc")" = outside-bashrc ] || fail ".bashrc symlink target must stay unchanged"
    # A symlinked home path itself is rejected before writing .bashrc.
    rm -rf "$home" "$TEST_DIR/home-link" "$TEST_DIR/outside-home"
    mkdir -p "$TEST_DIR/outside-home"
    ln -s "$TEST_DIR/outside-home" "$TEST_DIR/home-link"
    if common_setup_bashrc "$user" "$TEST_DIR/home-link" vps >/dev/null 2>&1; then
        fail "a symlinked home path must be rejected"
    fi
    [ -z "$(ls -A "$TEST_DIR/outside-home")" ] || fail "nothing may be written through a symlinked home"
}

# Prints the number of the first uncommented line that ends with the call $2 (fixed text).
first_call_line() {
    awk -v call="$2" '
        /^[[:space:]]*#/ { next }
        length($0) >= length(call) && substr($0, length($0) - length(call) + 1) == call { print NR; exit }
    ' "$1"
}

# The Fish step no longer writes ~/.bashrc: the Bash step, which writes it with the switch to Fish,
# must follow it in every script and for every user the Fish step configures.
test_bash_step_follows_fish_step() {
    local script user fish_line bash_line

    for script in optimize_vps.sh optimize_mini_pc.sh optimize_wsl2.sh; do
        while IFS= read -r user; do
            fish_line="$(first_call_line "$ROOT_DIR/$script" "setup_fish_for_user $user")"
            bash_line="$(first_call_line "$ROOT_DIR/$script" "setup_bash_for_user $user")"
            [ -n "$bash_line" ] || fail "$script configures Fish for $user but not Bash"
            [ "$bash_line" -gt "$fish_line" ] || fail "$script must run the Bash step for $user after the Fish step"
        done < <(grep -oE 'setup_fish_for_user ("\$[A-Z_]+"|root)$' "$ROOT_DIR/$script" | sed 's/^setup_fish_for_user //' | sort -u)
    done
}

main() {
    test_profiles_render
    test_terminal_profile_render
    test_kitty_config_uses_only_keys_supported_by_debian_kitty
    test_setup_writes_once
    test_symlinked_home_paths_are_rejected
    test_bash_step_follows_fish_step
    printf 'tests/test_shell_config.sh: OK\n'
}

main "$@"
