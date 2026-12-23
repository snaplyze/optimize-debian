#!/usr/bin/env bash
# shellcheck disable=SC1091
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../lib/common.sh
source "$ROOT_DIR/lib/common.sh"

fail() {
    printf 'FAIL: %s\n' "$*" >&2
    exit 1
}

assert_status() {
    local expected="$1"
    shift
    set +e
    "$@"
    local actual=$?
    set -e
    [ "$actual" -eq "$expected" ] || fail "expected status $expected, got $actual: $*"
}

test_username_validation() {
    common_validate_username snaplyze
    common_validate_username snap_user-1
    assert_status 1 common_validate_username ""
    assert_status 2 common_validate_username 123
    assert_status 3 common_validate_username 1snap
    assert_status 3 common_validate_username -snap
    assert_status 4 common_validate_username Snap
    assert_status 5 common_validate_username aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
}

test_wsl_conf_rendering() {
    grep -q '^systemd=true$' <<<"$(common_render_wsl_conf "")" || fail "WSL config should enable systemd"
    if grep -q '^default=' <<<"$(common_render_wsl_conf "")"; then
        fail "empty WSL default user must not render default="
    fi
    grep -q '^default=snaplyze$' <<<"$(common_render_wsl_conf snaplyze)" || \
        fail "WSL config should render a non-empty default user"
}

test_docker_source_rendering() {
    local rendered
    rendered="$(common_render_docker_debian_source debian trixie amd64 /etc/apt/keyrings/docker.gpg)"
    grep -q '^Types: deb$' <<<"$rendered" || fail "Docker source should render Types"
    grep -q '^URIs: https://download.docker.com/linux/debian$' <<<"$rendered" || fail "Docker source should render Debian URI"
    grep -q '^Suites: trixie$' <<<"$rendered" || fail "Docker source should render suite"
    grep -q '^Architectures: amd64$' <<<"$rendered" || fail "Docker source should render architecture"
    grep -q '^Signed-By: /etc/apt/keyrings/docker.gpg$' <<<"$rendered" || fail "Docker source should render Signed-By"
}

test_unattended_upgrades_rendering() {
    local rendered
    rendered="$(common_render_debian_unattended_upgrades_conf)"
    grep -Fq 'Unattended-Upgrade::Origins-Pattern {' <<<"$rendered" || \
        fail "unattended-upgrades should use Origins-Pattern"
    grep -Fq "\"origin=Debian,codename=\${distro_codename}-security,label=Debian-Security\";" <<<"$rendered" || \
        fail "unattended-upgrades should match Debian security by codename and label"
    if grep -Fq 'Allowed-Origins' <<<"$rendered"; then
        fail "unattended-upgrades must not use legacy Allowed-Origins"
    fi
    if grep -Eq 'ESMApps|ESM:' <<<"$rendered"; then
        fail "unattended-upgrades must not include Ubuntu ESM origins"
    fi

    rendered="$(common_render_apt_periodic_auto_upgrades_conf)"
    grep -q '^APT::Periodic::Unattended-Upgrade "1";$' <<<"$rendered" || \
        fail "APT periodic config should enable unattended-upgrades"
}

test_debian_backports_source_rendering() {
    local rendered
    rendered="$(common_render_debian_backports_source bookworm)"
    grep -q '^Types: deb$' <<<"$rendered" || fail "Backports source should render Types"
    grep -q '^URIs: http://deb.debian.org/debian$' <<<"$rendered" || fail "Backports source should render Debian URI"
    grep -q '^Suites: bookworm-backports$' <<<"$rendered" || fail "Backports source should render suite"
    grep -q '^Components: main contrib non-free non-free-firmware$' <<<"$rendered" || fail "Backports source should render components"
    grep -q '^Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg$' <<<"$rendered" || fail "Backports source should render default Signed-By"

    assert_status 1 common_render_debian_backports_source ""
}

