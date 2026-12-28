#!/usr/bin/env bash
# Behavior and hygiene tests for optimize_vps_universal.sh (UNI-1).
# SC2016: case bodies are single-quoted on purpose, they run in a separate bash.
# shellcheck disable=SC1091,SC2016
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

fail() {
    printf 'FAIL: %s\n' "$*" >&2
    exit 1
}

# Common prelude for every behavioral case: sources the script without running
# optimize_main, isolates the environment, and provides event-log assertions. Each case
# runs in its own bash process and removes its temp directory on exit.
read -r -d '' CASE_HEADER <<'HEADER_EOF' || true
set -euo pipefail
OPTIMIZE_SOURCE_ONLY=1
source "$SCRIPT_ROOT/optimize_vps_universal.sh"
LOG_FILE=""
unset SUDO_USER SSH_CONNECTION SSH_CLIENT || true
common_systemd_running() { return 1; }
ssh-keygen() {
    [ "$1" = "-l" ] && [ "$2" = "-f" ] || return 2
    grep -Eq "^ssh-ed25519 .+" "$3"
}
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
EVENTS="$T/events"
: > "$EVENTS"

die() { printf "FAIL: %s\n" "$*" >&2; exit 1; }
event() { printf "%s\n" "$*" >> "$EVENTS"; }
run_status() { set +e; ( set -e; "$@" ) > "$T/out" 2>&1; RC=$?; set -e; }
assert_rc() { [ "$RC" -eq "$1" ] || die "$2 (rc=$RC, expected $1): $(cat "$T/out")"; }
assert_failed() { [ "$RC" -ne 0 ] || die "$1 (expected a non-zero exit): $(cat "$T/out")"; }
assert_out() { grep -Fq -- "$1" "$T/out" || die "$2: output lacks '$1': $(cat "$T/out")"; }
assert_no_out() { ! grep -Fq -- "$1" "$T/out" || die "$2: output has '$1': $(cat "$T/out")"; }
event_index() { awk -v e="$1" '$0 == e { print NR; exit }' "$EVENTS"; }
event_log() { tr "\n" "|" < "$EVENTS"; }
assert_event() { [ -n "$(event_index "$1")" ] || die "missing event '$1' in: $(event_log)"; }
assert_no_event() { [ -z "$(event_index "$1")" ] || die "unexpected event '$1' in: $(event_log)"; }
assert_event_matches() { grep -Eq -- "$1" "$EVENTS" || die "no event matches '$1' in: $(event_log)"; }
assert_no_event_matches() { ! grep -Eq -- "$1" "$EVENTS" || die "unexpected event matches '$1' in: $(event_log)"; }
assert_before() {
    local first second
    first="$(event_index "$1")"
    second="$(event_index "$2")"
    [ -n "$first" ] && [ -n "$second" ] && [ "$first" -lt "$second" ] || \
        die "expected '$1' before '$2' in: $(event_log)"
}
HEADER_EOF

run_case() {
    SCRIPT_ROOT="$ROOT_DIR" bash -c "$CASE_HEADER"$'\n'"$1"$'\ntrue'
}

# Runs a case as uid 0 in an unprivileged user namespace when the kernel allows it. Used only
# to verify the root guard; optimize_run_steps is always stubbed in such cases.
run_root_case() {
    SCRIPT_ROOT="$ROOT_DIR" unshare -r bash -c "$CASE_HEADER"$'\n'"$1"$'\ntrue'
}

# --- helpers, arguments and profiles --------------------------------------

test_release_and_validation_helpers() {
    run_case '
        validate_port 22 && validate_port 65535
        ! validate_port 0 || die "port 0 must be rejected"
        ! validate_port 70000 || die "port > 65535 must be rejected"
        ! validate_port invalid || die "non-numeric port must be rejected"
        ! validate_port 022 || die "leading-zero port must be rejected"

        validate_swap_size_gb 1 && validate_swap_size_gb 2 && validate_swap_size_gb 16
        ! validate_swap_size_gb 0 || die "zero swap size must be rejected"
        ! validate_swap_size_gb nope || die "non-numeric swap size must be rejected"
        ! validate_swap_size_gb 99999999999999999999 || die "oversized swap must be rejected"

        validate_qdisc fq && validate_qdisc fq_codel
        ! validate_qdisc pfifo || die "unknown qdisc must be rejected"

        for profile in wireguard xray openvpn ipsec docker; do
            validate_profile "$profile" || die "profile $profile must be accepted"
        done
        ! validate_profile bad || die "unknown profile must be rejected"
        ! validate_profile amnezia || die "the removed amnezia profile must be rejected"

        validate_username snaplyze
        ! validate_username 1234 || die "numeric-only usernames must be rejected"

        is_supported_debian_version 12
        is_supported_debian_version 13
        is_supported_debian_version 13.1
        ! is_supported_debian_version 11 || die "Debian 11 must be rejected"

        ID=ubuntu; VERSION_ID=13
        run_status require_supported_debian_release
        assert_failed "non-Debian must fail"
        assert_out "supports Debian only" "non-Debian message"
        ID=debian; VERSION_ID=11
        run_status require_supported_debian_release
        assert_failed "Debian 11 must fail"
        assert_out "Unsupported Debian version" "unsupported version message"
        ID=debian; VERSION_ID=13
        run_status require_supported_debian_release
        assert_rc 0 "Debian 13 must pass"
    '
}

test_parse_args_defaults_options_and_profiles() {
    run_case '
        reset_args() {
            TARGET_USER=""; SSH_PUBLIC_KEY=""; SSH_PUBLIC_KEY_FILE=""; SSH_PORT=22
            ALLOW_TCP=(); ALLOW_UDP=(); ALLOW_ESP=false; PROFILES=()
            ASSUME_YES=false; CREATE_USER=false; SKIP_SWAP=false
            SWAP_SIZE_GB=0; SWAP_SIZE_SET=false
            INSTALL_DOCKER=false; INSTALL_KERNEL_BACKPORTS=false
            INSTALL_JOURNALD_LIMIT=false; INSTALL_TERMINAL=false; ENABLE_TPROXY=false
            FORWARD=false; FORWARD_IPV6=false; QDISC=fq
        }

        reset_args
        parse_args --user ops
        [ "$TARGET_USER" = ops ] || die "--user not applied"
        [ "$SSH_PORT" = 22 ] || die "default SSH port changed"
        [ "$QDISC" = fq ] || die "default qdisc changed"
        [ "$SWAP_SIZE_GB" = 0 ] && ! $SWAP_SIZE_SET || die "swap must be disabled by default"
        ! $INSTALL_DOCKER && ! $CREATE_USER && ! $SKIP_SWAP && ! $ASSUME_YES || die "default flags changed"
        ! $INSTALL_KERNEL_BACKPORTS && ! $INSTALL_JOURNALD_LIMIT && ! $INSTALL_TERMINAL && ! $ENABLE_TPROXY || die "optional flags must default off"
        ! $FORWARD && ! $FORWARD_IPV6 || die "forwarding must be off by default"
        [ "${#ALLOW_TCP[@]}" = 0 ] && [ "${#ALLOW_UDP[@]}" = 0 ] && [ "${#PROFILES[@]}" = 0 ] || die "default lists must be empty"

        reset_args
        key_file="$T/keys.pub"
        printf "%s\n" "ssh-ed25519 AAAATEST ops@example" > "$key_file"
        parse_args --user ops --create-user --ssh-public-key "ssh-ed25519 AAAA k" \
            --ssh-public-key-file "$key_file" --ssh-port 2222 \
            --allow tcp:8443 --allow udp:8444 --allow tcp:8443 --allow udp:8444 \
            --profile wireguard --profile xray --profile wireguard \
            --forward --forward-ipv6 --tproxy --qdisc fq_codel --kernel-backports \
            --swap-size-gb 2 --docker --journald-limit --terminal --yes
        [ "$TARGET_USER" = ops ] || die "--user not applied"
        $CREATE_USER || die "--create-user not applied"
        [ "$SSH_PUBLIC_KEY" = "ssh-ed25519 AAAA k" ] || die "--ssh-public-key not applied"
        [ "$SSH_PUBLIC_KEY_FILE" = "$key_file" ] || die "--ssh-public-key-file not applied"
        [ "$SSH_PORT" = 2222 ] || die "--ssh-port not applied"
        [ "$QDISC" = fq_codel ] || die "--qdisc not applied"
        [ "$SWAP_SIZE_GB" = 2 ] && $SWAP_SIZE_SET || die "--swap-size-gb not applied"
        $INSTALL_DOCKER && $INSTALL_KERNEL_BACKPORTS && $INSTALL_JOURNALD_LIMIT && $INSTALL_TERMINAL || die "optional flags not applied"
        $ENABLE_TPROXY && $FORWARD && $FORWARD_IPV6 && $ASSUME_YES || die "boolean flags not applied"
        [ "${ALLOW_TCP[*]}" = "8443 443" ] || die "TCP list must deduplicate and merge profile ports: ${ALLOW_TCP[*]}"
        [ "${ALLOW_UDP[*]}" = "8444 51820" ] || die "UDP list must deduplicate and merge profile ports: ${ALLOW_UDP[*]}"
        [ "${PROFILES[*]}" = "wireguard xray" ] || die "profiles must deduplicate: ${PROFILES[*]}"
        ! $ALLOW_ESP || die "ESP is enabled by the ipsec profile only"

        reset_args
        parse_args --user ops --profile wireguard
        [ "${ALLOW_UDP[*]}" = 51820 ] && $FORWARD || die "wireguard profile ports/forward"
        ! $ALLOW_ESP || die "wireguard must not add ESP"

        reset_args
        parse_args --user ops --profile xray
        [ "${ALLOW_TCP[*]}" = 443 ] && [ "${#ALLOW_UDP[@]}" = 0 ] && ! $FORWARD || die "xray profile must only open TCP 443 without forwarding"

        reset_args
        parse_args --user ops --profile openvpn
        [ "${ALLOW_UDP[*]}" = 1194 ] && $FORWARD || die "openvpn profile"

        reset_args
        parse_args --user ops --profile ipsec
        [ "${ALLOW_UDP[*]}" = "500 4500" ] && $ALLOW_ESP && ! $FORWARD || die "ipsec profile must open UDP 500/4500 and ESP"

        reset_args
        parse_args --user ops --profile docker
        $FORWARD || die "docker profile enables forwarding"
        ! $INSTALL_DOCKER || die "docker profile must not install Docker without --docker"
        [ "${#ALLOW_TCP[@]}" = 0 ] && [ "${#ALLOW_UDP[@]}" = 0 ] || die "docker profile must not open fixed ports"

        reset_args
        parse_args --user ops --docker
        $INSTALL_DOCKER && $FORWARD || die "--docker must enable forwarding"
        [ "${#PROFILES[@]}" = 0 ] || die "--docker does not add a profile"

        reset_args
        parse_args --user ops --profile wireguard --allow udp:51820 --profile wireguard
        [ "${ALLOW_UDP[*]}" = 51820 ] || die "duplicate profile/allow ports must be deduplicated"

        reset_args
        parse_args --user ops --no-swap
        $SKIP_SWAP || die "--no-swap must disable swap"
        reset_args
        parse_args --user ops --skip-swap
        $SKIP_SWAP || die "--skip-swap must disable swap"
        reset_args
        parse_args --user ops --swap-size-gb 2 --no-swap
        $SKIP_SWAP && $SWAP_SIZE_SET && [ "$SWAP_SIZE_GB" = 2 ] || die "mixed swap flags must keep skip and explicit size"
    '
}

test_parse_args_rejects_invalid_input() {
    run_case '
        key_file="$T/keys.pub"
        printf "%s\n" "ssh-ed25519 AAAATEST ops@example" > "$key_file"

        run_status parse_args --user ops --frobnicate
        assert_rc 2 "unknown option must exit 2"
        assert_out "Unknown argument: --frobnicate" "unknown argument message"
        assert_out "Usage:" "unknown argument must print usage"

        for option in --user --ssh-public-key --ssh-public-key-file --ssh-port --allow --profile --qdisc --swap-size-gb; do
            run_status parse_args --user ops --yes "$option"
            assert_failed "$option without a value must fail"
            assert_out "$option requires a value" "$option missing value"
        done

        run_status parse_args --user ops --allow icmp:1
        assert_failed "unsupported --allow protocol must fail"
        assert_out "--allow expects tcp:<port> or udp:<port>" "allow format message"
        run_status parse_args --user ops --allow tcp
        assert_failed "malformed --allow must fail"
        run_status parse_args --user ops --allow tcp:0
        assert_failed "--allow port 0 must fail"
        run_status parse_args --user ops --allow udp:70000
        assert_failed "--allow port > 65535 must fail"

        for profile in something-else amnezia; do
            run_status parse_args --user ops --profile "$profile"
            assert_failed "invalid profile $profile must fail"
            assert_out "Unsupported profile" "invalid profile message"
        done
        run_status parse_args --user ops --qdisc pfifo
        assert_failed "invalid qdisc must fail"
        assert_out "Unsupported qdisc" "invalid qdisc message"

        run_status parse_args --user ops --ssh-port 0
        assert_failed "SSH port 0 must fail"
        run_status parse_args --user ops --ssh-port 70000
        assert_failed "SSH port > 65535 must fail"
        run_status parse_args --user ops --ssh-port invalid
        assert_failed "non-numeric SSH port must fail"

        run_status parse_args --user ops --ssh-public-key-file "$T/missing.pub"
        assert_failed "missing public key file must fail"
        assert_out "SSH public key file not found" "missing key file message"

        for size in 0 -1 nope; do
            run_status parse_args --user ops --swap-size-gb "$size"
            assert_failed "swap size $size must fail"
            assert_out "Unsupported swap size" "swap size message"
        done

        run_status parse_args --user root
        assert_failed "--user root must be rejected"
        assert_out "root cannot be the target user" "root target message"
        run_status parse_args --user ""
        assert_failed "empty --user must fail"
        assert_out "--user requires a value" "empty user value"

        run_status parse_args --user ops --ssh-public-key "not-a-key"
        assert_failed "invalid --ssh-public-key must fail"
        printf "%s\n" "# comment only" > "$T/empty.pub"
        run_status parse_args --user ops --ssh-public-key-file "$T/empty.pub"
        assert_failed "key file without a valid key must fail"
        run_status parse_args --user ops --ssh-public-key-file "$key_file"
        assert_rc 0 "existing key file must be accepted"

        run_status parse_args --help
        assert_rc 0 "--help must succeed"
        assert_out "Usage: sudo bash optimize_vps_universal.sh" "--help usage"
        assert_out "Version: $SCRIPT_VERSION" "--help version"
        assert_out "--profile <name>" "--help must document --profile"
        assert_out "--allow tcp:<port>" "--help must document --allow"
        assert_out "--swap-size-gb <N>" "--help must document swap"
        assert_out "--no-swap" "--help must document --no-swap"
        assert_out "--skip-swap" "--help must document --skip-swap"
        assert_out "--docker" "--help must document Docker"
        assert_out "--terminal" "--help must document --terminal"
        assert_out "--version" "--help must document --version"
        assert_no_out "snaplyze" "usage must not hard-code a personal default user"

        run_status parse_args --version
        assert_rc 0 "--version must succeed"
        assert_out "optimize_vps_universal.sh $SCRIPT_VERSION" "--version output"

        # optimize_main handles --help/--version before the root check.
        run_status optimize_main --help
        assert_rc 0 "optimize_main --help must succeed without root"
        run_status optimize_main --version
        assert_rc 0 "optimize_main --version must succeed without root"
        assert_out "optimize_vps_universal.sh $SCRIPT_VERSION" "main --version output"
    '
}