test_ssh_key_validation() {
    if ! command -v ssh-keygen >/dev/null 2>&1; then
        [ -z "${CI:-}" ] || fail "ssh-keygen is required in CI"
        printf 'SKIP: ssh-keygen is not installed\n'
        return 0
    fi
    local dir key
    dir="$(mktemp -d)"
    ssh-keygen -q -t ed25519 -N "" -C test@host -f "$dir/id" >/dev/null
    key="$(cat "$dir/id.pub")"
    common_is_valid_ssh_public_key "$key" || fail "a real public key must be accepted"
    ! common_is_valid_ssh_public_key "host.example $key" || fail "known_hosts line must be rejected"
    ! common_is_valid_ssh_public_key "$(head -n 1 "$dir/id")" || fail "private key line must be rejected"
    ! common_is_valid_ssh_public_key "ssh-ed25519 notbase64!" || fail "broken key body must be rejected"
    ! common_is_valid_ssh_public_key "" || fail "empty key must be rejected"
    rm -rf "$dir"
}

test_admin_account_validation() {
    assert_status 1 common_validate_admin_account "definitely_missing_admin_12345"
    assert_status 2 common_validate_admin_account root
    assert_status 2 common_validate_admin_account nobody
    # System UID below 1000 and a non-login shell are rejected too.
    # shellcheck disable=SC2329 # Invoked by common_validate_admin_account.
    getent() { printf 'sysuser:x:999:999::/home/sysuser:/bin/bash\n'; }
    assert_status 2 common_validate_admin_account sysuser
    # shellcheck disable=SC2329 # Invoked by common_validate_admin_account.
    getent() { printf 'locked:x:1001:1001::/home/locked:/usr/sbin/nologin\n'; }
    assert_status 3 common_validate_admin_account locked
    unset -f getent
}

test_authorized_keys_symlinks() {
    local dir target outside real link
    dir="$(mktemp -d)"
    # shellcheck disable=SC2329 # Invoked by common_append_authorized_keys.
    ssh-keygen() { [ "$1" = "-l" ] && [ "$2" = "-f" ] && grep -Eq '^ssh-ed25519 .+' "$3"; }
    # shellcheck disable=SC2329 # Invoked by common_append_authorized_keys.
    chown() { return 0; }

    mkdir "$dir/real"
    outside="$dir/outside"
    printf 'outside-key\n' > "$outside"
    target="$dir/real/authorized_keys"
    ln -s "$outside" "$target"
    common_append_authorized_keys root "$target" "ssh-ed25519 AAAA-new new@example" || fail "symlinked authorized_keys must be replaced"
    [ ! -L "$target" ] || fail "authorized_keys symlink must be replaced"
    [ "$(cat "$outside")" = outside-key ] || fail "authorized_keys symlink target must stay unchanged"
    grep -Fxq "ssh-ed25519 AAAA-new new@example" "$target" || fail "new key must be in the replacement file"
    [ "$(stat -c %a "$target")" = 600 ] || fail "authorized_keys must be mode 600"

    # Existing file without a trailing newline gets one before a new key.
    target="$dir/real/no_newline"
    printf 'ssh-ed25519 AAAA-old old@example' > "$target"
    common_append_authorized_keys root "$target" "ssh-ed25519 AAAA-new new@example" || fail "append without trailing newline must work"
    [ "$(wc -l < "$target")" = 2 ] || fail "append without trailing newline must keep two lines: $(cat "$target")"
    grep -Fxq "ssh-ed25519 AAAA-old old@example" "$target" || fail "old key must stay"
    grep -Fxq "ssh-ed25519 AAAA-new new@example" "$target" || fail "new key must be appended on its line"

    real="$dir/real2"
    link="$dir/link2"
    mkdir "$real"
    ln -s "$real" "$link"
    if common_append_authorized_keys root "$link/authorized_keys" "ssh-ed25519 AAAA-new new@example" >/dev/null 2>&1; then
        fail "a symlinked parent directory must be rejected"
    fi
    [ ! -e "$real/authorized_keys" ] || fail "nothing may be written through a symlinked parent"
    unset -f ssh-keygen chown
    rm -rf "$dir"
}