test_target_user_resolution_and_warning() {
    run_case '
        resolve() { parse_args "$@"; resolve_target_user; printf "%s\n" "$TARGET_USER" > "$T/user"; }

        SUDO_USER=admin
        run_status resolve --yes
        assert_rc 0 "sudo run without --user must succeed"
        [ "$(cat "$T/user")" = "admin" ] || die "SUDO_USER must become the target user"

        run_status resolve --user ops --yes
        assert_rc 0 "--user must succeed"
        [ "$(cat "$T/user")" = "ops" ] || die "--user must win over SUDO_USER"

        unset SUDO_USER
        run_status resolve --yes --user ops
        assert_rc 0 "--user without SUDO_USER must succeed"
        [ "$(cat "$T/user")" = "ops" ] || die "--user must set the target user"

        run_status resolve --yes
        assert_failed "run without --user and without SUDO_USER must fail"
        assert_out "--user" "the error must point at --user"

        SUDO_USER=root
        run_status resolve --yes
        assert_failed "SUDO_USER=root must not become the target user"

        TARGET_USER=ops
        login_check() { warn_if_login_user_not_target_user; printf "CONTINUED\n"; }
        SUDO_USER=ops
        ASSUME_YES=false
        run_status login_check </dev/null
        assert_rc 0 "target user must pass"
        assert_no_out "logged in as" "target user must not warn"
        assert_out CONTINUED "target user must continue"

        SUDO_USER=admin
        ASSUME_YES=true
        run_status login_check </dev/null
        assert_rc 0 "--yes must only warn"
        assert_out "logged in as admin" "warning must name the logged-in user"
        assert_out "AllowUsers" "warning must explain AllowUsers"
        assert_out CONTINUED "--yes must continue"

        ASSUME_YES=false
        run_status login_check <<< "y"
        assert_out CONTINUED "answer y must continue"
        run_status login_check <<< "n"
        assert_rc 0 "answer n exits cleanly"
        assert_out "Aborted by user" "answer n must abort"
        assert_no_out CONTINUED "answer n must not continue"
        run_status login_check </dev/null
        assert_out "Aborted by user" "no answer must abort"
        assert_no_out CONTINUED "no answer must not continue"

        unset SUDO_USER
        logname() { printf "root\n"; }
        run_status login_check <<< "n"
        assert_out "logged in as root" "root login must be reported"
        assert_no_out CONTINUED "root login with answer n must not continue"

        logname() { return 1; }
        run_status login_check </dev/null
        assert_rc 0 "unknown logged-in user"
        assert_out "Cannot determine the logged-in user" "unknown user warning"
        assert_out CONTINUED "unknown user must continue"
    '
}

test_existing_user_requires_authorized_keys() {
    run_case '
        TARGET_USER=sample
        tmp_home="$T/home"
        mkdir -p "$tmp_home"

        user_home_for() {
            [ "$1" = "sample" ] || return 1
            printf "%s\n" "$tmp_home"
        }

        ! target_user_has_authorized_keys "$TARGET_USER" || die "user without authorized_keys must not pass preflight"
        mkdir -p "$tmp_home/.ssh"
        printf "%s\n" "# only a comment" > "$tmp_home/.ssh/authorized_keys"
        ! target_user_has_authorized_keys "$TARGET_USER" || die "comments alone must not pass preflight"
        printf "%s\n" "ssh-ed25519 AAAATEST sample@example" > "$tmp_home/.ssh/authorized_keys"
        target_user_has_authorized_keys "$TARGET_USER"
    '
}

USER_CASE_SETUP='
    TARGET_USER=ops
    ADDUSER_BIN=mock_adduser
    HOME_DIR="$T/home/ops"

    id() { [ -e "$T/user_exists" ]; }
    mock_adduser() { event "adduser $*"; mkdir -p "$HOME_DIR"; : > "$T/user_exists"; }
    user_home_for() {
        case "$1" in
            ops) printf "%s\n" "$HOME_DIR" ;;
            admin) printf "%s\n" "$T/home/admin" ;;
            *) return 1 ;;
        esac
    }
    install() { event "install $*"; mkdir -p "${@: -1}"; }
    chown() { event "chown $*"; }

    reset_user_case() {
        rm -rf "$T/home" "$T/user_exists"
        : > "$EVENTS"
        mkdir -p "$T/home"
        SSH_PUBLIC_KEY=""
        SSH_PUBLIC_KEY_FILE=""
        ASSUME_YES=true
        unset SUDO_USER || true
    }
    keys_file() { printf "%s\n" "$HOME_DIR/.ssh/authorized_keys"; }
    mode_of() { stat -c %a "$1"; }
'

test_create_user_existing_and_new_branches() {
    run_case "$USER_CASE_SETUP"'
        reset_user_case
        : > "$T/user_exists"
        mkdir -p "$HOME_DIR"
        run_status create_target_user_if_needed
        assert_failed "existing user without keys must fail"
        assert_out "has no authorized_keys" "existing user without keys"
        assert_no_event_matches "^adduser"

        reset_user_case
        : > "$T/user_exists"
        mkdir -p "$HOME_DIR/.ssh"
        printf "%s\n" "ssh-ed25519 AAAAOLD old@example" > "$(keys_file)"
        run_status create_target_user_if_needed
        assert_rc 0 "existing user with keys"
        [ "$(cat "$(keys_file)")" = "ssh-ed25519 AAAAOLD old@example" ] || die "existing keys must stay untouched"
        assert_no_event_matches "^adduser"
        assert_out "Using existing user" "existing user message"

        reset_user_case
        : > "$T/user_exists"
        SSH_PUBLIC_KEY="ssh-ed25519 AAAANEW new@example"
        run_status create_target_user_if_needed
        run_status create_target_user_if_needed
        assert_rc 0 "existing user with --ssh-public-key twice"
        [ "$(grep -Fxc "ssh-ed25519 AAAANEW new@example" "$(keys_file)")" = 1 ] || die "public key must be added exactly once"
        [ "$(mode_of "$(keys_file)")" = 600 ] || die "authorized_keys must be mode 600"
        assert_event_matches "^install -d -m 700 -o ops -g ops .*/home/ops/.ssh$"

        reset_user_case
        : > "$T/user_exists"
        mkdir -p "$HOME_DIR/.ssh"
        printf "%s\n" "ssh-ed25519 AAAAONE one@example" > "$(keys_file)"
        SSH_PUBLIC_KEY_FILE="$T/source.pub"
        printf "%s\n%s\n\n" "ssh-ed25519 AAAAONE one@example" "ssh-ed25519 AAAATWO two@example" > "$SSH_PUBLIC_KEY_FILE"
        run_status create_target_user_if_needed
        assert_rc 0 "existing user with --ssh-public-key-file"
        [ "$(wc -l < "$(keys_file)")" = 2 ] || die "merge must add only the missing key"
        grep -Fxq "ssh-ed25519 AAAATWO two@example" "$(keys_file)" || die "missing key must be merged"
        [ "$(mode_of "$(keys_file)")" = 600 ] || die "merged authorized_keys must be mode 600"

        reset_user_case
        : > "$T/user_exists"
        mkdir -p "$T/home/admin/.ssh"
        printf "%s\n" "ssh-ed25519 AAAAADM admin@example" > "$T/home/admin/.ssh/authorized_keys"
        SUDO_USER=admin
        run_status create_target_user_if_needed
        assert_rc 0 "existing user with sudo user keys"
        grep -Fxq "ssh-ed25519 AAAAADM admin@example" "$(keys_file)" || die "sudo user keys must be merged"

        # New user with an explicit public key.
        reset_user_case
        SSH_PUBLIC_KEY="ssh-ed25519 AAAAKEY key@example"
        run_status create_target_user_if_needed
        assert_rc 0 "new user with --ssh-public-key"
        assert_event "adduser --gecos  --disabled-password ops"
        assert_before "adduser --gecos  --disabled-password ops" "chown ops:ops $(keys_file)"
        [ "$(cat "$(keys_file)")" = "ssh-ed25519 AAAAKEY key@example" ] || die "explicit key must be the only key"
        [ "$(mode_of "$(keys_file)")" = 600 ] || die "authorized_keys must be mode 600"

        # New user with a key file.
        reset_user_case
        SSH_PUBLIC_KEY_FILE="$T/source.pub"
        printf "%s\n%s\n" "ssh-ed25519 AAAAONE one@example" "ssh-ed25519 AAAATWO two@example" > "$SSH_PUBLIC_KEY_FILE"
        run_status create_target_user_if_needed
        assert_rc 0 "new user with --ssh-public-key-file"
        [ "$(wc -l < "$(keys_file)")" = 2 ] || die "key file must be merged"

        # New user without a source: no user is created with --yes.
        reset_user_case
        run_status create_target_user_if_needed
        assert_failed "new user without a key source must fail with --yes"
        assert_out "Pass --ssh-public-key or --ssh-public-key-file" "missing key source hint"
        assert_no_event_matches "^adduser"
        [ ! -e "$T/user_exists" ] || die "no user may be created without a key source"

        # Interactive pasted key; end of input fails as an empty key.
        reset_user_case
        ASSUME_YES=false
        run_status create_target_user_if_needed <<< "ssh-ed25519 AAAAPASTE paste@example"
        assert_rc 0 "interactive pasted key"
        grep -Fxq "ssh-ed25519 AAAAPASTE paste@example" "$(keys_file)" || die "pasted key must be written"

        reset_user_case
        ASSUME_YES=false
        run_status create_target_user_if_needed </dev/null
        assert_failed "no answer at the key prompt must fail"
        assert_out "cannot be empty" "key prompt at end of input"
        assert_no_event_matches "^adduser"

        reset_user_case
        TARGET_USER="Bad_Name"
        SSH_PUBLIC_KEY="ssh-ed25519 AAAAKEY key@example"
        run_status create_target_user_if_needed
        assert_failed "invalid username must fail"
        assert_no_event_matches "^adduser"
    '
}

test_validate_target_user_rejects_system_accounts() {
    run_case '
        CREATE_USER=false
        id() { return 0; }
        getent() {
            case "$1:$2" in
                passwd:root) printf "root:x:0:0:root:/root:/bin/bash\n" ;;
                passwd:nobody) printf "nobody:x:65534:65534:nobody:/nonexistent:/usr/sbin/nologin\n" ;;
                *) return 1 ;;
            esac
        }
        TARGET_USER=root
        run_status validate_target_user
        assert_failed "root target must be rejected"
        assert_out "system account" "root target message"
        TARGET_USER=nobody
        run_status validate_target_user
        assert_failed "nobody target must be rejected"
        assert_out "system account" "nobody target message"
        TARGET_USER=nologinuser
        getent() { printf "nologinuser:x:1001:1001::/home/nologinuser:/usr/sbin/nologin\n"; }
        run_status validate_target_user
        assert_failed "non-login shell target must be rejected"
        assert_out "non-login shell" "nologin target message"
    '
}

test_target_user_privileges() {
    run_case '
        TARGET_USER=ops
        usermod() { event "usermod $*"; }
        getent() { [ "$1" = group ] && [ "$2" = docker ] && [ -e "$T/docker_group" ]; }
        common_safe_write_sudoers() { event "sudoers $1|$2"; }

        run_status ensure_target_user_privileges
        assert_rc 0 "ensure_target_user_privileges"
        assert_event "usermod -aG sudo ops"
        assert_event "sudoers /etc/sudoers.d/ops|ops ALL=(ALL) NOPASSWD:ALL"
        assert_event "sudoers /etc/sudoers.d/root|root ALL=(ALL) NOPASSWD:ALL"
        assert_no_event "usermod -aG docker ops"

        : > "$T/docker_group"
        : > "$EVENTS"
        run_status ensure_target_user_privileges
        assert_event "usermod -aG docker ops"
    '
}

# --- packages, locales, time, auto-upgrades, journald ---------------------

test_base_packages_locales_time_and_updates() {
    run_case '
        common_apt_update() { event "apt-update $1"; }
        common_apt_get() { event "apt-get $*"; }
        common_safe_install() { event "safe_install $*"; }
        common_packages_installed() { return 0; }
        install_base_packages >/dev/null
        assert_event "apt-update initial package refresh"
        assert_event "apt-get upgrade -y"
        assert_event_matches "^safe_install .*(^| )nftables( |$)"
        assert_event_matches "^safe_install .*(^| )fail2ban( |$)"
        assert_event_matches "^safe_install .*(^| )python3-systemd( |$)"
        assert_event_matches "^safe_install .*(^| )unattended-upgrades( |$)"
        assert_before "apt-update initial package refresh" "apt-get upgrade -y"
        assert_before "apt-get upgrade -y" "safe_install ca-certificates curl sudo gnupg lsb-release iproute2 nftables fail2ban python3-systemd unattended-upgrades"
        if grep "^safe_install " "$EVENTS" | grep -Eq "(^| )(ufw|iptables)( |$)"; then
            die "base packages must not include UFW or iptables"
        fi

        common_packages_installed() { return 1; }
        run_status install_base_packages
        assert_failed "missing base packages must fail"
        assert_out "Base packages are missing" "missing base package error"
        common_packages_installed() { return 0; }

        : > "$EVENTS"
        common_safe_install() { event "safe_install $*"; }
        common_generate_utf8_locales() { event "locales $1"; }
        run_status configure_locales
        assert_rc 0 "configure_locales"
        assert_event "safe_install locales"
        assert_event "locales /etc/locale.gen"

        : > "$EVENTS"
        common_enable_time_sync() { event "time-sync"; return 0; }
        common_system_clock_synchronized() { return 0; }
        run_status configure_time_sync
        assert_rc 0 "configure_time_sync"
        assert_event "time-sync"
        assert_out "System clock is synchronized" "time sync success message"

        UNATTENDED_UPGRADES_CONF="$T/apt/apt.conf.d/50unattended-upgrades"
        AUTO_UPGRADES_CONF="$T/apt/apt.conf.d/20auto-upgrades"
        common_systemd_running() { return 1; }
        run_status configure_unattended_upgrades
        assert_rc 0 "configure_unattended_upgrades"
        grep -Fq "\"origin=Debian,codename=\${distro_codename}-security,label=Debian-Security\";" "$UNATTENDED_UPGRADES_CONF" || die "unattended-upgrades must keep Debian security origins"
        ! grep -Eq "ESMApps|ESM:" "$UNATTENDED_UPGRADES_CONF" || die "unattended-upgrades must not include Ubuntu ESM"
        grep -Fq "APT::Periodic::Unattended-Upgrade \"1\";" "$AUTO_UPGRADES_CONF" || die "periodic auto-upgrades missing"
        [ "$(stat -c %a "$UNATTENDED_UPGRADES_CONF")" = 644 ] || die "unattended-upgrades mode must be 644"
        cp "$UNATTENDED_UPGRADES_CONF" "$T/unattended.before"
        run_status configure_unattended_upgrades
        assert_rc 0 "repeat configure_unattended_upgrades"
        cmp "$UNATTENDED_UPGRADES_CONF" "$T/unattended.before" || die "repeat must write the same content"

        JOURNALD_CONF="$T/journald/00-journal-size.conf"
        run_status configure_journald_limit
        assert_rc 0 "configure_journald_limit"
        grep -Fxq "SystemMaxUse=500M" "$JOURNALD_CONF" || die "journald limit missing"
        grep -Fxq "SystemMaxFileSize=100M" "$JOURNALD_CONF" || die "journald file limit missing"
        [ "$(stat -c %a "$JOURNALD_CONF")" = 644 ] || die "journald config mode must be 644"
    '
}