test_append_user_block() {
    local dir home target
    dir="$(mktemp -d)"
    # shellcheck disable=SC2329 # Invoked by common_append_user_block.
    chown() { return 0; }
    home="$dir/home"
    mkdir -p "$home"
    target="$home/.bashrc"
    printf 'existing-line' > "$target"

    common_append_user_block root "$home" ".bashrc" "MY_MARKER" <<'BLOCK' || fail "append block failed"
# custom block
export FOO=bar MY_MARKER
BLOCK
    grep -Fxq existing-line "$target" || fail "old content must stay"
    grep -Fxq "# custom block" "$target" || fail "new block missing"
    [ "$(grep -c MY_MARKER "$target")" = 1 ] || fail "marker block duplicate"
    common_append_user_block root "$home" ".bashrc" "MY_MARKER" <<'BLOCK' || fail "second append must succeed"
# custom block
export FOO=bar MY_MARKER
BLOCK
    [ "$(grep -c MY_MARKER "$target")" = 1 ] || fail "second append must not duplicate block"

    # Legacy regex marker prevents a duplicate of an old block.
    printf '# Go environment (install-go-latest)\n' > "$target"
    common_append_user_block root "$home" ".bashrc" 'golang|install-go-latest' <<'BLOCK' || fail "legacy marker check failed"
# Go environment (golang, install-go-latest)
BLOCK
    [ "$(grep -c 'Go environment' "$target")" = 1 ] || fail "legacy block must not be duplicated"

    # Symlinked target is rejected, target outside home stays intact.
    printf 'outside-content\n' > "$dir/outside"
    rm -f "$target"
    ln -s "$dir/outside" "$target"
    if common_append_user_block root "$home" ".bashrc" "MY_MARKER" <<'BLOCK' >/dev/null 2>&1
# custom block
BLOCK
    then
        fail "symlinked target must be rejected"
    fi
    [ "$(cat "$dir/outside")" = outside-content ] || fail "symlinked target must stay unchanged"
    [ -L "$target" ] || fail "rejected symlink must not be replaced"

    # Symlinked home path is rejected.
    mkdir -p "$dir/realhome"
    printf 'real\n' > "$dir/realhome/.bashrc"
    ln -s "$dir/realhome" "$dir/linkhome"
    if common_append_user_block root "$dir/linkhome" ".bashrc" "MY_MARKER" <<'BLOCK' >/dev/null 2>&1
# custom block
BLOCK
    then
        fail "symlinked home path must be rejected"
    fi
    [ "$(cat "$dir/realhome/.bashrc")" = real ] || fail "symlinked home content must stay unchanged"
    unset -f chown
    rm -rf "$dir"
}

test_packages_installed() {
    # shellcheck disable=SC2329 # Invoked by common_packages_installed.
    dpkg-query() {
        case "${!#}" in
            ok) printf 'install ok installed' ;;
            config) printf 'deinstall ok config-files' ;;
            half) printf 'half-installed' ;;
            *) return 1 ;;
        esac
    }
    common_packages_installed ok || fail "an installed package must pass"
    common_packages_installed ok ok || fail "several installed packages must pass"
    ! common_packages_installed config || fail "a config-files package must not count as installed"
    ! common_packages_installed half || fail "a half-installed package must not count as installed"
    ! common_packages_installed ok missing || fail "a missing package must fail even next to an installed one"
    ! common_packages_installed || fail "an empty package list must fail"
    unset -f dpkg-query
}

test_user_home() {
    local home
    home="$(common_user_home "root")"
    [ "$home" = "/root" ] || fail "common_user_home root should be /root, got: $home"
    assert_status 1 common_user_home "definitely_non_existing_user_12345"
}