test_fail2ban_jail_is_backed_up_before_overwrite() {
    run_case '
        FAIL2BAN_JAIL_FILE="$T/fail2ban/jail.local"
        mkdir -p "$T/fail2ban"
        service_unit_enable_now() { event "enable $*"; }
        service_unit_start() { event "start $*"; }
        systemctl() { event "systemctl $*"; }
        common_systemd_running() { return 1; }
        date() { local n; n=$(( $(cat "$T/clock" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$T/clock"; echo "TS$n"; }
        backups() { find "$T/fail2ban" -name "jail.local.backup.*" | wc -l; }

        SSH_PORT=2222
        run_status configure_fail2ban
        assert_rc 0 "first configure_fail2ban"
        grep -Fxq "port = 2222" "$FAIL2BAN_JAIL_FILE" || die "jail lacks the SSH port"
        grep -Fxq "backend = systemd" "$FAIL2BAN_JAIL_FILE" || die "jail lacks the systemd backend"
        grep -Fxq "banaction = nftables-multiport" "$FAIL2BAN_JAIL_FILE" || die "jail must use nftables banaction"
        grep -Fxq "banaction_allports = nftables-allports" "$FAIL2BAN_JAIL_FILE" || die "jail must use nftables allports banaction"
        [ "$(backups)" = 0 ] || die "a fresh install must not create a backup"

        touch -d "2001-01-01" "$FAIL2BAN_JAIL_FILE"
        run_status configure_fail2ban
        [ "$(backups)" = 0 ] || die "a repeat run with the same content must not create a backup"
        [ "$(stat -c %Y "$FAIL2BAN_JAIL_FILE")" -lt 1000000000 ] || die "an up-to-date jail must not be rewritten"

        printf "# operator edit\n" >> "$FAIL2BAN_JAIL_FILE"
        run_status configure_fail2ban
        assert_rc 0 "configure_fail2ban over an edited jail"
        [ "$(backups)" = 1 ] || die "an edited jail must be backed up once"
        ! grep -Fq "# operator edit" "$FAIL2BAN_JAIL_FILE" || die "the edited jail was not replaced"
        grep -Fq "# operator edit" "$T"/fail2ban/jail.local.backup.* || die "the backup lacks the operator edit"
    '
}

# --- swap, Docker, Backports kernel ---------------------------------------

test_swap_policy_and_creation() {
    run_case '
        SWAPFILE_PATH="$T/swapfile"
        FSTAB_FILE="$T/fstab"
        MEMINFO_FILE="$T/meminfo"
        DF_AVAILABLE_KB=10485760
        df() { printf "Filesystem 1024-blocks Used Available Capacity Mounted on\nfs 10000000 1000 %s 1%% /\n" "$DF_AVAILABLE_KB"; }
        swapon() {
            event "swapon $*"
            if [ "$1" = --show ]; then
                if [ -e "$T/active_swap" ]; then printf "%s\n" "$SWAPFILE_PATH"; fi
                return 0
            fi
            [ ! -e "$T/swapon_fails" ] || return 1
            : > "$T/active_swap"
        }
        swapoff() { event "swapoff $*"; [ ! -e "$T/swapoff_fails" ] || return 1; rm -f "$T/active_swap"; }
        mkswap() { event "mkswap $*"; [ ! -e "$T/mkswap_fails" ]; }
        fallocate() { event "fallocate $*"; [ ! -e "$T/fallocate_fails" ] || return 1; : > "$3"; }
        dd() {
            event "dd $*"
            [ ! -e "$T/dd_fails" ] || return 1
            local arg
            for arg in "$@"; do
                case "$arg" in of=*) : > "${arg#of=}" ;; esac
            done
        }
        write_mem() { printf "MemTotal: %s kB\n" "$1" > "$MEMINFO_FILE"; }
        reset_swap() {
            rm -rf "$SWAPFILE_PATH" "$T/active_swap" "$T/target-swap" "$T"/.fstab.* \
                "$T/fallocate_fails" "$T/dd_fails" "$T/mkswap_fails" "$T/swapon_fails" "$T/swapoff_fails"
            printf "UUID=abc / ext4 defaults 0 1\n" > "$FSTAB_FILE"
            write_mem 989184
            DF_AVAILABLE_KB=10485760
            SKIP_SWAP=false; SWAP_SIZE_GB=0; SWAP_SIZE_SET=false
            : > "$EVENTS"
        }
        assert_no_create() { assert_no_event_matches "^(fallocate|dd|mkswap|swapoff)"; }

        # Policy matrix: RAM <= 1 GiB -> 1 GiB, 1-2 GiB -> 2 GiB, > 2 GiB -> none.
        write_mem 524288; SKIP_SWAP=false; SWAP_SIZE_SET=false; SWAP_SIZE_GB=0
        resolve_swap_policy
        [ "$SWAP_POLICY_MODE" = auto ] && [ "$SWAP_POLICY_SIZE_GB" = 1 ] || die "<=1 GiB policy"
        write_mem 1048576; resolve_swap_policy
        [ "$SWAP_POLICY_MODE" = auto ] && [ "$SWAP_POLICY_SIZE_GB" = 1 ] || die "1 GiB boundary"
        write_mem 1048577; resolve_swap_policy
        [ "$SWAP_POLICY_MODE" = auto ] && [ "$SWAP_POLICY_SIZE_GB" = 2 ] || die "1-2 GiB policy"
        write_mem 2097152; resolve_swap_policy
        [ "$SWAP_POLICY_MODE" = auto ] && [ "$SWAP_POLICY_SIZE_GB" = 2 ] || die "2 GiB boundary"
        write_mem 2097153; resolve_swap_policy
        [ "$SWAP_POLICY_MODE" = auto ] && [ "$SWAP_POLICY_SIZE_GB" = 0 ] || die ">2 GiB policy"
        write_mem 1048576; SWAP_SIZE_SET=true; SWAP_SIZE_GB=4; resolve_swap_policy
        [ "$SWAP_POLICY_MODE" = explicit ] && [ "$SWAP_POLICY_SIZE_GB" = 4 ] || die "explicit override"
        SKIP_SWAP=true; SWAP_SIZE_SET=true; SWAP_SIZE_GB=4; resolve_swap_policy
        [ "$SWAP_POLICY_MODE" = skip ] && [ "$SWAP_POLICY_SIZE_GB" = 0 ] || die "skip wins over explicit"
        printf "garbage\n" > "$MEMINFO_FILE"; SKIP_SWAP=false; SWAP_SIZE_SET=false; SWAP_SIZE_GB=0
        resolve_swap_policy
        [ "$SWAP_POLICY_MODE" = auto ] && [ "$SWAP_POLICY_SIZE_GB" = 0 ] || die "unknown RAM must skip auto swap"

        # Automatic 1 GiB swap on a 966 MiB host.
        reset_swap
        run_status configure_swap
        assert_rc 0 "auto swap on 1 GiB"
        assert_event "fallocate -l 1G $SWAPFILE_PATH"
        assert_before "fallocate -l 1G $SWAPFILE_PATH" "mkswap $SWAPFILE_PATH"
        assert_before "mkswap $SWAPFILE_PATH" "swapon $SWAPFILE_PATH"
        [ "$(stat -c %a "$SWAPFILE_PATH")" = 600 ] || die "auto swapfile must be mode 600"
        [ "$(grep -c "^$SWAPFILE_PATH none swap sw 0 0" "$FSTAB_FILE")" = 1 ] || die "auto fstab line must appear once"
        assert_out "Swapfile enabled (1G, auto)" "auto swap success message"

        # Repeated run sees the active swap and changes nothing.
        : > "$EVENTS"
        run_status configure_swap
        assert_rc 0 "repeated swap"
        assert_out "Active swap already detected" "repeated swap message"
        assert_no_event_matches "^(fallocate|dd|mkswap|swapoff)"

        # Large or unknown RAM: automatic policy skips.
        reset_swap; write_mem 4194304
        run_status configure_swap
        assert_rc 0 "auto skip >2 GiB"
        assert_out "no swap for RAM > 2 GiB" "large RAM auto message"
        assert_no_create
        [ ! -e "$SWAPFILE_PATH" ] || die "large RAM auto must not create swapfile"
        reset_swap; printf "garbage\n" > "$MEMINFO_FILE"
        run_status configure_swap
        assert_rc 0 "auto skip unknown RAM"
        assert_out "unknown RAM" "unknown RAM auto message"
        assert_no_create
        [ ! -e "$SWAPFILE_PATH" ] || die "unknown RAM auto must not create swapfile"

        # Flag disables swap even on small hosts.
        reset_swap; SKIP_SWAP=true
        run_status configure_swap
        assert_rc 0 "skip swap"
        assert_out "Skipping swap creation" "skip swap message"
        assert_no_create
        [ ! -e "$SWAPFILE_PATH" ] || die "skip swap must not create file"

        # Explicit --swap-size-gb overrides auto.
        reset_swap; SWAP_SIZE_SET=true; SWAP_SIZE_GB=2
        run_status configure_swap
        assert_rc 0 "explicit 2G"
        assert_event "fallocate -l 2G $SWAPFILE_PATH"

        # Existing active swap is left alone.
        reset_swap; : > "$T/active_swap"
        run_status configure_swap
        assert_rc 0 "active swap"
        assert_out "Active swap already detected" "active swap message"
        assert_no_event_matches "^(fallocate|dd|mkswap|swapoff)"

        # Existing inactive /swapfile is not clobbered.
        reset_swap; printf "data\n" > "$SWAPFILE_PATH"
        run_status configure_swap
        assert_rc 0 "existing swapfile"
        assert_no_create
        [ "$(cat "$SWAPFILE_PATH")" = data ] || die "existing swapfile must stay untouched"

        # Symlink and directory at /swapfile are rejected without touching them.
        reset_swap; printf "target\n" > "$T/target-swap"; ln -s "$T/target-swap" "$SWAPFILE_PATH"
        run_status configure_swap
        assert_failed "symlink swapfile rejected"
        assert_out "not a regular file" "symlink message"
        assert_no_create
        [ -L "$SWAPFILE_PATH" ] && [ "$(cat "$T/target-swap")" = target ] || die "symlink target must stay untouched"
        reset_swap; mkdir "$SWAPFILE_PATH"
        run_status configure_swap
        assert_failed "directory swapfile rejected"
        assert_no_create
        rmdir "$SWAPFILE_PATH"

        # Insufficient free space: auto skips with warning, explicit fails.
        reset_swap; DF_AVAILABLE_KB=1000000
        run_status configure_swap
        assert_rc 0 "auto low space"
        assert_out "Not enough free space" "auto low space warning"
        assert_no_create
        reset_swap; SWAP_SIZE_SET=true; SWAP_SIZE_GB=2; DF_AVAILABLE_KB=1000000
        run_status configure_swap
        assert_failed "explicit low space"
        assert_out "Not enough free space" "explicit low space error"
        assert_no_create
        [ ! -e "$SWAPFILE_PATH" ] || die "low space must not create swapfile"

        # fallocate fails -> dd fallback.
        reset_swap; : > "$T/fallocate_fails"
        run_status configure_swap
        assert_rc 0 "dd fallback"
        assert_event_matches "^fallocate -l 1G $SWAPFILE_PATH"
        assert_event_matches "^dd .*of=$SWAPFILE_PATH .*count=1024"
        assert_event "mkswap $SWAPFILE_PATH"
        [ "$(stat -c %a "$SWAPFILE_PATH")" = 600 ] || die "dd swapfile must be mode 600"

        # Both creation methods fail -> no file and no fstab change.
        reset_swap; : > "$T/fallocate_fails"; : > "$T/dd_fails"
        run_status configure_swap
        assert_failed "creation failure"
        assert_out "Could not create" "creation failure message"
        [ ! -e "$SWAPFILE_PATH" ] || die "failed creation must remove swapfile"
        assert_no_event_matches "^mkswap"
        [ "$(grep -c "^$SWAPFILE_PATH" "$FSTAB_FILE")" = 0 ] || die "failed creation must not touch fstab"

        # mkswap fails -> file removed, no swapon/fstab change.
        reset_swap; : > "$T/mkswap_fails"
        run_status configure_swap
        assert_failed "mkswap failure"
        assert_out "Could not format" "mkswap failure message"
        [ ! -e "$SWAPFILE_PATH" ] || die "mkswap failure must remove swapfile"
        assert_no_event_matches "^swapon $SWAPFILE_PATH"
        [ "$(grep -c "^$SWAPFILE_PATH" "$FSTAB_FILE")" = 0 ] || die "mkswap failure must not touch fstab"

        # swapon fails -> file removed, fstab unchanged.
        reset_swap; : > "$T/swapon_fails"
        run_status configure_swap
        assert_failed "swapon failure"
        assert_out "Could not enable" "swapon failure message"
        [ ! -e "$SWAPFILE_PATH" ] || die "swapon failure must remove swapfile"
        [ "$(grep -c "^$SWAPFILE_PATH" "$FSTAB_FILE")" = 0 ] || die "swapon failure must not touch fstab"

        # fstab write fails -> swapoff, remove created file, preserve fstab, no temp files.
        reset_swap
        printf "UUID=keep / ext4 defaults 0 1\n" > "$FSTAB_FILE"
        fstab_before="$(cat "$FSTAB_FILE")"
        mv() {
            local last=""
            for last in "$@"; do :; done
            [ "$last" != "$FSTAB_FILE" ] || return 1
            command mv "$@"
        }
        run_status configure_swap
        unset -f mv
        assert_failed "fstab write failure"
        assert_out "Could not write" "fstab failure message"
        assert_event "swapoff $SWAPFILE_PATH"
        [ ! -e "$SWAPFILE_PATH" ] || die "fstab failure must remove swapfile"
        [ "$(cat "$FSTAB_FILE")" = "$fstab_before" ] || die "fstab failure must preserve original fstab"
        [ -z "$(find "$T" -maxdepth 1 -name ".fstab.*" -print -quit)" ] || die "fstab temp must be removed"

        # An existing fstab entry is not duplicated.
        reset_swap
        printf "%s none swap sw 0 0\n" "$SWAPFILE_PATH" >> "$FSTAB_FILE"
        run_status configure_swap
        assert_rc 0 "existing fstab entry"
        [ "$(grep -c "^$SWAPFILE_PATH none swap sw 0 0" "$FSTAB_FILE")" = 1 ] || die "fstab line must not be duplicated"

        # A custom existing fstab entry for the same swapfile is left alone.
        reset_swap
        printf "%s swap swap defaults,pri=5 0 0\n" "$SWAPFILE_PATH" >> "$FSTAB_FILE"
        run_status configure_swap
        assert_rc 0 "existing custom fstab entry"
        [ "$(grep -c "^$SWAPFILE_PATH " "$FSTAB_FILE")" = 1 ] || die "custom fstab line must not be duplicated"
        grep -Fxq "$SWAPFILE_PATH swap swap defaults,pri=5 0 0" "$FSTAB_FILE" || die "custom fstab line must stay"
    '
}

test_docker_repository_and_packages() {
    run_case '
        DOCKER_KEYRING="$T/keyrings/docker.gpg"
        DOCKER_SOURCES_FILE="$T/docker.sources"
        ID=debian
        VERSION_CODENAME=trixie
        TARGET_USER=ops
        common_install_apt_key() { event "apt-key $*"; [ -z "${KEY_FAILS:-}" ] && : > "$2"; }
        dpkg() { printf "amd64\n"; }
        common_apt_sources_changed() { event "apt-sources-changed"; }
        common_apt_update() { event "apt-update $1"; }
        common_safe_install() { event "safe_install $*"; }
        common_systemd_running() { return 1; }
        groupadd() { event "groupadd $*"; }
        ensure_target_user_privileges() { event ensure_target_user_privileges; }
        dpkg-query() { printf "install ok installed\n"; }
        docker() { :; }

        run_status install_docker_ce
        assert_rc 0 "install_docker_ce"
        assert_event "apt-key docker $DOCKER_KEYRING"
        for line in "URIs: https://download.docker.com/linux/debian" "Suites: trixie" "Architectures: amd64" "Signed-By: $DOCKER_KEYRING"; do
            grep -Fxq "$line" "$DOCKER_SOURCES_FILE" || die "docker.sources lacks: $line"
        done
        assert_event "safe_install docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin"
        assert_before "apt-key docker $DOCKER_KEYRING" "apt-sources-changed"
        assert_before "apt-sources-changed" "apt-update Docker repository refresh"
        assert_before "apt-update Docker repository refresh" "safe_install docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin"
        assert_before "groupadd -f docker" ensure_target_user_privileges

        : > "$EVENTS"
        rm -f "$DOCKER_SOURCES_FILE"
        KEY_FAILS=1
        run_status install_docker_ce
        assert_rc 1 "install_docker_ce with a refused key"
        [ ! -e "$DOCKER_SOURCES_FILE" ] || die "a refused key must not add the Docker repository"
        assert_no_event_matches "^apt-update"
        assert_no_event_matches "^safe_install"

        # apt-get reported success, but a package is not installed.
        KEY_FAILS=""
        dpkg-query() { printf "deinstall ok config-files\n"; }
        run_status install_docker_ce
        assert_rc 1 "install_docker_ce must verify installed packages"
        assert_out "Docker CE packages are not installed" "missing Docker package error"
        assert_no_event_matches "^groupadd"
    '
}

test_docker_published_ports_warning() {
    run_case '
        docker() { printf "app 0.0.0.0:443->443/tcp, 0.0.0.0:8443->8443/udp\n"; }
        ss() { printf "udp UNCONN 0 0 0.0.0.0:8443 0.0.0.0:* users:((\"docker-proxy\",pid=1,fd=1))\n"; }
        run_status report_docker_published_ports
        assert_rc 0 "report_docker_published_ports"
        assert_out "Docker publishes container ports" "published ports warning"
        assert_out "docker ps; ss -tulpn" "verification commands hint"
        assert_out "Docker running container: app" "running container line"
        assert_out "Docker-related listener" "ss listener line"
    '
}

test_backports_kernel_comes_from_backports() {
    run_case '
        INSTALL_KERNEL_BACKPORTS=true
        BACKPORTS_SOURCES_FILE="$T/debian-backports.sources"
        VERSION_ID=12
        dpkg() {
            case "$1" in
                --print-architecture) printf "amd64\n" ;;
                *) event "dpkg $*" ;;
            esac
        }
        common_apt_sources_changed() { event "apt-sources-changed"; }
        common_apt_update() { event "apt-update $1"; }
        common_safe_install() { event "safe_install $*"; }
        common_package_installed_from() { event "installed-from $*"; }

        run_status install_backports_kernel
        assert_rc 0 "install_backports_kernel"
        grep -Fxq "Suites: bookworm-backports" "$BACKPORTS_SOURCES_FILE" || die "backports source not written"
        assert_event "safe_install -t bookworm-backports linux-image-amd64 linux-headers-amd64"
        assert_before "apt-sources-changed" "apt-update Backports repository refresh"
        assert_before "apt-update Backports repository refresh" "safe_install -t bookworm-backports linux-image-amd64 linux-headers-amd64"
        assert_out "installed successfully" "success is reported when the install worked"
        assert_event "installed-from bookworm-backports linux-image-amd64 linux-headers-amd64"

        common_package_installed_from() { return 1; }
        run_status install_backports_kernel
        assert_failed "a kernel that did not come from Backports must fail the step"
        assert_no_out "installed successfully" "kernel from the default release"
        common_package_installed_from() { event "installed-from $*"; }

        common_safe_install() { return 1; }
        run_status install_backports_kernel
        assert_failed "a failed Backports kernel installation must fail the step"
        assert_no_out "installed successfully" "failure"
    '
    run_case '
        INSTALL_KERNEL_BACKPORTS=true
        BACKPORTS_SOURCES_FILE="$T/debian-backports.sources"
        VERSION_ID=13
        common_apt_update() { event "apt-update $1"; }
        common_safe_install() { event "safe_install $*"; }
        run_status install_backports_kernel
        assert_rc 0 "install_backports_kernel on Debian 13"
        assert_out "already includes a modern kernel" "skip on Debian 13"
        [ ! -e "$BACKPORTS_SOURCES_FILE" ] || die "Debian 13 must not get a Backports source"
        assert_no_event_matches "^(apt-update|safe_install)"
    '
}

# --- sysctl and nftables ---------------------------------------------------

test_sysctl_tiers_and_forwarding() {
    run_case '
        check_tier() {
            local ram="$1" default="$2" max="$3" backlog="$4" somax="$5" conntrack="$6" out
            out="$(render_sysctl_conf "$ram")"
            grep -qxF "net.core.rmem_default = $default" <<<"$out" || die "RAM $ram rmem_default expected $default"
            grep -qxF "net.core.wmem_default = $default" <<<"$out" || die "RAM $ram wmem_default expected $default"
            grep -qxF "net.core.rmem_max = $max" <<<"$out" || die "RAM $ram rmem_max expected $max"
            grep -qxF "net.core.wmem_max = $max" <<<"$out" || die "RAM $ram wmem_max expected $max"
            grep -qxF "net.ipv4.tcp_rmem = 4096 $default $max" <<<"$out" || die "RAM $ram tcp_rmem mismatch"
            grep -qxF "net.ipv4.tcp_wmem = 4096 $default $max" <<<"$out" || die "RAM $ram tcp_wmem mismatch"
            grep -qxF "net.core.netdev_max_backlog = $backlog" <<<"$out" || die "RAM $ram backlog mismatch"
            grep -qxF "net.core.somaxconn = $somax" <<<"$out" || die "RAM $ram somaxconn mismatch"
            grep -qxF "net.netfilter.nf_conntrack_max = $conntrack" <<<"$out" || die "RAM $ram conntrack mismatch"
        }

        QDISC=fq; FORWARD=false; FORWARD_IPV6=false
        check_tier 524288 262144 16777216 5000 4096 32768
        check_tier 1048576 262144 16777216 5000 4096 32768
        check_tier 1048577 262144 16777216 8192 4096 65536
        check_tier 2097152 262144 16777216 8192 4096 65536
        check_tier 2097153 524288 16777216 8192 8192 65536
        check_tier 3145728 524288 16777216 8192 8192 65536
        check_tier 4194304 524288 33554432 16384 8192 131072
        check_tier 8388608 524288 33554432 16384 8192 131072

        out="$(render_sysctl_conf 1048576)"
        for line in "net.core.default_qdisc = fq" "net.ipv4.tcp_congestion_control = bbr" \
            "net.core.optmem_max = 2097152" "net.ipv4.udp_rmem_min = 16384" "net.ipv4.udp_wmem_min = 16384" \
            "net.ipv4.tcp_fastopen = 3" "net.ipv4.tcp_slow_start_after_idle = 0" \
            "net.ipv4.tcp_mtu_probing = 1" "net.ipv4.tcp_syncookies = 1" "net.ipv4.tcp_tw_reuse = 1" \
            "net.ipv4.tcp_fin_timeout = 15" "net.ipv4.conf.all.rp_filter = 2" "net.ipv4.conf.default.rp_filter = 2" \
            "vm.swappiness = 10"; do
            grep -qxF "$line" <<<"$out" || die "sysctl baseline lacks: $line"
        done
        ! grep -Eq "(^|[^a-z])udp_mem|overcommit_memory|kernel.pid_max|vm.min_free_kbytes|ip_forward|tcp_timeout_established|udp_timeout" <<<"$out" || \
            die "default sysctl must not enable forwarding, byte-sized udp_mem or heavy VPS tuning"
        grep -Fq "net.ipv6.conf.all.forwarding" <<<"$out" && die "IPv6 forwarding must be off by default"

        FORWARD=true; QDISC=fq_codel
        out="$(render_sysctl_conf 2097152)"
        grep -qxF "net.ipv4.ip_forward = 1" <<<"$out" || die "forward profile must set ip_forward"
        grep -qxF "net.core.default_qdisc = fq_codel" <<<"$out" || die "qdisc flag must be used"
        grep -qxF "net.netfilter.nf_conntrack_udp_timeout = 60" <<<"$out" || die "forward must set UDP timeout"
        grep -qxF "net.netfilter.nf_conntrack_udp_timeout_stream = 120" <<<"$out" || die "forward must set UDP stream timeout"
        grep -qxF "net.netfilter.nf_conntrack_tcp_timeout_established = 1800" <<<"$out" || die "forward must set established timeout"
        grep -Fq "net.ipv6.conf.all.forwarding" <<<"$out" && die "IPv6 forwarding needs an explicit flag"

        FORWARD=false; FORWARD_IPV6=true
        out="$(render_sysctl_conf 1048576)"
        grep -qxF "net.ipv6.conf.all.forwarding = 1" <<<"$out" || die "explicit IPv6 forwarding flag must be rendered"
        grep -Fq "net.ipv4.ip_forward" <<<"$out" && die "IPv6 forwarding alone must not enable IPv4 forwarding"
    '
}

test_configure_sysctl_modules_and_tproxy() {
    run_case '
        SYSCTL_CONF_FILE="$T/sysctl/99-vps-universal.conf"
        MODULES_LOAD_FILE="$T/modules/99-vps-universal.conf"
        QDISC=fq; FORWARD=false; FORWARD_IPV6=false; ENABLE_TPROXY=false
        modprobe() { event "modprobe $*"; }
        sysctl() { event "sysctl $*"; }
        grep() {
            case "$*" in
                *MemTotal*) printf "MemTotal:       2097152 kB\n" ;;
                *) command grep "$@" ;;
            esac
        }

        run_status configure_sysctl
        assert_rc 0 "configure_sysctl"
        for module in tcp_bbr tun wireguard nf_conntrack; do
            grep -Fxq "$module" "$MODULES_LOAD_FILE" || die "modules-load file lacks: $module"
            assert_event "modprobe $module"
        done
        ! grep -Fq "nft_tproxy" "$MODULES_LOAD_FILE" || die "nft_tproxy must not load without --tproxy"
        grep -qxF "net.core.rmem_max = 16777216" "$SYSCTL_CONF_FILE" || die "2 GiB sysctl tier expected"
        assert_event "sysctl -e -p $SYSCTL_CONF_FILE"

        : > "$EVENTS"
        sysctl() { return 1; }
        run_status configure_sysctl
        assert_rc 0 "configure_sysctl must warn when sysctl fails"
        assert_out "reported errors" "sysctl failure warning"
        assert_no_out "Sysctl baseline applied" "no success log when sysctl fails"

        : > "$EVENTS"
        ENABLE_TPROXY=true
        run_status configure_sysctl
        assert_rc 0 "configure_sysctl with tproxy"
        grep -Fxq "nft_tproxy" "$MODULES_LOAD_FILE" || die "--tproxy must add nft_tproxy"
        assert_event "modprobe nft_tproxy"
    '
}

test_preflight_and_firewall_candidate() {
    run_case '
        current_ssh_port() { printf "22\n"; }
        common_systemd_running() { return 1; }
        SSHD_CONFIG_FILE="$T/sshd_config"
        : > "$SSHD_CONFIG_FILE"
        sshd() { printf "port 22\n"; }
        SSH_PORT=2222
        run_status preflight_system_checks
        assert_failed "non-systemd port change must fail preflight"
        assert_out "systemd is not available" "non-systemd preflight message"
        [ ! -s "$EVENTS" ] || die "preflight must not run steps: $(event_log)"

        SSH_PORT=22
        run_status preflight_system_checks
        assert_rc 0 "same port without systemd must pass preflight"
    '
    run_case '
        current_ssh_port() { printf "22\n"; }
        common_systemd_running() { return 0; }
        systemctl() { return 1; }
        sshd() { return 1; }
        SSH_PORT=2222
        run_status preflight_system_checks
        assert_failed "a failed sshd -T must stop preflight"
        assert_out "sshd -T failed" "preflight sshd failure message"
    '
    run_case '
        current_ssh_port() { printf "22\n"; }
        common_systemd_running() { return 0; }
        SSH_PORT=2222
        systemctl() {
            event "systemctl $*"
            case "$*" in
                *is-active*ssh.socket*) return 1 ;;
                *is-enabled*ssh.socket*) return 0 ;;
                *) return 0 ;;
            esac
        }
        run_status preflight_system_checks
        assert_failed "ssh.socket activation must block port change"
        assert_out "ssh.socket is active or enabled" "ssh.socket refusal message"
    '
    run_case '
        current_ssh_port() { printf "22\n"; }
        common_systemd_running() { return 0; }
        SSH_PORT=2222
        SSHD_CONFIG_FILE="$T/sshd_config"
        printf "ListenAddress 0.0.0.0:22\nListenAddress [::]:22\n" > "$SSHD_CONFIG_FILE"
        systemctl() { return 1; }
        sshd() { printf "port 22\nlistenaddress [::]:22\nlistenaddress 0.0.0.0:22\n"; }
        run_status preflight_system_checks
        assert_failed "explicit ListenAddress on another port must block port change"
        assert_out "ListenAddress sets another port" "ListenAddress refusal message"
        assert_out "ListenAddress 0.0.0.0:22" "ListenAddress refusal must name the directive"
    '
    run_case '
        current_ssh_port() { printf "22\n"; }
        common_systemd_running() { return 0; }
        SSH_PORT=2222
        SSHD_CONFIG_FILE="$T/sshd_config"
        printf "ListenAddress 0.0.0.0:2222\n" > "$SSHD_CONFIG_FILE"
        systemctl() { return 1; }
        sshd() { printf "port 22\n"; }
        run_status preflight_system_checks
        assert_rc 0 "ListenAddress matching the new port must pass"
    '
    run_case '
        current_ssh_port() { printf "22\n"; }
        common_systemd_running() { return 0; }
        SSH_PORT=2222
        SSHD_CONFIG_FILE="$T/sshd_config"
        printf "#ListenAddress 0.0.0.0\nPort 22\n" > "$SSHD_CONFIG_FILE"
        systemctl() { return 1; }
        sshd() { printf "port 22\nlistenaddress [::]:22\nlistenaddress 0.0.0.0:22\n"; }
        run_status preflight_system_checks
        assert_rc 0 "OpenSSH 10 default listenaddress output must not block a port change"
    '
    run_case '
        current_ssh_port() { printf "22\n"; }
        common_systemd_running() { return 0; }
        SSH_PORT=2222
        SSHD_CONFIG_DIR="$T/ssh"
        SSHD_CONFIG_FILE="$T/ssh/sshd_config"
        mkdir -p "$T/ssh/sshd_config.d"
        printf "Include sshd_config.d/*.conf\n" > "$SSHD_CONFIG_FILE"
        printf "ListenAddress 127.0.0.1:2200\n" > "$T/ssh/sshd_config.d/10-listen.conf"
        systemctl() { return 1; }
        sshd() { printf "port 22\n"; }
        run_status preflight_system_checks
        assert_failed "conflicting ListenAddress in an Include file must block port change"
        assert_out "10-listen.conf" "Include conflict must name the included file"
    '
    run_case '
        current_ssh_port() { printf "22\n"; }
        common_systemd_running() { return 0; }
        SSH_PORT=2222
        SSHD_CONFIG_DIR="$T/ssh"
        SSHD_CONFIG_FILE="$T/ssh/sshd_config"
        mkdir -p "$T/ssh/sshd_config.d"
        printf "ListenAddress=0.0.0.0:22\n" > "$SSHD_CONFIG_FILE"
        systemctl() { return 1; }
        sshd() { printf "port 22\n"; }
        run_status preflight_system_checks
        assert_failed "ListenAddress=value syntax must block port change"
        assert_out "ListenAddress 0.0.0.0:22" "equals syntax conflict must be named"
        printf "ListenAddress = 0.0.0.0:22\n" > "$SSHD_CONFIG_FILE"
        run_status preflight_system_checks
        assert_failed "ListenAddress = value syntax must block port change"
        printf "ListenAddress=0.0.0.0:2222\n" > "$SSHD_CONFIG_FILE"
        run_status preflight_system_checks
        assert_rc 0 "ListenAddress=value matching the new port must pass"
    '
    run_case '
        current_ssh_port() { printf "22\n"; }
        common_systemd_running() { return 0; }
        SSH_PORT=2222
        SSHD_CONFIG_DIR="$T/ssh"
        SSHD_CONFIG_FILE="$T/ssh/sshd_config"
        mkdir -p "$T/ssh/sshd_config.d"
        printf "Include \"%s/sshd_config.d/*.conf\"\n" "$T/ssh" > "$SSHD_CONFIG_FILE"
        printf "ListenAddress 127.0.0.1:2200\n" > "$T/ssh/sshd_config.d/10-quoted.conf"
        systemctl() { return 1; }
        sshd() { printf "port 22\n"; }
        run_status preflight_system_checks
        assert_failed "quoted Include must be read and block port change"
        assert_out "10-quoted.conf" "quoted Include conflict must name the included file"
    '
    run_case '
        current_ssh_port() { printf "22\n"; }
        common_systemd_running() { return 0; }
        SSH_PORT=2222
        SSHD_CONFIG_DIR="$T/ssh"
        SSHD_CONFIG_FILE="$T/ssh/sshd_config"
        mkdir -p "$T/ssh/dropins"
        printf "Include dropins/*.conf\n" > "$SSHD_CONFIG_FILE"
        printf "Include extra.conf\n" > "$T/ssh/dropins/10-nested.conf"
        printf "ListenAddress 127.0.0.1:2200\n" > "$T/ssh/extra.conf"
        printf "ListenAddress 127.0.0.1:2222\n" > "$T/ssh/dropins/extra.conf"
        systemctl() { return 1; }
        sshd() { printf "port 22\n"; }
        run_status preflight_system_checks
        assert_failed "relative Include must resolve under SSHDIR, not the including file directory"
        assert_out "$T/ssh/extra.conf" "relative Include conflict must name the SSHDIR file"
        ! grep -Fq "$T/ssh/dropins/extra.conf" "$T/out" || die "decoy file in the included directory must not be read"
    '
    run_case '
        current_ssh_port() { printf "22\n"; }
        common_systemd_running() { return 0; }
        SSH_PORT=2222
        SSHD_CONFIG_FILE="$T/sshd_config"
        printf "ListenAddress 0.0.0.0\nListenAddress ::\n" > "$SSHD_CONFIG_FILE"
        systemctl() { return 1; }
        sshd() { printf "port 22\n"; }
        run_status preflight_system_checks
        assert_rc 0 "ListenAddress without a port follows the new Port"
    '
    run_case '
        NFTABLES_CONF="$T/etc/nftables.conf"
        mkdir -p "$T/etc"
        nft() { event "nft $*"; [ ! -e "$T/nft_fail" ] || return 1; }
        run_status validate_firewall_candidate
        assert_rc 0 "valid firewall candidate"
        [ -z "$(find "$T/etc" -name ".nftables-precheck.*" -print -quit)" ] || die "precheck temp file must be removed"
        : > "$T/nft_fail"
        run_status validate_firewall_candidate
        assert_failed "invalid firewall candidate must stop before SSH"
        assert_out "SSH was not changed" "precheck failure message"
        [ -z "$(find "$T/etc" -name ".nftables-precheck.*" -print -quit)" ] || die "failed precheck temp file must be removed"
    '
}

test_firewall_rendering_rules() {
    run_case '
        SSH_PORT=2222; ALLOW_TCP=(); ALLOW_UDP=(); ALLOW_ESP=false; FORWARD=false
        out="$(render_nftables_conf)"
        grep -Fxq "table inet vps_universal {" <<<"$out" || die "own table missing"
        grep -Fq "type filter hook input priority filter; policy drop;" <<<"$out" || die "input policy must drop"
        grep -Fq "iifname \"lo\" accept" <<<"$out" || die "loopback rule missing"
        grep -Fq "ct state established,related accept" <<<"$out" || die "established rule missing"
        grep -Fq "ip protocol icmp accept" <<<"$out" || die "ICMP rule missing"
        grep -Fq "meta l4proto ipv6-icmp accept" <<<"$out" || die "ICMPv6 rule missing"
        grep -Fq "tcp dport 2222 accept" <<<"$out" || die "SSH port rule missing"
        [ "$(grep -c "tcp dport 2222 accept" <<<"$out")" = 1 ] || die "SSH port must be opened once"
        grep -Fq "masquerade" <<<"$out" && die "NAT must not be rendered without forwarding"
        grep -Fq "chain forward" <<<"$out" && die "forward chain must not be rendered without forwarding"
        grep -Fq "tp proxy" <<<"$out" && die "TPROXY rules must not be rendered by default"

        ALLOW_TCP=(443 8443 2222); ALLOW_UDP=(51820 8443); ALLOW_ESP=true; FORWARD=true
        out="$(render_nftables_conf)"
        for port in 443 8443; do
            grep -Fq "tcp dport $port accept" <<<"$out" || die "TCP port $port missing"
        done
        [ "$(grep -c "tcp dport 2222 accept" <<<"$out")" = 1 ] || die "SSH port duplicate must not be rendered"
        for port in 51820 8443; do
            grep -Fq "udp dport $port accept" <<<"$out" || die "UDP port $port missing"
        done
        grep -Fq "meta l4proto esp accept" <<<"$out" || die "ESP rule missing"
        grep -Fq "chain forward" <<<"$out" || die "forward chain missing"
        grep -Fq "type filter hook forward priority filter; policy accept;" <<<"$out" || die "forward must not break app NAT"
        grep -Fq "iifname { \"wg*\", \"tun*\", \"tap*\", \"docker0\", \"br-*\" } oifname != \"lo\" masquerade" <<<"$out" || \
            die "tunnel masquerade missing"
        ! grep -Fq "ufw" <<<"$out" || die "UFW must not appear in nftables rules"
        ! grep -Fq "iptables" <<<"$out" || die "iptables-legacy must not appear in nftables rules"

        ALLOW_TCP=(); ALLOW_UDP=(); ALLOW_ESP=false; FORWARD=false
        parse_args --user ops --profile wireguard
        out="$(render_nftables_conf)"
        grep -Fq "udp dport 51820 accept" <<<"$out" || die "wireguard profile must open UDP 51820"
        grep -Fq "masquerade" <<<"$out" || die "wireguard profile must enable NAT"

        reset_args_for_profile() {
            SSH_PORT=22; ALLOW_TCP=(); ALLOW_UDP=(); ALLOW_ESP=false; FORWARD=false; PROFILES=()
        }
        reset_args_for_profile
        parse_args --user ops --profile xray
        out="$(render_nftables_conf)"
        grep -Fq "tcp dport 443 accept" <<<"$out" || die "xray profile must open TCP 443"
        grep -Fq "masquerade" <<<"$out" && die "xray profile must not enable TPROXY or NAT by default"
        reset_args_for_profile
        parse_args --user ops --profile ipsec
        out="$(render_nftables_conf)"
        grep -Fq "udp dport 500 accept" <<<"$out" && grep -Fq "udp dport 4500 accept" <<<"$out" || die "ipsec ports missing"
        grep -Fq "meta l4proto esp accept" <<<"$out" || die "ipsec ESP missing"
    '
}