test_safe_write_sudoers() {
    local dir target

    if ! command -v visudo >/dev/null 2>&1 && [ ! -x /usr/sbin/visudo ]; then
        [ -z "${CI:-}" ] || fail "visudo is required in CI"
        printf 'SKIP: common_safe_write_sudoers cases: visudo is not installed\n'
        return 0
    fi

    dir="$(mktemp -d)"
    SUDOERS_TEST_DIR="$dir"
    trap 'chmod -R u+w "${SUDOERS_TEST_DIR:-}" 2>/dev/null || true; rm -rf "${SUDOERS_TEST_DIR:-}"' EXIT
    target="$dir/sudoers.d/ops"

    assert_status 1 common_safe_write_sudoers "" "root ALL=(ALL) NOPASSWD:ALL"
    assert_status 1 common_safe_write_sudoers "$target" ""

    # Valid content: written as the target with the sudoers mode.
    common_safe_write_sudoers "$target" "ops ALL=(ALL) NOPASSWD:ALL" || fail "valid sudoers content must be written"
    [ "$(cat "$target")" = "ops ALL=(ALL) NOPASSWD:ALL" ] || fail "sudoers content mismatch"
    [ "$(stat -c %a "$target")" = 440 ] || fail "sudoers file must have mode 440"

    # Invalid content over a valid file: the old file stays as it was, no temporary file is left.
    assert_status 2 common_safe_write_sudoers "$target" "invalid sudoers syntax ??? !!!"
    [ "$(cat "$target")" = "ops ALL=(ALL) NOPASSWD:ALL" ] || fail "invalid content must not replace the valid sudoers file"
    [ "$(ls -A "$dir/sudoers.d")" = ops ] || fail "no temporary file may stay next to the sudoers file: $(ls -A "$dir/sudoers.d")"

    # A write that cannot happen is a failure, and the old file stays.
    if [ "$(id -u)" -ne 0 ]; then
        chmod 555 "$dir/sudoers.d"
        if common_safe_write_sudoers "$target" "root ALL=(ALL) NOPASSWD:ALL" 2>/dev/null; then
            chmod 755 "$dir/sudoers.d"
            fail "a failed write must not report success"
        fi
        chmod 755 "$dir/sudoers.d"
        [ "$(cat "$target")" = "ops ALL=(ALL) NOPASSWD:ALL" ] || fail "a failed write must keep the old sudoers file"
    else
        [ -z "${CI:-}" ] || fail "unwritable sudoers case must not be skipped in CI"
        printf 'SKIP: unwritable sudoers directory case: running as root\n'
    fi

    # A directory in place of the target is an error, not a file moved inside it.
    mkdir "$dir/sudoers.d/dirtarget"
    if common_safe_write_sudoers "$dir/sudoers.d/dirtarget" "ops ALL=(ALL) NOPASSWD:ALL" 2>/dev/null; then
        fail "a directory in place of the sudoers file must not report success"
    fi

    # The unchecked copy is named with a dot: sudo skips such files in #includedir.
    mkdir "$dir/bin"
    # shellcheck disable=SC2016 # $2 belongs to the stub script, not to this shell.
    printf '#!/bin/sh\nprintf "%%s\\n" "$2" >> "%s/visudo.log"\n' "$dir" > "$dir/bin/visudo"
    chmod +x "$dir/bin/visudo"
    PATH="$dir/bin:$PATH" common_safe_write_sudoers "$dir/sudoers.d/dotted" "ops ALL=(ALL) NOPASSWD:ALL" || \
        fail "write with the stub visudo must succeed"
    case "$(basename "$(head -n 1 "$dir/visudo.log")")" in
        .dotted.*) ;;
        *) fail "visudo must check a temporary file whose name starts with a dot: $(cat "$dir/visudo.log")" ;;
    esac

    rm -rf "$dir"
}

main() {
    test_username_validation
    test_wsl_conf_rendering
    test_docker_source_rendering
    test_unattended_upgrades_rendering
    test_debian_backports_source_rendering
    test_ssh_key_validation
    test_admin_account_validation
    test_authorized_keys_symlinks
    test_append_user_block
    test_packages_installed
    test_user_home
    test_safe_write_sudoers
    printf 'tests/test_common_helpers.sh: OK\n'
}

main "$@"