test_configure_firewall_check_backup_and_rollback() {
    run_case '
        NFTABLES_CONF="$T/etc/nftables.conf"
        mkdir -p "$(dirname "$NFTABLES_CONF")"
        printf "old rules\n" > "$NFTABLES_CONF"
        SSH_PORT=2222; ALLOW_TCP=(443); ALLOW_UDP=(51820); ALLOW_ESP=false; FORWARD=false
        common_systemd_running() { return 1; }
        nft() {
            printf "%s\n" "$*" >> "$T/nft.log"
            case "$1 $2" in
                "-c -f")
                    [ ! -e "$T/check_fail" ] || { echo "Error: syntax error"; return 1; }
                    return 0
                    ;;
            esac
            if [ "$1" = -f ]; then
                [ ! -e "$T/apply_fail" ] && return 0
                if [ -e "$T/restore_ok" ] && grep -Fq "old rules" "$NFTABLES_CONF"; then
                    return 0
                fi
                echo "Error: could not apply rules" >&2
                return 1
            fi
        }

        : > "$T/nft.log"
        run_status configure_firewall
        assert_rc 0 "configure_firewall"
        grep -Fq "tcp dport 2222 accept" "$NFTABLES_CONF" || die "written nftables.conf lacks SSH"
        grep -Fq "udp dport 51820 accept" "$NFTABLES_CONF" || die "written nftables.conf lacks allowed UDP"
        [ "$(grep -c "^-c -f " "$T/nft.log")" = 1 ] || die "nft -c -f must check the candidate once: $(cat "$T/nft.log")"
        grep -Eq "^-f $NFTABLES_CONF$" "$T/nft.log" || die "nft -f must apply the written config"
        assert_out "nftables rules applied" "success message"
        assert_out "systemd is not available" "systemd absence warning"
        assert_out "active until reboot" "systemd absence warning must mention reboot"
        assert_out "nft -f" "systemd absence warning must give the manual command"
        [ -z "$(find "$(dirname "$NFTABLES_CONF")" -name ".nftables-check.*" -print -quit)" ] || die "check temp file must be removed"

        # Failed check: the existing /etc/nftables.conf is not touched, no apply.
        printf "old rules\n" > "$NFTABLES_CONF"
        : > "$T/nft.log"
        : > "$T/check_fail"
        run_status configure_firewall
        assert_failed "nft -c failure must stop the step"
        assert_out "nftables configuration check failed" "check failure message"
        assert_out "Error: syntax error" "nft check output must be visible"
        [ "$(cat "$NFTABLES_CONF")" = "old rules" ] || die "failed check must leave the old config"
        ! grep -Eq "^-f " "$T/nft.log" || die "failed check must not call nft -f"

        # Failed apply: old file is restored and applied again.
        rm -f "$T/check_fail"
        : > "$T/nft.log"
        : > "$T/apply_fail"
        : > "$T/restore_ok"
        run_status configure_firewall
        assert_failed "nft -f failure must stop the step"
        assert_out "Failed to apply the nftables configuration" "apply failure message"
        [ "$(cat "$NFTABLES_CONF")" = "old rules" ] || die "failed apply must restore the old config"
        grep -Fq "Restored the previous nftables configuration" "$T/out" || die "restore must be reported"
        [ "$(grep -c "^-f $NFTABLES_CONF$" "$T/nft.log")" = 2 ] || die "old config must be re-applied after rollback: $(cat "$T/nft.log")"
        ! grep -Fq "delete table inet vps_universal" "$T/nft.log" || die "failed nft -f must not delete a table: $(cat "$T/nft.log")"
    '
}

test_configure_firewall_manages_nftables_service() {
    run_case '
        NFTABLES_CONF="$T/etc/nftables.conf"
        mkdir -p "$(dirname "$NFTABLES_CONF")"
        printf "old rules\n" > "$NFTABLES_CONF"
        SSH_PORT=22; ALLOW_TCP=(); ALLOW_UDP=(); ALLOW_ESP=false; FORWARD=false; PROFILES=(); INSTALL_DOCKER=false
        common_systemd_running() { return 0; }
        nft() {
            printf "%s\n" "$*" >> "$T/nft.log"
            case "$1 $2" in
                "-c -f") return 0 ;;
                "-f "*)
                    if [ -e "$T/apply_fail" ]; then
                        echo "apply failed" >&2
                        return 1
                    fi
                    return 0
                    ;;
            esac
            [ "$1" = delete ] && return 0
            return 0
        }
        systemctl() {
            event "systemctl $*"
            case "$*" in
                "enable nftables.service")
                    [ ! -e "$T/enable_fail" ] || { echo "enable failed" >&2; return 1; }
                    : > "$T/enabled"
                    ;;
                "disable nftables.service")
                    [ ! -e "$T/disable_fail" ] || return 1
                    rm -f "$T/enabled"
                    ;;
                "start nftables.service")
                    [ ! -e "$T/start_fail" ] || { echo "start failed" >&2; return 1; }
                    [ -e "$T/enabled" ] || return 1
                    [ -e "$T/inactive_after_start" ] || : > "$T/active"
                    ;;
                "is-enabled --quiet nftables.service")
                    [ ! -e "$T/is_enabled_fail" ] || return 1
                    [ -e "$T/enabled" ]
                    ;;
                "is-active --quiet nftables.service") [ -e "$T/active" ] ;;
                *) return 1 ;;
            esac
        }
        reset_service_case() {
            rm -f "$T/enabled" "$T/active" "$T/enable_fail" "$T/start_fail" "$T/is_enabled_fail" \
                "$T/inactive_after_start" "$T/apply_fail"
            : > "$T/nft.log"
            : > "$EVENTS"
            if [ "${1:-present}" = present ]; then
                printf "old rules\n" > "$NFTABLES_CONF"
            else
                rm -f "$NFTABLES_CONF"
            fi
        }
        assert_old_rules_restored() {
            local delete_line old_line
            [ "$(cat "$NFTABLES_CONF")" = "old rules" ] || die "$1 must restore the previous config"
            [ "$(grep -c "^-f $NFTABLES_CONF$" "$T/nft.log")" = 2 ] || die "$1 must re-apply the old config: $(cat "$T/nft.log")"
            delete_line="$(grep -n "^delete table inet vps_universal$" "$T/nft.log" | head -n 1 | cut -d: -f1 || true)"
            old_line="$(grep -n "^-f $NFTABLES_CONF$" "$T/nft.log" | tail -n 1 | cut -d: -f1 || true)"
            [ -n "$delete_line" ] && [ -n "$old_line" ] && [ "$delete_line" -lt "$old_line" ] || \
                die "$1 must delete table inet vps_universal before re-applying the old config: $(cat "$T/nft.log")"
        }

        # Fresh host: the service is enabled, started and verified.
        reset_service_case present
        run_status configure_firewall
        assert_rc 0 "configure_firewall with systemd"
        [ -e "$T/enabled" ] || die "nftables.service must be enabled"
        [ -e "$T/active" ] || die "nftables.service must be started"
        assert_out "nftables rules applied" "success message"
        [ "$(cat "$NFTABLES_CONF")" != "old rules" ] || die "new rules must be written"
        assert_event "systemctl enable nftables.service"
        assert_event "systemctl start nftables.service"
        assert_event "systemctl is-enabled --quiet nftables.service"
        assert_event "systemctl is-active --quiet nftables.service"

        # A repeated run manages the service again and keeps it enabled and active.
        : > "$EVENTS"
        run_status configure_firewall
        assert_rc 0 "repeated configure_firewall with systemd"
        [ -e "$T/enabled" ] && [ -e "$T/active" ] || die "repeated run must keep nftables.service enabled and active"
        assert_event "systemctl enable nftables.service"
        assert_event "systemctl start nftables.service"
        assert_event "systemctl is-active --quiet nftables.service"

        # Enable failure restores the previous config and rules without changing boot state.
        reset_service_case present
        : > "$T/enable_fail"
        run_status configure_firewall
        assert_failed "enable failure must fail the firewall step"
        assert_out "Could not enable nftables.service" "enable failure message"
        assert_no_out "nftables rules applied" "enable failure must not report firewall success"
        assert_old_rules_restored "enable failure"
        [ ! -e "$T/enabled" ] || die "enable failure must leave the unit disabled"
        assert_no_event "systemctl disable nftables.service"

        # Start failure on a previously disabled host disables the unit again.
        reset_service_case present
        : > "$T/start_fail"
        run_status configure_firewall
        assert_failed "start failure must fail the firewall step"
        assert_out "Could not start nftables.service" "start failure message"
        assert_no_out "nftables rules applied" "start failure must not report firewall success"
        assert_old_rules_restored "start failure"
        [ ! -e "$T/enabled" ] || die "start failure must restore the disabled state"
        assert_event "systemctl disable nftables.service"
        assert_no_event "systemctl disable --now nftables.service"

        # Start failure on a previously enabled host keeps the unit enabled.
        reset_service_case present
        : > "$T/enabled"
        : > "$T/start_fail"
        run_status configure_firewall
        assert_failed "start failure on an enabled host must fail the firewall step"
        assert_out "Could not start nftables.service" "start failure message on enabled host"
        assert_old_rules_restored "start failure on an enabled host"
        [ -e "$T/enabled" ] || die "rollback must keep a previously enabled unit enabled"
        assert_no_event "systemctl disable nftables.service"

        # A start that leaves the unit inactive fails and restores the disabled state.
        reset_service_case present
        : > "$T/inactive_after_start"
        run_status configure_firewall
        assert_failed "inactive nftables.service must fail the firewall step"
        assert_out "nftables.service is not active after start" "inactive service message"
        assert_no_out "nftables rules applied" "inactive service must not report firewall success"
        assert_old_rules_restored "inactive service"
        [ ! -e "$T/enabled" ] || die "inactive service must restore the disabled state"
        assert_event "systemctl disable nftables.service"

        # A unit that is not enabled after enabling fails the check.
        reset_service_case present
        : > "$T/is_enabled_fail"
        run_status configure_firewall
        assert_failed "disabled unit after enable must fail the firewall step"
        assert_out "nftables.service is not enabled after enabling it" "is-enabled failure message"
        assert_no_out "nftables rules applied" "is-enabled failure must not report firewall success"
        assert_old_rules_restored "is-enabled failure"
        [ ! -e "$T/enabled" ] || die "is-enabled failure must restore the disabled state"
        assert_event "systemctl disable nftables.service"

        # Without a previous config, a service failure removes the new file and the applied table.
        reset_service_case absent
        : > "$T/start_fail"
        run_status configure_firewall
        assert_failed "service failure without a previous config must fail the firewall step"
        assert_out "Could not start nftables.service" "start failure message without a previous config"
        assert_no_out "nftables rules applied" "service failure without a previous config must not report firewall success"
        [ ! -e "$NFTABLES_CONF" ] || die "service failure without a previous config must remove the new file"
        grep -Fq "delete table inet vps_universal" "$T/nft.log" || die "service failure without a previous config must remove the applied table: $(cat "$T/nft.log")"
        [ ! -e "$T/enabled" ] || die "service failure without a previous config must restore the disabled state"

        # nft -f failure without a previous config leaves no table deletion and no service calls.
        reset_service_case absent
        : > "$T/apply_fail"
        run_status configure_firewall
        assert_failed "apply failure without a previous config must fail the firewall step"
        assert_out "Failed to apply the nftables configuration" "apply failure message without a previous config"
        [ ! -e "$NFTABLES_CONF" ] || die "apply failure without a previous config must remove the new file"
        ! grep -Fq "delete table inet vps_universal" "$T/nft.log" || die "failed nft -f must not delete the table: $(cat "$T/nft.log")"
        assert_no_event_matches "^systemctl"
    '
}

# --- SSH hardening ---------------------------------------------------------

SSH_CASE_SETUP='
    TARGET_USER=ops
    SSH_PORT=2222
    SSH_HARDENING_DROPIN="$T/sshd_config.d/00-vps-universal-hardening.conf"
    SSH_LEGACY_HARDENING_DROPINS=(
        "$T/sshd_config.d/00-amnezia-host-hardening.conf"
        "$T/sshd_config.d/99-amnezia-host-hardening.conf"
    )

    sshd_effective() {
        local file key value port_set=""
        local -A seen=()
        for file in "$T"/sshd_config.d/*.conf; do
            [ -f "$file" ] || continue
            while read -r key value; do
                case "$key" in "" | "#"*) continue ;; esac
                key="${key,,}"
                case "$key" in
                    port) port_set=1 ;;
                    allowusers) ;;
                    *) [ -z "${seen[$key]:-}" ] || continue; seen[$key]=1 ;;
                esac
                printf "%s %s\n" "$key" "$value"
            done < "$file"
        done
        [ -n "$port_set" ] || printf "port %s\n" "${CURRENT_SSH_PORT:-22}"
    }
    sshd() {
        event "sshd $*"
        if [ "${1:-}" = -T ]; then
            [ ! -e "$T/sshd_dump_fails" ] || return 255
            sshd_effective
            return 0
        fi
        if [ -e "$T/sshd_test_fails" ]; then
            echo "sshd: invalid configuration" >&2
            return 1
        fi
        return 0
    }
    common_systemd_running() { [ ! -e "$T/no_systemd" ]; }
    systemctl() {
        event "systemctl $*"
        if [ -e "$T/units_fail_on_new_port" ] && grep -q "^Port 2222" "$SSH_HARDENING_DROPIN" 2>/dev/null; then
            printf "Job for %s failed: address already in use\n" "$2" >&2
            return 1
        fi
        case "$2" in
            ssh.service)
                if [ -e "$T/ssh_unit_fails" ]; then printf "Unit ssh.service not found\n" >&2; return 1; fi ;;
            sshd.service)
                if [ -e "$T/sshd_unit_fails" ]; then printf "Unit sshd.service not found\n" >&2; return 1; fi ;;
        esac
    }
    ss() {
        if [ -e "$T/ss_listener_fails" ]; then
            printf "LISTEN 0 128 0.0.0.0:%s 0.0.0.0:*\n" "${CURRENT_SSH_PORT:-22}"
        else
            printf "LISTEN 0 128 0.0.0.0:%s 0.0.0.0:*\n" "${SSH_PORT:-2222}"
        fi
    }
    reset_ssh_case() {
        rm -rf "$T/sshd_config.d" "$T"/sshd_test_fails "$T"/sshd_dump_fails "$T"/no_systemd \
            "$T"/ssh_unit_fails "$T"/sshd_unit_fails "$T"/units_fail_on_new_port "$T"/ss_listener_fails
        mkdir -p "$T/sshd_config.d"
        CURRENT_SSH_PORT=22
        : > "$EVENTS"
    }
    write_previous_dropin() {
        mkdir -p "$(dirname "$SSH_HARDENING_DROPIN")"
        printf "%s\n" "# previous valid drop-in" > "$SSH_HARDENING_DROPIN"
    }
'

test_ssh_hardening_content_and_restart() {
    run_case "$SSH_CASE_SETUP"'
        reset_ssh_case
        run_status configure_ssh_hardening
        assert_rc 0 "SSH hardening"
        for line in "# Universal VPN host SSH baseline" "PermitRootLogin no" "PasswordAuthentication no" \
            "PubkeyAuthentication yes" "PermitEmptyPasswords no" "KbdInteractiveAuthentication no" \
            "AllowUsers ops" "Port 2222"; do
            grep -Fxq "$line" "$SSH_HARDENING_DROPIN" || die "drop-in lacks: $line"
        done
        [ "$(grep -c "^AllowUsers" "$SSH_HARDENING_DROPIN")" = 1 ] || die "exactly one AllowUsers expected"
        assert_event "sshd -t"
        assert_event "sshd -T"
        assert_event "systemctl restart ssh.service"
        assert_before "sshd -t" "sshd -T"
        assert_before "sshd -T" "systemctl restart ssh.service"
        assert_no_event "systemctl restart sshd.service"
        assert_out "SSH hardening drop-in applied" "success message"

        # A later drop-in does not override ours.
        reset_ssh_case
        printf "PasswordAuthentication yes\n" > "$T/sshd_config.d/50-cloud-init.conf"
        run_status configure_ssh_hardening
        assert_rc 0 "a later drop-in must not override the hardening"
        assert_event "systemctl restart ssh.service"

        # ssh.service fails, sshd.service works: still success.
        reset_ssh_case
        : > "$T/ssh_unit_fails"
        run_status configure_ssh_hardening
        assert_rc 0 "fallback to sshd.service"
        assert_event "systemctl restart ssh.service"
        assert_event "systemctl restart sshd.service"

        # Without systemd, same port: drop-in written, manual restart warned.
        reset_ssh_case
        : > "$T/no_systemd"
        CURRENT_SSH_PORT=2222
        run_status configure_ssh_hardening
        assert_rc 0 "unchanged port without systemd"
        assert_no_event_matches "^systemctl"
        grep -Fxq "Port 2222" "$SSH_HARDENING_DROPIN" || die "drop-in must be written"
        assert_out "restart the SSH service manually" "no systemd hint"

        # Without systemd, port change: refused before touching the old drop-in.
        reset_ssh_case
        : > "$T/no_systemd"
        CURRENT_SSH_PORT=22
        write_previous_dropin
        run_status configure_ssh_hardening
        assert_failed "port change without systemd must stop the script"
        assert_out "cannot be restarted" "no systemd error"
        [ "$(cat "$SSH_HARDENING_DROPIN")" = "# previous valid drop-in" ] || die "drop-in must stay untouched"
    '
}

test_ssh_hardening_failures_rollback_restart() {
    run_case "$SSH_CASE_SETUP"'
        # sshd -t fails: previous drop-in restored, no restart.
        reset_ssh_case
        write_previous_dropin
        : > "$T/sshd_test_fails"
        run_status configure_ssh_hardening
        assert_failed "invalid SSH configuration must stop the step"
        assert_out "SSH configuration test failed" "sshd -t failure message"
        [ "$(cat "$SSH_HARDENING_DROPIN")" = "# previous valid drop-in" ] || die "previous drop-in must be restored"
        assert_no_event_matches "^systemctl"

        # sshd -t fails with no previous drop-in: our file is removed.
        reset_ssh_case
        : > "$T/sshd_test_fails"
        run_status configure_ssh_hardening
        assert_failed "invalid SSH configuration without previous drop-in must fail"
        [ ! -e "$SSH_HARDENING_DROPIN" ] || die "rejected drop-in must be removed"

        # An earlier-sorting drop-in overrides the values: reject and revert.
        reset_ssh_case
        write_previous_dropin
        printf "PasswordAuthentication yes\n" > "$T/sshd_config.d/00-aaa.conf"
        run_status configure_ssh_hardening
        assert_failed "an overridden hardening value must stop the step"
        assert_out "passwordauthentication: expected no, effective yes" "overridden value must be named"
        [ "$(cat "$SSH_HARDENING_DROPIN")" = "# previous valid drop-in" ] || die "previous drop-in must be restored"
        assert_no_event_matches "^systemctl"

        # sshd -T fails: the values cannot be confirmed.
        reset_ssh_case
        write_previous_dropin
        : > "$T/sshd_dump_fails"
        run_status configure_ssh_hardening
        assert_failed "a failed sshd -T must stop the step"
        assert_out "sshd -T failed" "failed read-back named"
        [ "$(cat "$SSH_HARDENING_DROPIN")" = "# previous valid drop-in" ] || die "previous drop-in must be restored"
        assert_no_event_matches "^systemctl"

        # Restart failure: previous drop-in restored and SSH restarted again.
        reset_ssh_case
        write_previous_dropin
        : > "$T/units_fail_on_new_port"
        run_status configure_ssh_hardening
        assert_failed "failed restart must stop the script"
        [ "$(cat "$SSH_HARDENING_DROPIN")" = "# previous valid drop-in" ] || die "previous drop-in must be restored"
        [ "$(grep -Fxc "systemctl restart ssh.service" "$EVENTS")" = 2 ] || die "SSH must be restarted again after rollback: $(event_log)"
        assert_out "address already in use" "restart error must be visible"
        assert_out "$SSH_HARDENING_DROPIN" "message must name the drop-in path"
        assert_out "running again" "successful rollback must be reported"

        # Restart succeeds but no listener appeared on the new port: revert and restart again.
        reset_ssh_case
        write_previous_dropin
        : > "$T/ss_listener_fails"
        run_status configure_ssh_hardening
        assert_failed "missing SSH listener must stop the script"
        assert_out "not listening on port 2222" "listener failure must be reported"
        [ "$(cat "$SSH_HARDENING_DROPIN")" = "# previous valid drop-in" ] || die "previous drop-in must be restored when no listener appears"
        [ "$(grep -Fxc "systemctl restart ssh.service" "$EVENTS")" = 2 ] || die "SSH must be restarted after reverting a missing listener: $(event_log)"

        # Both units fail on the rollback: path and console hint are shown.
        reset_ssh_case
        write_previous_dropin
        : > "$T/ssh_unit_fails"
        : > "$T/sshd_unit_fails"
        run_status configure_ssh_hardening
        assert_failed "unrecoverable restart failure"
        assert_out "Failed to restart the SSH service" "restart failure message"
        assert_out "Unit ssh.service not found" "first attempt output"
        assert_out "Unit sshd.service not found" "second attempt output"
        assert_out "still does not start" "unrecoverable failure message"
        assert_out "$SSH_HARDENING_DROPIN" "message must name the drop-in path"
    '
}

test_ssh_hardening_firewall_rollback() {
    run_case "$SSH_CASE_SETUP"'
        reset_ssh_case
        write_previous_dropin
        configure_ssh_hardening > "$T/out" 2>&1 || die "initial SSH hardening failed: $(cat "$T/out")"
        [ "$SSH_ROLLBACK_ACTIVE" = true ] || die "SSH rollback state must stay active until firewall succeeds"
        [ -n "$SSH_ROLLBACK_BACKUP" ] && [ -f "$SSH_ROLLBACK_BACKUP" ] || die "SSH backup must stay until firewall succeeds"
        rollback_ssh_hardening_after_firewall_failure > "$T/out" 2>&1 || die "SSH rollback after firewall failure: $(cat "$T/out")"
        [ "$(cat "$SSH_HARDENING_DROPIN")" = "# previous valid drop-in" ] || die "previous SSH drop-in must be restored"
        [ "$(grep -Fxc "systemctl restart ssh.service" "$EVENTS")" = 2 ] || die "SSH must be restarted after rollback: $(event_log)"
        assert_out "Firewall configuration failed after SSH restart" "firewall rollback message"
        assert_out "Previous SSH drop-in restored" "restored SSH message"
        [ "$SSH_ROLLBACK_ACTIVE" = false ] || die "SSH rollback state must be cleared"

        reset_ssh_case
        write_previous_dropin
        configure_ssh_hardening > "$T/out" 2>&1 || die "second SSH hardening failed: $(cat "$T/out")"
        backup="$SSH_ROLLBACK_BACKUP"
        commit_ssh_hardening_rollback
        [ "$SSH_ROLLBACK_ACTIVE" = false ] || die "commit must clear SSH rollback state"
        [ ! -e "$backup" ] || die "commit must remove the SSH backup"
        grep -Fq "PermitRootLogin no" "$SSH_HARDENING_DROPIN" || die "commit must keep the new drop-in"
    '
}

test_ssh_hardening_removes_legacy_amnezia_dropins() {
    run_case "$SSH_CASE_SETUP"'
        reset_ssh_case
        printf "# Minimal Amnezia host SSH baseline\nAllowUsers old\n" > "$T/sshd_config.d/00-amnezia-host-hardening.conf"
        printf "# Minimal Amnezia host SSH baseline\nAllowUsers old\n" > "$T/sshd_config.d/99-amnezia-host-hardening.conf"
        run_status configure_ssh_hardening
        assert_rc 0 "hardening over earlier Amnezia drop-ins"
        [ ! -e "$T/sshd_config.d/00-amnezia-host-hardening.conf" ] || die "old 00-amnezia drop-in must be removed"
        [ ! -e "$T/sshd_config.d/99-amnezia-host-hardening.conf" ] || die "old 99-amnezia drop-in must be removed"
        assert_out "Removed the drop-in of an earlier version" "removal must be reported"
        [ "$(sshd_effective | grep "^allowusers")" = "allowusers ops" ] || die "only the new AllowUsers may stay"

        # A failed validation restores the removed legacy file.
        reset_ssh_case
        printf "# Minimal Amnezia host SSH baseline\nAllowUsers old\n" > "$T/sshd_config.d/99-amnezia-host-hardening.conf"
        : > "$T/sshd_test_fails"
        run_status configure_ssh_hardening
        assert_failed "failed validation with legacy drop-in must stop the step"
        [ "$(cat "$T/sshd_config.d/99-amnezia-host-hardening.conf")" = "$(printf "# Minimal Amnezia host SSH baseline\nAllowUsers old")" ] || \
            die "legacy drop-in must be restored"
        [ ! -e "$SSH_HARDENING_DROPIN" ] || die "new drop-in must be removed"

        # An operator file with the old name stays untouched.
        reset_ssh_case
        printf "# operator settings\nAllowUsers backup\n" > "$T/sshd_config.d/99-amnezia-host-hardening.conf"
        run_status configure_ssh_hardening
        assert_rc 0 "hardening next to an operator file"
        grep -Fxq "AllowUsers backup" "$T/sshd_config.d/99-amnezia-host-hardening.conf" || die "operator file must stay"

        # A failed legacy restore keeps the temporary copy and names it.
        reset_ssh_case
        printf "# Minimal Amnezia host SSH baseline\nAllowUsers old\n" > "$T/sshd_config.d/99-amnezia-host-hardening.conf"
        : > "$T/sshd_test_fails"
        cp() { [ "${3:-}" != "$T/sshd_config.d/99-amnezia-host-hardening.conf" ] || return 1; command cp "$@"; }
        run_status configure_ssh_hardening
        unset -f cp
        assert_failed "failed legacy restore must stop the step"
        kept="$(sed -n "s/.*its previous content is in \\(.*\\)$/\\1/p" "$T/out" | head -n 1)"
        [ -n "$kept" ] && [ "$(cat "$kept")" = "$(printf "# Minimal Amnezia host SSH baseline\nAllowUsers old")" ] || \
            die "legacy backup must stay and be named: $(cat "$T/out")"
        rm -f "$kept"
    '
}

test_product_paths_default_to_system_locations() {
    run_case '
        [ "$SSH_HARDENING_DROPIN" = "/etc/ssh/sshd_config.d/00-vps-universal-hardening.conf" ] || die "SSH drop-in path changed"
        [ "$SSHD_CONFIG_DIR" = "/etc/ssh" ] || die "sshd_config Include base changed"
        [ "$SSHD_CONFIG_FILE" = "/etc/ssh/sshd_config" ] || die "sshd_config path changed"
        [ "${SSH_LEGACY_HARDENING_DROPINS[0]}" = "/etc/ssh/sshd_config.d/00-amnezia-host-hardening.conf" ] || die "legacy 00 drop-in path changed"
        [ "${SSH_LEGACY_HARDENING_DROPINS[1]}" = "/etc/ssh/sshd_config.d/99-amnezia-host-hardening.conf" ] || die "legacy 99 drop-in path changed"
        [ "$ADDUSER_BIN" = "/usr/sbin/adduser" ] || die "adduser path changed"
        [ "$SYSCTL_CONF_FILE" = "/etc/sysctl.d/99-vps-universal.conf" ] || die "sysctl path changed"
        [ "$MODULES_LOAD_FILE" = "/etc/modules-load.d/99-vps-universal.conf" ] || die "modules-load path changed"
        [ "$SWAPFILE_PATH" = "/swapfile" ] || die "swapfile path changed"
        [ "$MEMINFO_FILE" = "/proc/meminfo" ] || die "meminfo path changed"
        [ "$FSTAB_FILE" = "/etc/fstab" ] || die "fstab path changed"
        [ "$FAIL2BAN_JAIL_FILE" = "/etc/fail2ban/jail.local" ] || die "fail2ban jail path changed"
        [ "$NFTABLES_CONF" = "/etc/nftables.conf" ] || die "nftables config path changed"
        [ "$UNATTENDED_UPGRADES_CONF" = "/etc/apt/apt.conf.d/50unattended-upgrades" ] || die "unattended-upgrades path changed"
        [ "$AUTO_UPGRADES_CONF" = "/etc/apt/apt.conf.d/20auto-upgrades" ] || die "auto-upgrades path changed"
        [ "$JOURNALD_CONF" = "/etc/systemd/journald.conf.d/00-journal-size.conf" ] || die "journald path changed"
        [ "$DOCKER_SOURCES_FILE" = "/etc/apt/sources.list.d/docker.sources" ] || die "Docker source path changed"
        [ "$DOCKER_KEYRING" = "/etc/apt/keyrings/docker.gpg" ] || die "Docker keyring path changed"
        [ "$BACKPORTS_SOURCES_FILE" = "/etc/apt/sources.list.d/debian-backports.sources" ] || die "Backports source path changed"
        [ -z "$TARGET_USER" ] || die "TARGET_USER must have no personal default"
    '
}

# --- main wiring, hygiene and docs ----------------------------------------

test_configure_terminal_opt_in() {
    run_case '
        TARGET_USER=ops
        mkdir -p "$T/root_home" "$T/ops_home"
        common_user_home() {
            case "$1" in
                root) printf "%s\n" "$T/root_home" ;;
                ops) printf "%s\n" "$T/ops_home" ;;
                *) return 1 ;;
            esac
        }
        common_safe_install() { event "install $*"; }
        common_install_starship() { event starship; }
        common_install_nerd_font() { event font; }
        common_install_terminal_tools() { event tools; }
        common_setup_fish() { event "fish $1 $3"; }
        common_setup_bashrc() { event "bash $1 $3"; }

        INSTALL_TERMINAL=false
        run_status configure_terminal
        assert_rc 0 "disabled terminal profile"
        assert_out "Skipping terminal profile" "terminal profile must be opt-in"
        assert_no_event_matches "^fish "
        assert_no_event starship

        : > "$EVENTS"
        INSTALL_TERMINAL=true
        run_status configure_terminal
        assert_rc 0 "enabled terminal profile"
        assert_event_matches "^fish root vps$"
        assert_event_matches "^fish ops vps$"
        assert_event_matches "^bash root vps$"
        assert_event_matches "^bash ops vps$"
        assert_event starship
        assert_event font
        assert_event tools
        assert_event_matches "^install .*fish .*fontconfig .*fonts-jetbrains-mono"
    '
}

test_main_step_order_and_options() {
    run_case '
        reset_steps() {
            : > "$EVENTS"
            for step in require_supported_debian_release validate_target_user preflight_system_checks \
                confirm_execution warn_if_login_user_not_target_user install_base_packages configure_locales \
                install_backports_kernel create_target_user_if_needed ensure_target_user_privileges \
                configure_time_sync configure_terminal configure_unattended_upgrades configure_swap install_docker_ce \
                configure_sysctl configure_fail2ban configure_journald_limit validate_firewall_candidate \
                configure_ssh_hardening configure_firewall report_docker_published_ports print_summary; do
                eval "$step() { event $step; }"
            done
            TARGET_USER=ops
            INSTALL_DOCKER=false
            INSTALL_JOURNALD_LIMIT=false
            INSTALL_TERMINAL=false
            SWAP_SIZE_GB=0
            FORWARD=false
            SKIP_SWAP=false
            ALLOW_TCP=(); ALLOW_UDP=(); ALLOW_ESP=false; PROFILES=()
        }

        reset_steps
        run_status optimize_run_steps
        assert_rc 0 "optimize_run_steps"
        assert_before confirm_execution warn_if_login_user_not_target_user
        assert_before warn_if_login_user_not_target_user install_base_packages
        assert_before create_target_user_if_needed configure_ssh_hardening
        assert_before validate_firewall_candidate configure_ssh_hardening
        assert_before configure_ssh_hardening configure_firewall
        assert_before configure_firewall print_summary
        assert_event install_base_packages
        assert_event configure_unattended_upgrades
        assert_event configure_locales
        assert_event configure_terminal
        assert_event configure_fail2ban
        assert_no_event install_docker_ce
        assert_no_event configure_journald_limit
        assert_no_event report_docker_published_ports
        assert_out "Skipping Docker CE installation" "Docker skip message"

        reset_steps
        INSTALL_DOCKER=true
        INSTALL_JOURNALD_LIMIT=true
        run_status optimize_run_steps
        assert_rc 0 "optimize_run_steps with Docker and journald"
        assert_event install_docker_ce
        assert_event configure_journald_limit
        assert_event report_docker_published_ports
        assert_before configure_fail2ban configure_journald_limit
        assert_before configure_journald_limit configure_ssh_hardening
        assert_before configure_time_sync configure_terminal
        assert_before configure_terminal configure_unattended_upgrades
    '
    run_case '
        unset SUDO_USER || true
        TARGET_USER=""
        run_status optimize_run_steps
        assert_failed "missing target user must fail before steps"
        assert_out "--user" "missing target user message"
    '
    run_case '
        for step in require_supported_debian_release validate_target_user preflight_system_checks \
            confirm_execution warn_if_login_user_not_target_user install_base_packages configure_locales \
            install_backports_kernel create_target_user_if_needed ensure_target_user_privileges \
            configure_time_sync configure_terminal configure_unattended_upgrades configure_swap install_docker_ce \
            configure_sysctl configure_fail2ban configure_journald_limit validate_firewall_candidate \
            configure_ssh_hardening report_docker_published_ports print_summary commit_ssh_hardening_rollback; do
            eval "$step() { event $step; }"
        done
        configure_firewall() { event configure_firewall; return 1; }
        rollback_ssh_hardening_after_firewall_failure() { event rollback_ssh_hardening; return 0; }
        SSH_PORT=22
        TARGET_USER=ops
        INSTALL_DOCKER=false
        INSTALL_JOURNALD_LIMIT=false
        SKIP_SWAP=false
        FORWARD=false
        ALLOW_TCP=(); ALLOW_UDP=(); ALLOW_ESP=false; PROFILES=()
        run_status optimize_run_steps
        assert_failed "firewall failure must stop the run"
        assert_event configure_firewall
        assert_event rollback_ssh_hardening
        assert_no_event commit_ssh_hardening_rollback
        assert_no_event print_summary
    '
}

test_non_root_guard_and_script_shape() {
    run_case '
        optimize_run_steps() { event "unexpected optimize_run_steps"; return 99; }
        run_status optimize_main --user ops --yes
        assert_rc 1 "non-root optimize_main must exit 1"
        assert_out "This script must be run as root (use sudo)" "root guard message"
        [ ! -s "$EVENTS" ] || die "non-root optimize_main must not call steps: $(event_log)"
        tail -n 1 "$SCRIPT_ROOT/optimize_vps_universal.sh" | grep -qxF "optimize_main \"\$@\"" || die "script must end with optimize_main call"
        grep -Fxq "set -Eeuo pipefail" "$SCRIPT_ROOT/optimize_vps_universal.sh" || die "script must use set -Eeuo pipefail"
        grep -Fq "LOG_FILE=\"/var/log/vps_universal_optimization.log\"" "$SCRIPT_ROOT/optimize_vps_universal.sh" || die "log path changed"
    '
}

test_root_main_calls_only_the_steps_stub() {
    if ! command -v unshare >/dev/null 2>&1 || ! unshare -r true 2>/dev/null; then
        [ -z "${CI:-}" ] || fail "unprivileged user namespaces are required for the root-guard test in CI"
        printf 'SKIP: unprivileged user namespaces are unavailable, root guard path not simulated\n' >&2
        return 0
    fi
    run_root_case '
        optimize_run_steps() { event "optimize_run_steps"; return 99; }
        run_status optimize_main --user ops --yes
        assert_rc 99 "root optimize_main must call only the stubbed steps"
        assert_event "optimize_run_steps"
        [ "$(wc -l < "$EVENTS")" = 1 ] || die "root optimize_main must not run real steps: $(event_log)"
        assert_no_event_matches "^(safe_install|apt-get|systemctl|configure_)"
    '
}

test_script_stays_minimal() {
    local script="$ROOT_DIR/optimize_vps_universal.sh" pattern
    for pattern in 'linux-xanmod' 'irqbalance' 'tmpfs' 'udev' 'governor' \
        '/etc/docker/daemon.json' 'docker\.service\.d/override\.conf' 'iptables-legacy' 'ufw ' \
        'update-alternatives' 'overcommit_memory' 'kernel\.pid_max' 'vm\.min_free_kbytes'; do
        if grep -Eq -- "$pattern" "$script"; then
            fail "optimize_vps_universal.sh must stay minimal and avoid: $pattern"
        fi
    done
    grep -Fq 'INSTALL_TERMINAL=false' "$script" || fail "terminal profile must be opt-in (INSTALL_TERMINAL=false)"
    grep -Fq 'configure_terminal' "$script" || fail "optimize_vps_universal.sh must expose the opt-in terminal step"
    grep -Fq 'nft -c -f' "$script" || fail "firewall must validate with nft -c -f"
    grep -Fq 'common_safe_write_sudoers "' "$script" || fail "sudoers must use common_safe_write_sudoers"
    grep -Fq 'common_render_docker_debian_source ' "$script" || fail "Docker source must use the shared helper"
    grep -Fq 'common_render_debian_backports_source ' "$script" || fail "Backports source must use the shared helper"
    grep -Fq 'common_enable_time_sync' "$script" || fail "time sync must use the shared helper"
    grep -Fq 'backend = systemd' "$script" || fail "Fail2Ban must use backend = systemd"
    [ ! -e "$ROOT_DIR/optimize_amnezia_host.sh" ] || fail "the old Amnezia script must be removed"
    [ ! -e "$ROOT_DIR/docs/README_AMNEZIA_HOST.md" ] || fail "the old Amnezia guide must be removed"
}

test_docs_are_wired() {
    local readme="$ROOT_DIR/README.md" guide="$ROOT_DIR/docs/README_VPS_UNIVERSAL.md"
    grep -q 'optimize_vps_universal.sh' "$readme" || fail "README.md must mention optimize_vps_universal.sh"
    grep -q 'README_VPS_UNIVERSAL.md' "$readme" || fail "README.md must link the universal VPN host guide"
    [ -f "$guide" ] || fail "docs/README_VPS_UNIVERSAL.md is missing"
    for text in '--profile' 'wireguard' 'xray' 'openvpn' 'ipsec' 'docker' '--allow' \
        '--docker' '--swap-size-gb' '--skip-swap' '--kernel-backports' '--qdisc' '--tproxy' \
        '--forward-ipv6' '--journald-limit' '--terminal' '--no-swap' 'nftables' 'nft -c -f' 'unattended-upgrades' 'setlocale'; do
        grep -q -- "$text" "$guide" || fail "docs/README_VPS_UNIVERSAL.md must document: $text"
    done
    grep -q 'optimize_vps_universal.sh' "$ROOT_DIR/docs/README.md" || fail "docs/README.md must mention the universal script"
    grep -qi 'amnezia' "$readme" && fail "README.md must not mention the removed Amnezia profile or brand"
    grep -qi 'amnezia' "$guide" && fail "docs/README_VPS_UNIVERSAL.md must not mention the removed Amnezia profile or brand"
    grep -q 'optimize_amnezia_host.sh' "$readme" && fail "README.md must not mention the removed Amnezia script"
    grep -q 'README_AMNEZIA_HOST.md' "$readme" && fail "README.md must not link the removed Amnezia guide"
    return 0
}

main() {
    test_release_and_validation_helpers
    test_parse_args_defaults_options_and_profiles
    test_parse_args_rejects_invalid_input
    test_target_user_resolution_and_warning
    test_existing_user_requires_authorized_keys
    test_create_user_existing_and_new_branches
    test_validate_target_user_rejects_system_accounts
    test_target_user_privileges
    test_base_packages_locales_time_and_updates
    test_fail2ban_jail_is_backed_up_before_overwrite
    test_swap_policy_and_creation
    test_docker_repository_and_packages
    test_docker_published_ports_warning
    test_backports_kernel_comes_from_backports
    test_sysctl_tiers_and_forwarding
    test_configure_sysctl_modules_and_tproxy
    test_preflight_and_firewall_candidate
    test_firewall_rendering_rules
    test_configure_firewall_check_backup_and_rollback
    test_configure_firewall_manages_nftables_service
    test_ssh_hardening_content_and_restart
    test_ssh_hardening_failures_rollback_restart
    test_ssh_hardening_firewall_rollback
    test_ssh_hardening_removes_legacy_amnezia_dropins
    test_product_paths_default_to_system_locations
    test_configure_terminal_opt_in
    test_main_step_order_and_options
    test_non_root_guard_and_script_shape
    test_root_main_calls_only_the_steps_stub
    test_script_stays_minimal
    test_docs_are_wired
    printf 'PASS: %s\n' "$(basename "$0")"
}

main "$@"
