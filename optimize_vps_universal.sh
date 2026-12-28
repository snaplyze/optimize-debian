#!/usr/bin/env bash
# shellcheck disable=SC1091
set -Eeuo pipefail

export LC_ALL=C
export LANG=C

SCRIPT_VERSION="2.2.0"
LOG_FILE="/var/log/vps_universal_optimization.log"
SCRIPT_SOURCE="${BASH_SOURCE[0]:-$0}"
SCRIPT_PATH="$(readlink -f "$SCRIPT_SOURCE" 2>/dev/null || printf '%s' "$SCRIPT_SOURCE")"
SCRIPT_DIR="$(dirname "$SCRIPT_PATH")"
if [ -d "$SCRIPT_DIR" ]; then
    SCRIPT_DIR="$(cd "$SCRIPT_DIR" 2>/dev/null && pwd)" || SCRIPT_DIR=""
else
    SCRIPT_DIR=""
fi
[ -n "$SCRIPT_DIR" ] || SCRIPT_DIR="$(pwd -P)"

if [ -r "$SCRIPT_DIR/lib/common.sh" ]; then
    # shellcheck source=lib/common.sh
    source "$SCRIPT_DIR/lib/common.sh"
fi

if ! declare -F common_generate_utf8_locales >/dev/null; then
common_generate_utf8_locales() {
    local locale_file="${1:-/etc/locale.gen}"
    local locale_name available_locales

    touch "$locale_file" || return
    for locale_name in en_US ru_RU; do
        sed -i -E "/^[[:space:]#]*${locale_name}\\.UTF-8[[:space:]]+UTF-8([[:space:]]|$)/d" "$locale_file" || return
        printf '%s.UTF-8 UTF-8\n' "$locale_name" >> "$locale_file" || return
    done

    # Keep locales compiled outside locale.gen, including those supplied by the image.
    LC_ALL=C LANG=C locale-gen --keep-existing || return
    available_locales="$(LC_ALL=C LANG=C locale -a)" || return
    for locale_name in en_US ru_RU; do
        # locale-gen can succeed even when an individual localedef invocation fails.
        if ! grep -Eiq "^${locale_name}\\.(utf8|utf-8)$" <<< "$available_locales"; then
            printf 'Locale generation failed: %s.UTF-8 is unavailable\n' "$locale_name" >&2
            return 1
        fi
    done
}
common_is_supported_debian_version() {
    case "${1%%.*}" in
        12|13) return 0 ;;
        *) return 1 ;;
    esac
}
common_validate_username() {
    local username="${1:-}"

    [[ -z "$username" ]] && return 1
    [[ "$username" =~ ^[0-9]+$ ]] && return 2
    [[ "$username" =~ ^[-0-9] ]] && return 3
    [[ ! "$username" =~ ^[a-z_][a-z0-9_-]*$ ]] && return 4
    [[ ${#username} -gt 32 ]] && return 5

    return 0
}
common_render_docker_debian_source() {
    local os_id="${1:-}"
    local suite="${2:-}"
    local architecture="${3:-}"
    local signed_by="${4:-}"
    [ -n "$os_id" ] && [ -n "$suite" ] && [ -n "$architecture" ] && [ -n "$signed_by" ] || return 1
    cat <<EOF
Types: deb
URIs: https://download.docker.com/linux/${os_id}
Suites: ${suite}
Components: stable
Architectures: ${architecture}
Signed-By: ${signed_by}
EOF
}
common_render_debian_unattended_upgrades_conf() {
    cat <<'EOF'
Unattended-Upgrade::Origins-Pattern {
    "origin=Debian,codename=${distro_codename}-security,label=Debian-Security";
};
Unattended-Upgrade::AutoFixInterruptedDpkg "true";
Unattended-Upgrade::MinimalSteps "true";
Unattended-Upgrade::Remove-Unused-Kernel-Packages "true";
Unattended-Upgrade::Remove-Unused-Dependencies "true";
Unattended-Upgrade::Automatic-Reboot "false";
Unattended-Upgrade::Automatic-Reboot-Time "03:00";
EOF
}
common_render_apt_periodic_auto_upgrades_conf() {
    cat <<'EOF'
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
APT::Periodic::AutocleanInterval "7";
EOF
}
common_render_debian_backports_source() {
    local suite="${1:-}"
    local signed_by="${2:-/usr/share/keyrings/debian-archive-keyring.gpg}"
    [ -n "$suite" ] || return 1
    cat <<EOF
Types: deb
URIs: http://deb.debian.org/debian
Suites: ${suite}-backports
Components: main contrib non-free non-free-firmware
Signed-By: ${signed_by}
EOF
}
common_user_home() {
    local username="${1:-}"
    [ -n "$username" ] || return 1
    local entry home
    entry="$(getent passwd "$username" 2>/dev/null || true)"
    [ -n "$entry" ] || return 1
    home="$(cut -d: -f6 <<<"$entry")"
    [ -n "$home" ] || return 1
    printf '%s\n' "$home"
}
common_safe_write_sudoers() {
    local target_file="${1:-}"
    local content="${2:-}"
    local target_dir tmp_file visudo_bin

    [ -n "$target_file" ] && [ -n "$content" ] || return 1

    visudo_bin="$(command -v visudo 2>/dev/null || true)"
    [ -n "$visudo_bin" ] || [ ! -x /usr/sbin/visudo ] || visudo_bin="/usr/sbin/visudo"
    [ -n "$visudo_bin" ] && [ -x "$visudo_bin" ] || return 1

    target_dir="$(dirname "$target_file")"
    mkdir -p "$target_dir" || return 1
    # sudo skips files whose names contain a dot, so the unchecked copy is never read as a rule.
    tmp_file="$(mktemp "$target_dir/.$(basename "$target_file").XXXXXX" 2>/dev/null)" || return 1

    if ! printf '%s\n' "$content" > "$tmp_file" || ! chmod 440 "$tmp_file"; then
        rm -f "$tmp_file"
        return 1
    fi
    if ! "$visudo_bin" -cf "$tmp_file" >/dev/null 2>&1; then
        rm -f "$tmp_file"
        return 2
    fi
    if ! mv -fT "$tmp_file" "$target_file"; then
        rm -f "$tmp_file"
        return 1
    fi
}

common_is_valid_ssh_public_key() {
    local key="${1:-}"
    local key_file rc=0

    case "$key" in
        *$'\n'* | *$'\r'*) return 1 ;;
        ssh-ed25519\ * | ssh-rsa\ * | ecdsa-sha2-nistp256\ * | ecdsa-sha2-nistp384\ * | ecdsa-sha2-nistp521\ * | \
            sk-ssh-ed25519@openssh.com\ * | sk-ecdsa-sha2-nistp256@openssh.com\ *) ;;
        *) return 1 ;;
    esac
    key_file="$(mktemp)" || return 1
    printf '%s\n' "$key" > "$key_file"
    ssh-keygen -l -f "$key_file" >/dev/null 2>&1 < /dev/null || rc=1
    rm -f "$key_file"
    return "$rc"
}

common_validate_admin_account() {
    local username="${1:-}" entry uid shell

    [ -n "$username" ] || return 2
    entry="$(getent passwd "$username" 2>/dev/null || true)"
    [ -n "$entry" ] || return 1
    uid="$(cut -d: -f3 <<<"$entry")"
    shell="$(cut -d: -f7 <<<"$entry")"
    [[ "$uid" =~ ^[0-9]+$ ]] || return 2
    if [ "$uid" -eq 0 ] || [ "$uid" -lt 1000 ] || [ "$uid" -eq 65534 ]; then
        return 2
    fi
    case "${shell:-}" in
        */nologin | */false) return 3 ;;
    esac
    return 0
}

common_reject_symlink_path() {
    local path="${1:-}" part prefix=""

    [ -n "$path" ] || return 1
    case "$path" in
        /*) ;;
        *) return 1 ;;
    esac
    local IFS='/'
    for part in $path; do
        [ -n "$part" ] || continue
        prefix="$prefix/$part"
        if [ -L "$prefix" ]; then
            return 1
        fi
    done
    return 0
}

common_append_authorized_keys() {
    local user="${1:-}" target="${2:-}" key="${3:-}" file="${4:-}"
    local dir tmp line

    [ -n "$user" ] && [ -n "$target" ] || return 1
    [ -n "$key" ] || [ -n "$file" ] || return 1
    dir="$(dirname "$target")"
    if ! common_reject_symlink_path "$dir"; then
        warn "Refusing to write authorized_keys through a symlinked path: $target"
        return 1
    fi
    if [ ! -d "$dir" ]; then
        install -d -m 700 "$dir" || return 1
    fi
    tmp="$(mktemp "$dir/.authorized_keys.XXXXXX")" || return 1
    if [ -f "$target" ] && [ ! -L "$target" ]; then
        if ! cat "$target" > "$tmp"; then
            rm -f "$tmp"
            return 1
        fi
    fi
    if [ -s "$tmp" ] && [ "$(tail -c 1 "$tmp" | wc -l)" -eq 0 ]; then
        if ! printf '\n' >> "$tmp"; then
            rm -f "$tmp"
            return 1
        fi
    fi
    while IFS= read -r line || [ -n "$line" ]; do
        [ -n "$line" ] || continue
        common_is_valid_ssh_public_key "$line" || continue
        if ! grep -Fqx -- "$line" "$tmp"; then
            if ! printf '%s\n' "$line" >> "$tmp"; then
                rm -f "$tmp"
                return 1
            fi
        fi
    done < <(if [ -n "$key" ]; then printf '%s\n' "$key"; else cat "$file"; fi)
    if ! chmod 600 "$tmp"; then
        rm -f "$tmp"
        return 1
    fi
    if [ "$user" != root ]; then
        chown "$user:" "$tmp" 2>/dev/null || true
    fi
    if ! mv -fT "$tmp" "$target"; then
        rm -f "$tmp"
        return 1
    fi
}

common_packages_installed() {
    local package status

    [ $# -gt 0 ] || return 1
    for package in "$@"; do
        status="$(dpkg-query -W -f='${Status}' "$package" 2>/dev/null)" || return 1
        [ "$status" = "install ok installed" ] || return 1
    done
    return 0
}
fi

if ! declare -F common_apt_get >/dev/null; then
# apt-get without prompts. DPkg::Lock::Timeout makes apt wait for the dpkg lock held by
# another package manager instead of failing; apt does the waiting itself and covers the dpkg locks
# only (apt-get update takes the lists lock, see common_apt_update).
common_apt_get() {
    DEBIAN_FRONTEND=noninteractive apt-get \
        -o "DPkg::Lock::Timeout=${COMMON_APT_LOCK_TIMEOUT:-300}" \
        -o Acquire::Retries=3 -o Dpkg::Use-Pty=0 "$@"
}
# Refreshes the APT index once per run: later calls return 0 until common_apt_sources_changed.
# First waits for the dpkg lock with an install of no packages: apt-get update does not take
# that lock and would break the download of an installation running in another process.
# Returns 75 when that lock is still held after COMMON_APT_LOCK_TIMEOUT seconds.
# Retries while another process holds the lists lock, within COMMON_APT_UPDATE_ATTEMPTS
# attempts and COMMON_APT_LOCK_TIMEOUT seconds. COMMON_APT_UPDATE_CHECK may name a function
# that receives the apt output and returns non-zero to reject an update apt itself accepted.
common_apt_update() {
    local context="${1:-package index refresh}"
    local timeout="${COMMON_APT_LOCK_TIMEOUT:-300}"
    local delay="${COMMON_APT_UPDATE_RETRY_DELAY:-10}"
    local max_attempts="${COMMON_APT_UPDATE_ATTEMPTS:-30}"
    local started="$SECONDS"
    local attempt=1
    local output status

    if [ "${COMMON_APT_INDEX_FRESH:-0}" = 1 ]; then
        return 0
    fi

    progress "Refreshing APT package index..."
    status=0
    output="$(LC_ALL=C common_apt_get install -y 2>&1)" || status=$?
    if [ "$status" -ne 0 ]; then
        log_silent "$output"
        if grep -q 'Could not get lock' <<<"$output"; then
            error "apt-get update failed during: $context (dpkg lock is still held)"
            printf '%s\n' "$output" | head -n 10 | sed 's/^/    /' || true
            return 75
        fi
    fi
    while :; do
        status=0
        output="$(LC_ALL=C common_apt_get update 2>&1)" || status=$?
        log_silent "$output"
        if [ "$status" -eq 0 ] && [ -n "${COMMON_APT_UPDATE_CHECK:-}" ]; then
            "$COMMON_APT_UPDATE_CHECK" "$output" || status=$?
        fi
        if [ "$status" -eq 0 ]; then
            COMMON_APT_INDEX_FRESH=1
            return 0
        fi

        if grep -Eq 'Could not get lock [^ ]*/lists/lock|Unable to lock directory [^ ]*/lists/' <<<"$output" \
            && [ "$attempt" -lt "$max_attempts" ] \
            && [ $((SECONDS - started + delay)) -le "$timeout" ]; then
            if [ "$attempt" -eq 1 ]; then
                info "APT package lists are locked by another process, waiting for it..."
            fi
            sleep "$delay"
            attempt=$((attempt + 1))
            continue
        fi

        error "apt-get update failed during: $context"
        printf '%s\n' "$output" | head -n 10 | sed 's/^/    /' || true
        return "$status"
    done
}
# Call after every change to APT sources or keys so the next common_apt_update refreshes the index.
common_apt_sources_changed() {
    COMMON_APT_INDEX_FRESH=0
}
# common_package_available <package> [release]: the package has an install candidate or,
# when a release is named, a version in that release. `apt-cache -t <release> policy` is not
# enough: it only raises the release's priority and still shows the default candidate.
common_package_available() {
    local package="${1:-}"
    local release="${2:-}"
    local policy candidate

    [ -n "$package" ] || return 1
    if [ -n "$release" ]; then
        LC_ALL=C apt-cache madison "$package" 2>/dev/null | \
            awk -F'|' -v suite=" ${release}/" 'index($3, suite) { found = 1 } END { exit !found }'
        return
    fi
    policy="$(LC_ALL=C apt-cache policy "$package" 2>/dev/null)" || return 1
    candidate="$(sed -n '/^[[:space:]]*Candidate:/{s/^[^:]*:[[:space:]]*//;p;q;}' <<<"$policy")"
    [ -n "$candidate" ] && [ "$candidate" != "(none)" ]
}
# common_package_installed_from <release> <package>...: every package is installed in a
# version that the release provides.
common_package_installed_from() {
    local release="${1:-}"
    local package line status version
    shift || true

    [ -n "$release" ] && [ $# -gt 0 ] || return 1
    for package in "$@"; do
        line="$(dpkg-query -W -f='${Status}\t${Version}' "$package" 2>/dev/null)" || return 1
        status="${line%%$'\t'*}"
        version="${line#*$'\t'}"
        [ "$status" = "install ok installed" ] || return 1
        [ -n "$version" ] || return 1
        LC_ALL=C apt-cache madison "$package" 2>/dev/null | \
            awk -F'|' -v suite=" ${release}/" -v version="$version" \
                'index($3, suite) { gsub(/[[:space:]]/, "", $2); if ($2 == version) found = 1 } END { exit !found }' || return 1
    done
}
# common_safe_install [-t release] <package>...: installs the available packages in one
# apt-get call, retrying one by one when it fails. Unavailable packages only produce a
# warning; returns 1 when an available package could not be installed. With -t the
# packages come from that release and an installed package is upgraded to its version.
common_safe_install() {
    local release=""
    local packages=()
    local available_packages=()
    local unavailable_packages=()
    local failed_packages=()
    local install_args=(install -y)
    local pkg output status

    if [ "${1:-}" = "-t" ]; then
        if [ -z "${2:-}" ]; then
            error "common_safe_install: -t needs a release name"
            return 1
        fi
        release="$2"
        install_args+=(-t "$release")
        shift 2
    fi
    packages=("$@")
    [ ${#packages[@]} -gt 0 ] || return 0

    status=0
    common_apt_update "installing: ${packages[*]}" || status=$?
    if [ "$status" -eq 75 ]; then
        error "Not installing ${packages[*]}: another package manager still holds the dpkg lock"
        return 1
    elif [ "$status" -ne 0 ]; then
        warn "Continuing with the existing APT package index"
    fi

    for pkg in "${packages[@]}"; do
        if common_package_available "$pkg" "$release"; then
            available_packages+=("$pkg")
        else
            unavailable_packages+=("$pkg")
        fi
    done

    if [ ${#available_packages[@]} -gt 0 ]; then
        progress "Installing ${#available_packages[@]} packages..."
        status=0
        output="$(LC_ALL=C common_apt_get "${install_args[@]}" "${available_packages[@]}" 2>&1)" || status=$?
        log_silent "$output"
        if [ "$status" -ne 0 ] && grep -q 'Could not get lock' <<<"$output"; then
            # Retrying one by one would wait for the same lock once per package.
            error "Not installing ${available_packages[*]}: another package manager still holds the dpkg lock"
            failed_packages=("${available_packages[@]}")
        elif [ "$status" -ne 0 ]; then
            for pkg in "${available_packages[@]}"; do
                if [ ${#failed_packages[@]} -gt 0 ] && grep -q 'Could not get lock' <<<"$output"; then
                    # The lock was taken meanwhile: the remaining packages would wait for it in turn.
                    failed_packages+=("$pkg")
                    continue
                fi
                status=0
                output="$(LC_ALL=C common_apt_get "${install_args[@]}" "$pkg" 2>&1)" || status=$?
                log_silent "$output"
                if [ "$status" -ne 0 ]; then
                    failed_packages+=("$pkg")
                    warn "Failed to install: $pkg"
                    printf '%s\n' "$output" | tail -n 5 | sed 's/^/    /' || true
                fi
            done
        fi
    fi

    if [ ${#unavailable_packages[@]} -gt 0 ]; then
        warn "Unavailable packages${release:+ in $release}: ${unavailable_packages[*]}"
    fi
    if [ ${#failed_packages[@]} -gt 0 ]; then
        warn "Package installation incomplete: ${failed_packages[*]}"
        return 1
    fi
    if [ ${#available_packages[@]} -gt 0 ]; then
        log "Packages installed successfully${release:+ from $release}"
    fi
}
# common_install_from_release <release> <package>...: installs the packages from the release and
# succeeds only when every one of them is installed in a version that release provides.
common_install_from_release() {
    local release="${1:-}"
    shift || true

    [ -n "$release" ] && [ $# -gt 0 ] || return 1
    common_safe_install -t "$release" "$@" && common_package_installed_from "$release" "$@"
}
fi

if ! declare -F common_systemd_running >/dev/null; then
# systemd runs as the init system (not in WSL without systemd or in most containers).
common_systemd_running() {
    command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]
}
# The kernel reports the clock as synchronized. timedatectl names this NTPSynchronized;
# it has no SystemClockSynchronized property (Debian 12 and 13).
common_system_clock_synchronized() {
    [ "$(timedatectl show -p NTPSynchronized --value 2>/dev/null)" = yes ]
}
# common_ensure_time_sync_service: keeps the first installed time-sync service of chrony,
# ntpsec, ntp, openntpd and systemd-timesyncd, starting it when it is inactive, and installs
# systemd-timesyncd only when none is installed: in Debian these packages conflict, so
# installing another one would remove the operator's. Sets COMMON_TIME_SYNC_SERVICE to the
# running service without .service. Returns 1 without systemd or when no service runs.
common_ensure_time_sync_service() {
    local unit service=""

    COMMON_TIME_SYNC_SERVICE=""
    common_systemd_running || return 1

    for unit in chronyd.service chrony.service ntpsec.service ntp.service openntpd.service systemd-timesyncd.service; do
        if systemctl list-unit-files "$unit" --no-legend >/dev/null 2>&1; then
            service="$unit"
            break
        fi
    done

    if [ -z "$service" ]; then
        # The index may not be refreshed yet in this run (an image with empty package lists).
        common_apt_update "time sync service lookup" || true
        if ! common_package_available systemd-timesyncd; then
            warn "No supported NTP service detected and systemd-timesyncd is unavailable"
            return 1
        fi
        log "No NTP service detected. Installing systemd-timesyncd..."
        if ! common_safe_install systemd-timesyncd; then
            warn "Failed to install systemd-timesyncd"
            return 1
        fi
        service="systemd-timesyncd.service"
    else
        log "Detected NTP service: ${service%.service}"
    fi

    if ! systemctl is-active "$service" >/dev/null 2>&1; then
        if ! systemctl enable --now "$service" >/dev/null 2>&1 && ! systemctl start "$service" >/dev/null 2>&1; then
            warn "Failed to enable or start NTP service: ${service%.service}"
            return 1
        fi
        log "NTP service started: ${service%.service}"
    fi
    COMMON_TIME_SYNC_SERVICE="${service%.service}"
}
# common_enable_time_sync: common_ensure_time_sync_service, then `timedatectl set-ntp true`.
# Returns 1 without timedatectl or systemd, or when time sync could not be enabled.
common_enable_time_sync() {
    COMMON_TIME_SYNC_SERVICE=""
    if ! command -v timedatectl >/dev/null 2>&1; then
        info "timedatectl is unavailable. Install and start chrony, ntpsec, or systemd-timesyncd manually if time sync is required."
        return 1
    fi
    if ! common_systemd_running; then
        info "systemd is unavailable. Install and start an NTP daemon manually before enabling time synchronization."
        return 1
    fi

    common_ensure_time_sync_service || return 1

    if timedatectl set-ntp true 2>/dev/null; then
        log "NTP synchronization enabled via $COMMON_TIME_SYNC_SERVICE"
        return 0
    fi

    if systemctl is-active "$COMMON_TIME_SYNC_SERVICE.service" >/dev/null 2>&1; then
        if common_system_clock_synchronized; then
            log "Time sync already operational via $COMMON_TIME_SYNC_SERVICE"
        else
            info "Time-sync daemon $COMMON_TIME_SYNC_SERVICE is active even though timedatectl could not control it directly"
        fi
        return 0
    fi

    warn "Could not enable NTP via timedatectl after preparing $COMMON_TIME_SYNC_SERVICE"
    return 1
}
fi

if ! declare -F common_temp_dir >/dev/null; then
# common_temp_dir <variable> [parent]: a fresh directory from mktemp -d (inside <parent> when
# given) stored in <variable>. It is removed when the script exits, also on an error or a
# signal, unless the caller removed it first. The removal is an EXIT trap set here: an EXIT trap
# the caller set before stays and skips it, so the scripts set none of their own (hygiene test).
common_temp_dir() {
    local __common_var="${1:-}" __common_parent="${2:-}" __common_dir

    if [ -n "$__common_parent" ]; then
        __common_dir="$(mktemp -d "$__common_parent/.optimize.XXXXXX")" || return 1
    else
        __common_dir="$(mktemp -d)" || return 1
    fi
    COMMON_TEMP_DIRS+=("$__common_dir")
    if [ -z "$(trap -p EXIT)" ]; then
        trap common_remove_temp_dirs EXIT
    fi
    printf -v "$__common_var" '%s' "$__common_dir"
}
# Removes the directories of common_temp_dir that are still there.
common_remove_temp_dirs() {
    local dir restore_dir=""

    if [ -n "${COMMON_GO_SWAP_PREFIX:-}" ] && [ -n "${COMMON_GO_SWAP_BACKUP:-}" ] &&
        [ -e "$COMMON_GO_SWAP_BACKUP" ] && [ ! -e "$COMMON_GO_SWAP_PREFIX" ]; then
        if ! mv "$COMMON_GO_SWAP_BACKUP" "$COMMON_GO_SWAP_PREFIX" 2>/dev/null; then
            restore_dir="$(dirname "$COMMON_GO_SWAP_BACKUP")"
            common_keep_temp_dir "$restore_dir"
            warn "Could not restore the previous Go from $COMMON_GO_SWAP_BACKUP to $COMMON_GO_SWAP_PREFIX; it is kept in $restore_dir"
        fi
    fi
    COMMON_GO_SWAP_PREFIX=""
    COMMON_GO_SWAP_BACKUP=""
    for dir in ${COMMON_TEMP_DIRS[@]+"${COMMON_TEMP_DIRS[@]}"}; do
        [ ! -d "$dir" ] || rm -rf -- "$dir"
    done
    COMMON_TEMP_DIRS=()
}
# common_keep_temp_dir <dir>: <dir> of common_temp_dir is no longer removed on exit (it holds
# something the operator has to recover).
common_keep_temp_dir() {
    local dir kept=()

    for dir in ${COMMON_TEMP_DIRS[@]+"${COMMON_TEMP_DIRS[@]}"}; do
        [ "$dir" = "${1:-}" ] || kept+=("$dir")
    done
    COMMON_TEMP_DIRS=(${kept[@]+"${kept[@]}"})
}
# common_download <url> <file>: HTTPS only, redirects included; every attempt is bounded in
# connection and total time, a few retries on transient errors start only within that total
# time, so a bad network fails within about twice COMMON_DOWNLOAD_MAX_TIME instead of hanging.
common_download() {
    curl -fsSL --proto '=https' --proto-redir '=https' \
        --connect-timeout "${COMMON_DOWNLOAD_CONNECT_TIMEOUT:-20}" \
        --max-time "${COMMON_DOWNLOAD_MAX_TIME:-900}" \
        --retry "${COMMON_DOWNLOAD_RETRIES:-3}" --retry-delay 3 \
        --retry-max-time "${COMMON_DOWNLOAD_MAX_TIME:-900}" \
        -o "$2" "$1"
}
fi

if ! declare -F common_apt_key_pin >/dev/null; then
# Signing keys of third-party APT repositories pinned in the repository: "<url> <fingerprint>"
# of the primary key, as the vendors publish it. Returns 1 for an unknown name.
common_apt_key_pin() {
    case "${1:-}" in
        docker) printf '%s %s\n' https://download.docker.com/linux/debian/gpg 9DC858229FC7DD38854AE2D88D81803C0EBFCD88 ;;
        nvidia-container-toolkit) printf '%s %s\n' https://nvidia.github.io/libnvidia-container/gpgkey C95B321B61E88C1809C4F759DDCAE044F796ECB0 ;;
        *) return 1 ;;
    esac
}
# common_install_apt_key <name> <keyring>: the signing key <name> of common_apt_key_pin,
# accepted only when the downloaded file holds exactly that primary key. A keyring ending in
# .asc keeps the armored key; any other name gets the binary form.
common_install_apt_key() {
    local key_name="${1:-}" keyring="${2:-}"
    local pin url fingerprint tmp_dir actual status=0

    if ! pin="$(common_apt_key_pin "$key_name")" || [ -z "$keyring" ]; then
        error "No pinned APT key named '$key_name'"
        return 1
    fi
    read -r url fingerprint <<<"$pin"

    common_temp_dir tmp_dir || return 1
    if ! common_download "$url" "$tmp_dir/key"; then
        rm -rf "$tmp_dir"
        warn "Download failed: $url"
        return 1
    fi
    mkdir -m 700 "$tmp_dir/gnupg"
    actual="$(GNUPGHOME="$tmp_dir/gnupg" gpg --batch --show-keys --with-colons "$tmp_dir/key" 2>/dev/null |
        awk -F: '$1 == "pub" { primary = 1 } $1 == "fpr" && primary { print $10; primary = 0 }')"
    if [ "$actual" != "$fingerprint" ]; then
        rm -rf "$tmp_dir"
        error "The key at $url has fingerprint ${actual:-none}, expected $fingerprint"
        return 1
    fi
    case "$keyring" in
        *.asc) cp "$tmp_dir/key" "$tmp_dir/keyring" || status=1 ;;
        *) GNUPGHOME="$tmp_dir/gnupg" gpg --batch --yes --dearmor -o "$tmp_dir/keyring" "$tmp_dir/key" || status=1 ;;
    esac
    local keyring_dir keyring_tmp=""
    keyring_dir="$(dirname "$keyring")"
    if [ "$status" -eq 0 ] && ! install -d -m 0755 "$keyring_dir"; then
        status=1
    fi
    if [ "$status" -eq 0 ] && ! keyring_tmp="$(mktemp "$keyring_dir/.$(basename "$keyring").XXXXXX")"; then
        status=1
    fi
    if [ "$status" -eq 0 ] && ! install -m 644 "$tmp_dir/keyring" "$keyring_tmp"; then
        status=1
    fi
    if [ "$status" -eq 0 ] && ! mv -fT "$keyring_tmp" "$keyring"; then
        status=1
    fi
    [ -z "$keyring_tmp" ] || rm -f "$keyring_tmp"
    rm -rf "$tmp_dir"
    if [ "$status" -ne 0 ]; then
        error "Could not write the APT key $keyring"
        return 1
    fi
}
fi

if ! declare -F common_sshd_effective_mismatches >/dev/null; then
# common_sshd_effective_mismatches <"keyword value">...: prints "keyword: expected <value>,
# effective <values>" for each pair that `sshd -T` does not show. Keywords are lower case, as
# sshd -T prints them; a keyword that takes several values (allowusers, port) matches when one of
# them is the expected one. Match blocks are not applied. Returns 0 when every pair matches, 1 on
# a mismatch and 2 when sshd -T fails.
common_sshd_effective_mismatches() {
    local effective pair keyword actual rc=0

    effective="$(sshd -T 2>/dev/null)" || return 2
    for pair in "$@"; do
        grep -qxF -- "$pair" <<<"$effective" && continue
        keyword="${pair%% *}"
        actual="$(awk -v k="$keyword" '$1 == k { sub(/^[^ ]+ /, ""); v = v (v == "" ? "" : ", ") $0 } END { print v }' <<<"$effective")"
        printf '%s: expected %s, effective %s\n' "$keyword" "${pair#* }" "${actual:-none}"
        rc=1
    done
    return "$rc"
}
# common_sshd_legacy_dropin_is_ours <file>: <file> is a hardening drop-in that an earlier version
# of these scripts wrote under a 99-*.conf name: it starts with the VPS or Amnezia header, or it is
# exactly the four lines of the mini-PC. An operator's file with the same name is not ours.
common_sshd_legacy_dropin_is_ours() {
    local file="${1:-}"
    local lines=()

    [ -f "$file" ] && mapfile -t lines < "$file" 2>/dev/null || return 1
    case "${lines[0]:-}" in
        "# SSH Hardening - VPS Optimization" | "# Minimal Amnezia host SSH baseline") return 0 ;;
    esac
    [ "${#lines[@]}" -eq 4 ] && [ "${lines[0]}" = "PermitRootLogin no" ] &&
        [ "${lines[1]}" = "PasswordAuthentication no" ] && [ "${lines[2]}" = "PubkeyAuthentication yes" ] &&
        [[ "${lines[3]}" =~ ^AllowUsers\ [^[:space:]]+$ ]]
}
fi

if ! declare -F common_render_fish_config >/dev/null; then
# common_render_starship_config: Starship prompt of the Noctalia LightGray terminal profile
# (palette "noctalia", add_newline = false, symbols from the nerd-font-symbols preset).
common_render_starship_config() {
    cat <<'STARSHIP_EOF'
# optimize-debian terminal profile (Noctalia LightGray)
"$schema" = 'https://starship.rs/config-schema.json'
palette = "noctalia"
add_newline = false

[aws]
symbol = " "

[azure]
symbol = " "

[battery]
full_symbol = "󰁹 "
charging_symbol = "󰂄 "
discharging_symbol = "󰂃 "
unknown_symbol = "󰂑 "
empty_symbol = "󰂎 "

[buf]
symbol = " "

[bun]
symbol = " "

[c]
symbol = " "

[cpp]
symbol = " "

[cmake]
symbol = " "

[cobol]
symbol = " "

[conda]
symbol = " "

[container]
symbol = " "

[crystal]
symbol = " "

[dart]
symbol = " "

[deno]
symbol = " "

[direnv]
symbol = " "

[directory]
read_only = " 󰌾"

[docker_context]
symbol = " "

[dotnet]
symbol = " "

[elixir]
symbol = " "

[elm]
symbol = " "

[erlang]
symbol = " "

[fennel]
symbol = " "

[fortran]
symbol = " "

[fossil_branch]
symbol = " "

[gcloud]
symbol = "󱇶 "

[gleam]
symbol = " "

[git_branch]
symbol = " "

[git_commit]
tag_symbol = '  '

[golang]
symbol = " "

[gradle]
symbol = " "

[guix_shell]
symbol = " "

[haskell]
symbol = " "

[haxe]
symbol = " "

[helm]
symbol = " "

[hg_branch]
symbol = " "

[hostname]
ssh_symbol = " "

[java]
symbol = " "

[jj_bookmark]
symbol = " "

[julia]
symbol = " "

[kotlin]
symbol = " "

[kubernetes]
symbol = "󱃾 "

[lua]
symbol = " "

[maven]
symbol = " "

[memory_usage]
symbol = "󰍛 "

[meson]
symbol = "󰔷 "

[mojo]
symbol = "󰈸 "

[nats]
symbol = " "

[netns]
symbol = "󰛳 "

[nim]
symbol = " "

[nix_shell]
symbol = " "

[nodejs]
symbol = " "

[ocaml]
symbol = " "

[odin]
symbol = "󰟢 "

[opa]
symbol = " "

[openstack]
symbol = " "

[os.symbols]
AIX = " "
AlmaLinux = " "
Alpaquita = " "
Alpine = " "
ALTLinux = " "
Amazon = " "
Android = " "
AOSC = " "
Arch = " "
Artix = " "
Bazzite = " "
Bluefin = " "
CachyOS = " "
CentOS = " "
Debian = " "
DragonFly = " "
Elementary = " "
Emscripten = " "
EndeavourOS = " "
Fedora = " "
FreeBSD = " "
Garuda = " "
Gentoo = " "
HardenedBSD = "󰞌 "
Hurd = " "
Illumos = " "
InstantOS = " "
Ios = "󰀷 "
Kali = " "
KDENeon = " "
Linux = " "
Mabox = " "
Macos = " "
Manjaro = " "
Mariner = " "
MidnightBSD = " "
Mint = " "
NetBSD = " "
NixOS = " "
Nobara = " "
OpenBSD = " "
OpenCloudOS = " "
openEuler = " "
openSUSE = " "
OracleLinux = "󰺡 "
PikaOS = " "
Pop = " "
Raspbian = " "
Redhat = "󱄛 "
RedHatEnterprise = "󱄛 "
Redox = "󰀘 "
RockyLinux = " "
Solus = " "
SUSE = " "
Ubuntu = " "
Ultramarine = " "
Unknown = " "
Uos = " "
Void = " "
Windows = "󰍲 "
Zorin = " "

[package]
symbol = "󰏗 "

[perl]
symbol = " "

[php]
symbol = " "

[pijul_channel]
symbol = " "

[pixi]
symbol = "󰏗 "

[pulumi]
symbol = " "

[purescript]
symbol = " "

[python]
symbol = " "

[raku]
symbol = "󱖊 "

[red]
symbol = "󱍼 "

[rlang]
symbol = "󰟔 "

[ruby]
symbol = " "

[rust]
symbol = "󱘗 "

[scala]
symbol = " "

[shlvl]
symbol = "󰹍 "

[singularity]
symbol = " "

[solidity]
symbol = " "

[spack]
symbol = " "

[status]
symbol = " "

[sudo]
symbol = " "

[swift]
symbol = " "

[terraform]
symbol = " "

[vlang]
symbol = " "

[typst]
symbol = " "

[vagrant]
symbol = " "

[xmake]
symbol = " "

[zig]
symbol = " "

# >>> NOCTALIA STARSHIP PALETTE >>>
# Noctalia Starship Palette
# Generated by Noctalia - do not edit manually

[palettes.noctalia]
# Standard colors
blue      = "#9ab4de"
red       = "#e49b93"
green     = "#aed0a2"
yellow    = "#d9c39a"
cyan      = "#a6d7e0"
magenta   = "#c2aed8"
white     = "#d8dde1"
black     = "#202428"

# Extended palette (Catppuccin-compatible names)
rosewater = "#e6d5b2"
flamingo  = "#eab5ad"
pink      = "#d8c7e7"
mauve     = "#c2aed8"
maroon    = "#eab5ad"
peach     = "#e6d5b2"
teal      = "#a6d7e0"
sky       = "#bce1e7"
sapphire  = "#b4c7ea"
lavender  = "#d8c7e7"

# Text shades
text      = "#e6e8ea"
subtext1  = "#d8dde1"
subtext0  = "#767f87"

# Surface shades
overlay2  = "#767f87"
overlay1  = "#767f87"
overlay0  = "#202428"
surface2  = "#202428"
surface1  = "#202428"
surface0  = "#101214"
base      = "#101214"
mantle    = "#101214"
crust     = "#101214"
# <<< NOCTALIA STARSHIP PALETTE <<<
STARSHIP_EOF
}

# common_render_kitty_config: kitty.conf of the Noctalia LightGray terminal profile.
common_render_kitty_config() {
    cat <<'KITTY_EOF'
# optimize-debian terminal profile (Noctalia LightGray)
include themes/noctalia.conf

shell /usr/bin/fish

background_opacity 1.0

font_family JetBrainsMono Nerd Font Mono

# Layout, ergonomics and 144 Hz rendering (LightGray square aesthetic).
# Omitted to avoid unknown-key warnings: cursor_trail is missing in Debian 12 kitty 0.26.5, cursor_trail_color in Debian 12/13 (0.26.5/0.41.1).
window_padding_width 8
enable_audio_bell no
scrollback_lines 20000
confirm_os_window_close 0
url_style straight
repaint_delay 6
sync_to_monitor yes

tab_bar_edge bottom
tab_bar_style separator
tab_separator " │ "
KITTY_EOF
}

# common_render_kitty_theme: Noctalia LightGray kitty color theme.
common_render_kitty_theme() {
    cat <<'KITTY_THEME_EOF'
# optimize-debian terminal profile (Noctalia LightGray)
color0 #202428
color1 #e49b93
color2 #aed0a2
color3 #d9c39a
color4 #9ab4de
color5 #c2aed8
color6 #a6d7e0
color7 #d8dde1
color8 #767f87
color9 #eab5ad
color10 #c4e0ba
color11 #e6d5b2
color12 #b4c7ea
color13 #d8c7e7
color14 #bce1e7
color15 #ffffff

cursor                #c9ced3
cursor_text_color     #121416
background            #101214
foreground            #e6e8ea
selection_foreground  #121416
selection_background  #c9ced3
active_border_color   #c9ced3
inactive_border_color #1a1d20
url_color             #c9ced3

active_tab_foreground   #121416
active_tab_background   #c9ced3
inactive_tab_foreground #aeb4ba
inactive_tab_background #1a1d20
KITTY_THEME_EOF
}

# common_render_fontconfig: fontconfig aliases of the Noctalia LightGray terminal profile.
common_render_fontconfig() {
    cat <<'FONTCONFIG_EOF'
<?xml version="1.0"?>
<!-- optimize-debian terminal profile (Noctalia LightGray) -->
<!DOCTYPE fontconfig SYSTEM "urn:fontconfig:fonts.dtd">
<fontconfig>
  <!-- Unified typography: Adwaita Sans for UI, JetBrains Mono for monospace, Noto Color Emoji fallback. -->
  <alias>
    <family>sans-serif</family>
    <prefer>
      <family>Adwaita Sans</family>
      <family>Noto Sans</family>
      <family>Noto Color Emoji</family>
    </prefer>
  </alias>
  <alias>
    <family>monospace</family>
    <prefer>
      <family>JetBrains Mono</family>
      <family>Noto Sans Mono</family>
      <family>Noto Color Emoji</family>
    </prefer>
  </alias>
</fontconfig>
FONTCONFIG_EOF
}

# common_render_atuin_config: local-only history settings of the Noctalia terminal profile.
common_render_atuin_config() {
    cat <<'ATUIN_EOF'
# optimize-debian terminal profile (Noctalia LightGray)
# Local-only SQLite shell history (no cloud sync).
auto_sync = false
update_check = false
style = "compact"
inline_height = 16
enter_accept = true
filter_mode_shell_up_key_binding = "directory"
ATUIN_EOF
}

# common_render_fish_config <vps|mini|wsl2>: ~/.config/fish/config.fish of a profile.
common_render_fish_config() {
    local profile="${1:-}"

    case "$profile" in
        vps) printf '%s\n' '# ~/.config/fish/config.fish' ;;
        mini) printf '%s\n' '# ~/.config/fish/config.fish - Mini PC Media/Home Server' ;;
        wsl2) printf '%s\n' '# ~/.config/fish/config.fish - WSL2 Optimized Configuration' ;;
        *) return 1 ;;
    esac
    cat <<'FISH_EOF'
set -g fish_greeting ""
FISH_EOF
    if [ "$profile" = wsl2 ]; then
        cat <<'FISH_EOF'

# WSL2 Environment Variables
set -gx EDITOR code
set -gx VISUAL code
set -gx BROWSER "/mnt/c/Windows/System32/cmd.exe /c start"
set -gx DISPLAY ":0"
FISH_EOF
    fi
    cat <<'FISH_EOF'

# Environment & Paths
if test -d /usr/local/go/bin
    fish_add_path /usr/local/go/bin
end
if test -d $HOME/go/bin
    fish_add_path $HOME/go/bin
end
FISH_EOF
    if [ "$profile" = wsl2 ]; then
        cat <<'FISH_EOF'
if test -d /usr/local/cuda
    set -gx CUDA_HOME /usr/local/cuda
    fish_add_path /usr/local/cuda/bin
    if test -d /usr/local/cuda/lib64
        set -gx LD_LIBRARY_PATH /usr/local/cuda/lib64 $LD_LIBRARY_PATH
    end
end
FISH_EOF
    fi
    cat <<'FISH_EOF'
if test -d /usr/sbin
    fish_add_path /usr/sbin
end
FISH_EOF
    if [ "$profile" = wsl2 ]; then
        cat <<'FISH_EOF'
if test -d /mnt/c/Windows/System32
    fish_add_path /mnt/c/Windows/System32
end
FISH_EOF
    fi
    cat <<'FISH_EOF'

# Fast Node Manager (fnm) hook
FISH_EOF
    cat <<'FISH_EOF'
if test -d "$HOME/.local/share/fnm"
    set -gx FNM_PATH "$HOME/.local/share/fnm"
    fish_add_path -g "$FNM_PATH"
end
FISH_EOF
    cat <<'FISH_EOF'
if command -v fnm >/dev/null 2>&1
    fnm env --use-on-cd --shell fish | source
end

# System Aliases
alias ll="ls -alFh"
alias la="ls -A"
alias l="ls -CF"
alias cls="clear"
alias c="clear"
alias h="history"
alias ..="cd .."
alias ...="cd ../.."
alias ....="cd ../../.."
alias .....="cd ../../../.."

# System Monitoring Aliases
alias meminfo="free -h"
alias cpuinfo="lscpu"
alias diskinfo="df -h"
alias ports="ss -tulpn"
alias psa="ps aux"
FISH_EOF
    if [ "$profile" = mini ]; then
        cat <<'FISH_EOF'

# Hardware Monitoring (GPU & Sensors)
alias gpuinfo="vainfo 2>/dev/null || intel_gpu_top"
alias temp="sensors"
FISH_EOF
    fi
    if [ "$profile" = wsl2 ]; then
        cat <<'FISH_EOF'
alias psg="ps aux | grep"
FISH_EOF
    fi
    cat <<'FISH_EOF'

# Package Management Aliases
alias update="sudo apt update && sudo apt upgrade -y"
alias install="sudo apt install"
alias remove="sudo apt remove"
alias search="apt search"
alias autoremove="sudo apt autoremove -y"

# Docker Aliases
alias d="docker"
alias dc="docker compose"
alias dps="docker ps"
alias dpsa="docker ps -a"
alias di="docker images"
alias dcu="docker compose up -d"
alias dcd="docker compose down"
alias dcl="docker compose logs -f"
alias dex="docker exec -it"
alias drm="docker rm"
alias drmi="docker rmi"
alias dprune="docker system prune -af"

# Git Aliases
alias g="git"
alias gs="git status"
alias gst="git status"
alias ga="git add"
alias gaa="git add --all"
alias gc="git commit"
alias gcm="git commit -m"
alias gca="git commit -a"
FISH_EOF
    if [ "$profile" = wsl2 ]; then
        cat <<'FISH_EOF'
alias gcam="git commit -am"
FISH_EOF
    fi
    cat <<'FISH_EOF'
alias gp="git pull"
alias gP="git push"
FISH_EOF
    if [ "$profile" = wsl2 ]; then
        cat <<'FISH_EOF'
alias gpo="git push origin"
FISH_EOF
    fi
    cat <<'FISH_EOF'
alias gl="git log --oneline --graph --decorate"
alias gd="git diff"
FISH_EOF
    if [ "$profile" = wsl2 ]; then
        cat <<'FISH_EOF'
alias gb="git branch"
alias gco="git checkout"
alias gcb="git checkout -b"

# WSL2 Helper Functions
function explorer
    if test (count $argv) -gt 0
        explorer.exe (wslpath -w "$argv[1]")
    else
        explorer.exe (wslpath -w ".")
    end
end

function cmd
    cmd.exe /c "$argv"
end

function powershell
    powershell.exe -Command "$argv"
end

function wslperf
    echo "=== WSL Performance ==="
    echo "Memory: "(free -h | grep '^Mem:' | awk '{print $3"/"$2}')
    echo "CPU: "(top -bn1 | grep 'Cpu(s):' | awk '{print $2}' | cut -d'%' -f1)"%"
    echo "Disk: "(df -h / | tail -1 | awk '{print $3"/"$2" ("$5")"}')
end

function mkcd
    mkdir -p "$argv[1]"; and cd "$argv[1]"
end
FISH_EOF
    fi
    cat <<'FISH_EOF'

# Interactive visual profile (Noctalia LightGray)
if status is-interactive
    if command -v starship >/dev/null 2>&1
        starship init fish | source
    end
    if command -v fzf >/dev/null 2>&1
        fzf --fish 2>/dev/null | source
    end
    if command -v zoxide >/dev/null 2>&1
        zoxide init fish | source
    end
    if command -v atuin >/dev/null 2>&1
        atuin init fish --disable-up-arrow | source
    end
    if command -v direnv >/dev/null 2>&1
        direnv hook fish | source
    end
    if command -v eza >/dev/null 2>&1
        abbr -a -- ll 'eza -la --icons --git'
        abbr -a -- lt 'eza --tree --level=2 --icons'
    end
    if command -v lazygit >/dev/null 2>&1
        abbr -a -- lg lazygit
    end
end
FISH_EOF
}

# common_render_bashrc <vps|mini|wsl2>: ~/.bashrc of a profile. It starts the interactive Fish
# session, so the Fish step does not write ~/.bashrc itself.
common_render_bashrc() {
    local profile="${1:-}"

    case "$profile" in
        vps) printf '%s\n' '# VPS Optimized Bash Configuration' ;;
        mini) printf '%s\n' '# Mini PC Optimized Bash Configuration' ;;
        wsl2) printf '%s\n' '# WSL2 Optimized Bash Configuration' ;;
        *) return 1 ;;
    esac
    cat <<'BASHRC'

# Auto-switch to Fish for interactive sessions only
# Non-interactive SSH commands, cron, scp/rsync stay in standard Bash
if [[ $- == *i* ]] && [ -z "${SSH_ORIGINAL_COMMAND:-}" ] && command -v fish >/dev/null 2>&1; then
    exec fish
fi

# ============================================
# Shell Options
# ============================================

# History configuration
HISTSIZE=50000
HISTFILESIZE=100000
HISTCONTROL=ignoreboth:erasedups
HISTTIMEFORMAT="%F %T "
shopt -s histappend

# Navigation and behavior
shopt -s autocd           # cd to directory just by typing its name
shopt -s cdspell          # autocorrect typos in path names when using cd
shopt -s dirspell         # autocorrect typos in directory names during completion
shopt -s globstar         # ** recursive glob
shopt -s checkwinsize     # update LINES and COLUMNS after each command
shopt -s nocaseglob       # case-insensitive globbing

# Completion options
shopt -s no_empty_cmd_completion

# ============================================
# Bash Completion
# ============================================

if [ -f /usr/share/bash-completion/bash_completion ]; then
    . /usr/share/bash-completion/bash_completion
elif [ -f /etc/bash_completion ]; then
    . /etc/bash_completion
fi

# ============================================
# Environment Variables
# ============================================

BASHRC
    if [ "$profile" = wsl2 ]; then
        cat <<'BASHRC'
# WSL2-specific environment variables
export EDITOR='code'
export VISUAL='code'
export BROWSER="/mnt/c/Windows/System32/cmd.exe /c start"
export DISPLAY=":0"
BASHRC
    fi
    if [ "$profile" = vps ] || [ "$profile" = mini ]; then
        cat <<'BASHRC'
export EDITOR='vim'
export VISUAL='vim'
export PAGER='less'
BASHRC
    fi
    cat <<'BASHRC'

BASHRC
    if [ "$profile" = wsl2 ]; then
        cat <<'BASHRC'
# Path optimization for WSL
export PATH="/usr/local/bin:/usr/bin:$PATH"
BASHRC
    fi
    if [ "$profile" = vps ] || [ "$profile" = mini ]; then
        cat <<'BASHRC'
# Path optimization
export PATH="/usr/local/bin:/usr/bin:/usr/sbin:/sbin:$PATH"
BASHRC
    fi
    cat <<'BASHRC'

# ============================================
# Prompt Configuration
# ============================================

# Colors for prompt
if [ -x /usr/bin/tput ] && tput setaf 1 >&/dev/null; then
    # We have color support
    PS1='\[\033[01;32m\]\u@\h\[\033[00m\]:\[\033[01;34m\]\w\[\033[00m\]\$ '
else
    PS1='\u@\h:\w\$ '
fi

# If Starship is installed, use it
if command -v starship >/dev/null 2>&1; then
    eval "$(starship init bash)"
fi

# ============================================
# Docker Aliases
# ============================================

alias d='docker'
alias dc='docker compose'
alias dps='docker ps'
alias dpsa='docker ps -a'
alias di='docker images'
alias dcu='docker compose up -d'
alias dcd='docker compose down'
alias dcl='docker compose logs -f'
alias dex='docker exec -it'
alias drm='docker rm'
alias drmi='docker rmi'
alias dprune='docker system prune -af'

# ============================================
# Git Aliases
# ============================================

alias g='git'
alias gs='git status'
alias gst='git status'
alias ga='git add'
alias gaa='git add --all'
alias gc='git commit'
alias gcm='git commit -m'
alias gca='git commit -a'
alias gcam='git commit -am'
alias gp='git pull'
alias gP='git push'
alias gpo='git push origin'
alias gl='git log --oneline --graph --decorate'
alias gd='git diff'
alias gb='git branch'
alias gco='git checkout'
alias gcb='git checkout -b'

# ============================================
# System Aliases
# ============================================

alias ll='ls -alFh'
alias la='ls -A'
alias l='ls -CF'
alias cls='clear'
alias c='clear'
alias h='history'
alias ..='cd ..'
alias ...='cd ../..'
alias ....='cd ../../..'
alias .....='cd ../../../..'

# System monitoring
alias meminfo='free -h'
alias cpuinfo='lscpu'
alias diskinfo='df -h'
alias ports='ss -tulpn'
alias psa='ps aux'
alias psg='ps aux | grep'

# Package management
alias update='sudo apt update && sudo apt upgrade -y'
alias install='sudo apt install'
alias remove='sudo apt remove'
alias search='apt search'
alias autoremove='sudo apt autoremove -y'

# Safety aliases
alias rm='rm -i'
alias cp='cp -i'
alias mv='mv -i'
alias mkdir='mkdir -pv'

# ============================================
BASHRC
    if [ "$profile" = wsl2 ]; then
        cat <<'BASHRC'
# WSL2-specific Functions
# ============================================

explorer() {
    if [ -z "$1" ]; then
        explorer.exe .
    else
        explorer.exe "$(wslpath -w "$1")"
    fi
}

cmd() {
    cmd.exe /c "$*"
}

powershell() {
    powershell.exe -Command "$*"
}

wslperf() {
    echo "=== WSL Performance ==="
    echo "Memory: $(free -h | grep '^Mem:' | awk '{print $3"/"$2}')"
    echo "CPU: $(top -bn1 | grep 'Cpu(s):' | awk '{print $2}' | cut -d'%' -f1)%"
    echo "Disk: $(df -h / | tail -1 | awk '{print $3"/"$2" ("$5")"}')"
}

# ============================================
BASHRC
    fi
    cat <<'BASHRC'
# Useful Functions
# ============================================

mkcd() {
    mkdir -p "$1" && cd "$1"
}

extract() {
    if [ -f "$1" ]; then
        case "$1" in
            *.tar.bz2)   tar xjf "$1"     ;;
            *.tar.gz)    tar xzf "$1"     ;;
            *.bz2)       bunzip2 "$1"     ;;
            *.rar)       unrar e "$1"     ;;
            *.gz)        gunzip "$1"      ;;
            *.tar)       tar xf "$1"      ;;
            *.tbz2)      tar xjf "$1"     ;;
            *.tgz)       tar xzf "$1"     ;;
            *.zip)       unzip "$1"       ;;
            *.Z)         uncompress "$1"  ;;
            *.7z)        7z x "$1"        ;;
            *)           echo "'$1' cannot be extracted via extract()" ;;
        esac
    else
        echo "'$1' is not a valid file"
    fi
}

# ============================================
# fnm (Fast Node Manager)
# ============================================

export FNM_PATH="$HOME/.local/share/fnm"
export PATH="$FNM_PATH:$PATH"
if [ -z "${XDG_RUNTIME_DIR:-}" ]; then
    export XDG_RUNTIME_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/fnm-runtime"
    mkdir -p "$XDG_RUNTIME_DIR"
    chmod 700 "$XDG_RUNTIME_DIR" 2>/dev/null || true
fi
if command -v fnm >/dev/null 2>&1; then
    eval "$(fnm env --use-on-cd --shell bash)"
fi

# ============================================
BASHRC
    if [ "$profile" = vps ] || [ "$profile" = mini ]; then
        cat <<'BASHRC'
# Go Configuration
# ============================================

export GOROOT=/usr/local/go
export GOPATH=$HOME/go
export PATH=$GOROOT/bin:$GOPATH/bin:$PATH

# ============================================
BASHRC
    fi
    cat <<'BASHRC'
# Additional Settings
# ============================================

# Enable color support for ls and grep
if [ -x /usr/bin/dircolors ]; then
    test -r ~/.dircolors && eval "$(dircolors -b ~/.dircolors)" || eval "$(dircolors -b)"
    alias ls='ls --color=auto'
    alias grep='grep --color=auto'
    alias fgrep='fgrep --color=auto'
    alias egrep='egrep --color=auto'
fi

# Improved less
export LESS='-R -F -X'
export LESSOPEN='| /usr/bin/lesspipe %s 2>&-'
BASHRC
    if [ "$profile" = wsl2 ]; then
        cat <<'BASHRC'

# ============================================
# Welcome Message (optional)
# ============================================

# Uncomment to show system info on login
# if [ -t 0 ]; then
#     echo "Welcome to WSL2 - $(lsb_release -d | cut -f2)"
#     echo "$(uname -r)"
# fi
BASHRC
    fi
}

# common_ensure_user_dir <user> <dir>: creates <dir> when missing and gives it to <user>.
common_ensure_user_dir() {
    local user="${1:-}" dir="${2:-}"

    [ -n "$user" ] && [ -n "$dir" ] || return 1
    if ! common_reject_symlink_path "$dir"; then
        warn "Refusing to use a directory path with a symlink: $dir"
        return 1
    fi
    if [ ! -d "$dir" ]; then
        install -d -m 0755 "$dir" || return 1
        if [ "$user" != root ]; then
            chown "$user:" "$dir" 2>/dev/null || true
        fi
    fi
}

# common_write_user_config <user> <file> <content> <owned-marker>: writes <content> atomically
# as <user>, skipping an identical file. An existing foreign file is copied first to a new
# <file>.backup.<time>.<suffix> with the original owner and mode; a symlink is replaced, not followed.
common_write_user_config() {
    local user="${1:-}" target="${2:-}" content="${3:-}" marker="${4:-}"
    local dir base tmp head_lines="" backup_tmp=""

    [ -n "$user" ] && [ -n "$target" ] || return 1
    dir="$(dirname "$target")"
    base="$(basename "$target")"
    common_ensure_user_dir "$user" "$dir" || return 1
    tmp="$(mktemp "$dir/.$base.XXXXXX")" || return 1
    if ! printf '%s\n' "$content" >"$tmp"; then
        rm -f "$tmp"
        return 1
    fi
    chmod 0644 "$tmp" 2>/dev/null || true
    if [ "$user" != root ]; then
        chown "$user:" "$tmp" 2>/dev/null || true
    fi
    if [ -f "$target" ] && [ ! -L "$target" ] && cmp -s "$tmp" "$target"; then
        rm -f "$tmp"
        return 0
    fi
    if [ -f "$target" ] && [ ! -L "$target" ]; then
        head_lines="$(head -n 3 "$target" 2>/dev/null || true)"
        if [ -z "$marker" ] || ! grep -Eq -- "$marker" <<<"$head_lines"; then
            if ! backup_tmp="$(mktemp "$target.backup.$(date +%Y%m%d_%H%M%S).XXXXXX")"; then
                rm -f "$tmp"
                warn "Could not back up the existing $base of $user; it is left as it is"
                return 1
            fi
            if ! cat "$target" >"$backup_tmp"; then
                rm -f "$backup_tmp" "$tmp"
                warn "Could not back up the existing $base of $user; it is left as it is"
                return 1
            fi
            chown --reference="$target" "$backup_tmp" 2>/dev/null || true
            chmod --reference="$target" "$backup_tmp" 2>/dev/null || true
            log "Backed up existing $base for $user to $backup_tmp"
        fi
    fi
    if ! mv -fT "$tmp" "$target"; then
        rm -f "$tmp"
        return 1
    fi
}

# common_setup_terminal_profile <user> <home>: writes the Noctalia LightGray terminal profile
# files (Starship, kitty config and theme, fontconfig, atuin) into <home>/.config.
common_setup_terminal_profile() {
    local user="${1:-}" home="${2:-}"
    local starship kitty theme fonts atuin

    if [ -z "$home" ] || [ ! -d "$home" ]; then
        warn "Home directory ${home:-(none)} of $user is missing; its terminal profile is skipped"
        return 1
    fi
    starship="$(common_render_starship_config)" || return 1
    kitty="$(common_render_kitty_config)" || return 1
    theme="$(common_render_kitty_theme)" || return 1
    fonts="$(common_render_fontconfig)" || return 1
    atuin="$(common_render_atuin_config)" || return 1

    common_ensure_user_dir "$user" "$home/.config" || return 1
    common_write_user_config "$user" "$home/.config/starship.toml" "$starship" '^# optimize-debian terminal profile' || return 1
    common_ensure_user_dir "$user" "$home/.config/kitty" || return 1
    common_ensure_user_dir "$user" "$home/.config/kitty/themes" || return 1
    common_write_user_config "$user" "$home/.config/kitty/kitty.conf" "$kitty" '^# optimize-debian terminal profile' || return 1
    common_write_user_config "$user" "$home/.config/kitty/themes/noctalia.conf" "$theme" '^# optimize-debian terminal profile' || return 1
    common_ensure_user_dir "$user" "$home/.config/fontconfig" || return 1
    common_write_user_config "$user" "$home/.config/fontconfig/fonts.conf" "$fonts" 'optimize-debian terminal profile' || return 1
    common_ensure_user_dir "$user" "$home/.config/atuin" || return 1
    common_write_user_config "$user" "$home/.config/atuin/config.toml" "$atuin" '^# optimize-debian terminal profile' || return 1
}

# common_setup_fish <user> <home> <profile>: Fish config of the Noctalia LightGray terminal
# profile in <home>/.config, owned by <user>, plus the shared terminal profile files. ~/.bashrc,
# which starts Fish for interactive sessions, is written by common_setup_bashrc. Returns 1
# without touching anything when <home> is missing: root does not create a user's home here.
common_setup_fish() {
    local user="${1:-}" home="${2:-}" profile="${3:-}"
    local config

    if [ -z "$home" ] || [ ! -d "$home" ]; then
        warn "Home directory ${home:-(none)} of $user is missing; its Fish configuration is skipped"
        return 1
    fi
    config="$(common_render_fish_config "$profile")" || return 1

    common_ensure_user_dir "$user" "$home/.config" || return 1
    common_ensure_user_dir "$user" "$home/.config/fish" || return 1
    common_write_user_config "$user" "$home/.config/fish/config.fish" "$config" '^# ~/.config/fish/config\.fish' || return 1
    common_setup_terminal_profile "$user" "$home" || return 1
}

# common_setup_bashrc <user> <home> <profile>: the profile's ~/.bashrc, owned by <user>. A .bashrc
# that none of the profiles wrote is copied first, with its owner and mode, to a new file
# .bashrc.backup.<time>.<suffix> (mktemp: a name prepared in the user's home is not followed), so
# a repeated run makes no new copy. Returns 1 without touching anything when <home> is missing.
common_setup_bashrc() {
    local user="${1:-}" home="${2:-}" profile="${3:-}"
    local bashrc="${2:-}/.bashrc"
    local config backup tmp

    if [ -z "$home" ] || [ ! -d "$home" ]; then
        warn "Home directory ${home:-(none)} of $user is missing; its Bash configuration is skipped"
        return 1
    fi
    if ! common_reject_symlink_path "$home"; then
        warn "Refusing to write .bashrc for $user through a symlinked home path: $home"
        return 1
    fi
    config="$(common_render_bashrc "$profile")" || return 1
    tmp="$(mktemp "$home/.bashrc.XXXXXX")" || return 1
    if ! printf '%s\n' "$config" > "$tmp"; then
        rm -f "$tmp"
        return 1
    fi
    if [ -f "$bashrc" ] && [ ! -L "$bashrc" ]; then
        chmod --reference="$bashrc" "$tmp" 2>/dev/null || true
    else
        chmod 0644 "$tmp" 2>/dev/null || true
    fi
    if [ "$user" != root ]; then
        chown "$user:" "$tmp" 2>/dev/null || true
    fi
    if [ -f "$bashrc" ] && [ ! -L "$bashrc" ] && cmp -s "$tmp" "$bashrc"; then
        rm -f "$tmp"
        return 0
    fi
    if [ -f "$bashrc" ] && [ ! -L "$bashrc" ] && ! grep -qE '^# (VPS|Mini PC|WSL2) Optimized Bash Configuration$' <<<"$(head -n 1 "$bashrc")"; then
        # Without a copy the user's own .bashrc is not replaced.
        if ! backup="$(mktemp "$bashrc.backup.$(date +%Y%m%d_%H%M%S).XXXXXX")"; then
            rm -f "$tmp"
            warn "Could not back up the existing .bashrc of $user; it is left as it is"
            return 1
        fi
        if ! cat "$bashrc" > "$backup"; then
            rm -f "$backup" "$tmp"
            warn "Could not back up the existing .bashrc of $user; it is left as it is"
            return 1
        fi
        chown --reference="$bashrc" "$backup" 2>/dev/null || true
        chmod --reference="$bashrc" "$backup" 2>/dev/null || true
        log "Backed up existing .bashrc for $user to $backup"
    fi
    if ! mv -fT "$tmp" "$bashrc"; then
        rm -f "$tmp"
        return 1
    fi
}

# Third-party downloads pinned in the repository: "<url> <sha256>" of <tool> for a Debian
# architecture (dpkg --print-architecture). The sums come from the projects' published
# checksums (fnm publishes none: computed from the release asset); a new version needs new
# sums. Returns 1 when <tool> has no pin for the architecture.
common_pinned_download() {
    case "${1:-}:${2:-}" in
        starship:amd64) printf '%s %s\n' https://github.com/starship/starship/releases/download/v1.28.1/starship-x86_64-unknown-linux-gnu.tar.gz 8bff47a7f67f38cd540eb2de91e7a9664b23653de6721484e248e86aa948a0b0 ;;
        starship:arm64) printf '%s %s\n' https://github.com/starship/starship/releases/download/v1.28.1/starship-aarch64-unknown-linux-musl.tar.gz d75976c3c9dc52da148657e7615ac04f7aa93ae0c87e5c67cd938e252812bdb4 ;;
        fnm:amd64) printf '%s %s\n' https://github.com/Schniz/fnm/releases/download/v1.39.0/fnm-linux.zip 7807664f39d39fc518da1c35ba0181e4b3267603c4b1dedeb4b5fc6ae440a224 ;;
        fnm:arm64) printf '%s %s\n' https://github.com/Schniz/fnm/releases/download/v1.39.0/fnm-arm64.zip 4eaff58b2c5bf30d0934027572dd0b5bbb60d2a1af309230b53662d4b1d45599 ;;
        go:amd64) printf '%s %s\n' https://dl.google.com/go/go1.27.5.linux-amd64.tar.gz 174b28eaedab04ef98bf14ee72d24122d14f66fcde618c76028b61d9f88fff91 ;;
        go:arm64) printf '%s %s\n' https://dl.google.com/go/go1.27.5.linux-arm64.tar.gz 6646f0fca41f88090aef3ebbfc2b93a80b33c329f16f8a140302809eea0ebbdb ;;
        nerd-font-jetbrains-mono:amd64|nerd-font-jetbrains-mono:arm64) printf '%s %s\n' https://github.com/ryanoasis/nerd-fonts/releases/download/v3.5.1/JetBrainsMono.tar.xz 04d5e8f903693f9dd13e16f867e994834e681eb3c72c0d337a770dcda09010cf ;;
        cuda-keyring-debian12:amd64) printf '%s %s\n' https://developer.download.nvidia.com/compute/cuda/repos/debian12/x86_64/cuda-keyring_1.1-1_all.deb e7f219eab6fe4819cdb5c15b98233dc3420302d9c00883219cd3d896857cf48d ;;
        cuda-keyring-debian13:amd64) printf '%s %s\n' https://developer.download.nvidia.com/compute/cuda/repos/debian13/x86_64/cuda-keyring_1.1-1_all.deb d0d4ef986a44400f9db33c600ef33a985175e7cc63d805a10e1839c7a1e78f5f ;;
        *) return 1 ;;
    esac
}

# common_fetch_verified <url> <sha256> <file>: downloads <url> into a fresh directory next to
# <file> and moves it there only when its SHA-256 is <sha256>: a partial or substituted download
# never reaches <file>, and a large download does not fill a RAM-backed /tmp.
common_fetch_verified() {
    local url="${1:-}" expected="${2:-}" dest="${3:-}"
    local tmp_dir actual

    if [ -z "$url" ] || [ -z "$dest" ] || ! [[ "$expected" =~ ^[0-9a-f]{64}$ ]]; then
        error "A download needs a URL, a SHA-256 and a target file"
        return 1
    fi
    common_temp_dir tmp_dir "$(dirname "$dest")" || return 1
    if ! common_download "$url" "$tmp_dir/download"; then
        rm -rf "$tmp_dir"
        warn "Download failed: $url"
        return 1
    fi
    actual="$(sha256sum "$tmp_dir/download" | awk '{print $1}')"
    if [ "$actual" != "$expected" ]; then
        rm -rf "$tmp_dir"
        error "Checksum mismatch for $url: expected $expected, got ${actual:-nothing}"
        return 1
    fi
    if ! mv -fT "$tmp_dir/download" "$dest"; then
        rm -rf "$tmp_dir"
        error "Could not move the download of $url to $dest"
        return 1
    fi
    rm -rf "$tmp_dir"
}

# common_fetch_pinned <tool> <file>: common_fetch_verified with the pin of <tool> for this
# machine's architecture.
common_fetch_pinned() {
    local tool="${1:-}" dest="${2:-}"
    local arch pin url sum

    arch="$(dpkg --print-architecture 2>/dev/null)" || arch=""
    if ! pin="$(common_pinned_download "$tool" "$arch")"; then
        warn "No pinned $tool release for architecture ${arch:-unknown}"
        return 1
    fi
    read -r url sum <<<"$pin"
    common_fetch_verified "$url" "$sum" "$dest"
}

# common_fetch_pinned_binary <tool> <dir>: the <tool> binary from its pinned release archive
# (.tar.gz or .zip), checked and extracted to <dir>/<tool> with mode 755.
common_fetch_pinned_binary() {
    local tool="${1:-}" dir="${2:-}"
    local archive="$2/$1.download"
    local status=0

    common_fetch_pinned "$tool" "$archive" || return 1
    case "$(common_pinned_download "$tool" "$(dpkg --print-architecture 2>/dev/null)")" in
        *.zip\ *) unzip -q -o "$archive" "$tool" -d "$dir" || status=1 ;;
        *.tar.gz\ *) tar -xzf "$archive" -C "$dir" "$tool" || status=1 ;;
        *) status=1 ;;
    esac
    rm -f "$archive"
    if [ "$status" -ne 0 ] || ! chmod 755 "$dir/$tool"; then
        error "Could not extract $tool from its release archive"
        return 1
    fi
}

# common_install_starship: the Debian package when the release has one (Debian 13), otherwise
# the pinned release binary in /usr/local/bin. Returns 1 when starship could not be installed.
common_install_starship() {
    local bin="${COMMON_STARSHIP_BIN:-/usr/local/bin/starship}"
    local tmp_dir install_dir tmp_bin current status=0

    if command -v starship >/dev/null 2>&1; then
        current="$(starship --version 2>/dev/null | awk 'NR == 1 { print $2 }')"
        if [ -n "$current" ] && [ "$(printf '%s\n%s\n' "$current" "1.28.1" | sort -V | head -n 1)" = "1.28.1" ]; then
            return 0
        fi
    fi
    common_temp_dir tmp_dir || return 1
    if ! common_fetch_pinned_binary starship "$tmp_dir"; then
        rm -rf "$tmp_dir"
        return 1
    fi
    install_dir="$(dirname "$bin")"
    if ! install -d -m 0755 "$install_dir" ||
        ! tmp_bin="$(mktemp "$install_dir/.starship.XXXXXX")" ||
        ! install -m 755 "$tmp_dir/starship" "$tmp_bin" ||
        ! mv -fT "$tmp_bin" "$bin"; then
        [ -z "${tmp_bin:-}" ] || rm -f "$tmp_bin"
        rm -rf "$tmp_dir"
        error "Could not install the pinned Starship release"
        return 1
    fi
    rm -rf "$tmp_dir"
    return "$status"
}

# common_install_nerd_font [dir]: installs the pinned JetBrainsMono Nerd Font v3.5.1
# (all weights) into <dir> (/usr/local/share/fonts/JetBrainsMonoNerd) and refreshes the font cache.
common_install_nerd_font() {
    local dest="${1:-${COMMON_NERD_FONT_DIR:-/usr/local/share/fonts/JetBrainsMonoNerd}}"
    local tmp_dir font font_name font_tmp marker marker_tmp status=0

    marker="$dest/.optimize-debian-nerd-font-3.5.1"
    if [ -f "$dest/JetBrainsMonoNerdFontMono-Regular.ttf" ] && [ -f "$marker" ]; then
        return 0
    fi
    common_temp_dir tmp_dir || return 1
    if ! common_fetch_pinned nerd-font-jetbrains-mono "$tmp_dir/JetBrainsMono.tar.xz" ||
        ! mkdir -p "$tmp_dir/fonts" ||
        ! tar -xJf "$tmp_dir/JetBrainsMono.tar.xz" -C "$tmp_dir/fonts"; then
        rm -rf "$tmp_dir"
        error "Could not download and unpack the pinned JetBrainsMono Nerd Font"
        return 1
    fi
    font="$(find "$tmp_dir/fonts" -maxdepth 1 -type f -name '*.ttf' -print -quit)"
    if [ -z "$font" ]; then
        rm -rf "$tmp_dir"
        error "The JetBrainsMono Nerd Font archive contains no TTF files"
        return 1
    fi
    if ! install -d -m 0755 "$dest"; then
        rm -rf "$tmp_dir"
        error "Could not create the font directory $dest"
        return 1
    fi
    # An old marker must not make a partially replaced set look complete.
    if ! rm -f "$marker"; then
        rm -rf "$tmp_dir"
        error "Could not reset the completion marker in $dest"
        return 1
    fi
    while IFS= read -r -d '' font; do
        font_name="$(basename "$font")"
        font_tmp=""
        if ! font_tmp="$(mktemp "$dest/.$font_name.XXXXXX")"; then
            status=1
            break
        fi
        if ! install -m 0644 "$font" "$font_tmp" || ! mv -fT "$font_tmp" "$dest/$font_name"; then
            rm -f "$font_tmp"
            status=1
            break
        fi
    done < <(find "$tmp_dir/fonts" -maxdepth 1 -type f -name '*.ttf' -print0)
    marker_tmp=""
    if [ "$status" -eq 0 ]; then
        if ! marker_tmp="$(mktemp "$dest/.nerd-font-marker.XXXXXX")" ||
            ! printf '%s\n' '3.5.1' > "$marker_tmp" ||
            ! chmod 0644 "$marker_tmp" ||
            ! mv -fT "$marker_tmp" "$marker"; then
            [ -z "$marker_tmp" ] || rm -f "$marker_tmp"
            status=1
        fi
    fi
    rm -rf "$tmp_dir"
    if [ "$status" -ne 0 ]; then
        error "Could not install the JetBrainsMono Nerd Font into $dest"
        return 1
    fi
    if command -v fc-cache >/dev/null 2>&1; then
        fc-cache -f >/dev/null 2>&1 || warn "fc-cache failed; reopen terminals after login"
    fi
}

# common_install_terminal_tools: optional CLI tools of the Noctalia terminal profile that are
# available in this Debian release (zoxide/direnv on both, eza/delta/lazygit/atuin on 13).
common_install_terminal_tools() {
    local tool tools=()

    for tool in zoxide direnv eza git-delta lazygit atuin duf; do
        if common_package_available "$tool"; then
            tools+=("$tool")
        fi
    done
    if [ ${#tools[@]} -gt 0 ]; then
        common_safe_install "${tools[@]}" || warn "Some optional terminal tools were not installed"
    fi
}
fi

TARGET_USER=""
ADDUSER_BIN="/usr/sbin/adduser"
# The hardening drop-in sorts before other drop-ins; earlier versions of the Amnezia profile
# wrote 00-amnezia-host-hardening.conf and 99-amnezia-host-hardening.conf.
SSH_HARDENING_DROPIN="/etc/ssh/sshd_config.d/00-vps-universal-hardening.conf"
SSHD_CONFIG_DIR="/etc/ssh"
SSHD_CONFIG_FILE="/etc/ssh/sshd_config"
SSHD_CONFIG_SEEN_FILES=()
SSH_ROLLBACK_ACTIVE=false
SSH_ROLLBACK_BACKUP=""
SSH_ROLLBACK_LEGACY_PAIRS=()
SSH_LEGACY_HARDENING_DROPINS=(
    "/etc/ssh/sshd_config.d/00-amnezia-host-hardening.conf"
    "/etc/ssh/sshd_config.d/99-amnezia-host-hardening.conf"
)
SYSCTL_CONF_FILE="/etc/sysctl.d/99-vps-universal.conf"
MODULES_LOAD_FILE="/etc/modules-load.d/99-vps-universal.conf"
SWAPFILE_PATH="/swapfile"
MEMINFO_FILE="/proc/meminfo"
FAIL2BAN_JAIL_FILE="/etc/fail2ban/jail.local"
FSTAB_FILE="/etc/fstab"
NFTABLES_CONF="/etc/nftables.conf"
UNATTENDED_UPGRADES_CONF="/etc/apt/apt.conf.d/50unattended-upgrades"
AUTO_UPGRADES_CONF="/etc/apt/apt.conf.d/20auto-upgrades"
JOURNALD_CONF="/etc/systemd/journald.conf.d/00-journal-size.conf"
DOCKER_KEYRING="/etc/apt/keyrings/docker.gpg"
DOCKER_SOURCES_FILE="/etc/apt/sources.list.d/docker.sources"
BACKPORTS_SOURCES_FILE="/etc/apt/sources.list.d/debian-backports.sources"

ASSUME_YES=false
CREATE_USER=false
SKIP_SWAP=false
SWAP_SIZE_GB=0
SWAP_SIZE_SET=false
SWAP_POLICY_MODE="skip"
SWAP_POLICY_SIZE_GB=0
INSTALL_DOCKER=false
INSTALL_KERNEL_BACKPORTS=false
INSTALL_JOURNALD_LIMIT=false
INSTALL_TERMINAL=false
ENABLE_TPROXY=false
FORWARD=false
FORWARD_IPV6=false
QDISC="fq"
SSH_PUBLIC_KEY=""
SSH_PUBLIC_KEY_FILE=""
SSH_PORT=22
ALLOW_TCP=()
ALLOW_UDP=()
ALLOW_ESP=false
PROFILES=()

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
BOLD='\033[1m'
NC='\033[0m'

SYMBOL_WARN="⚠"
SYMBOL_INFO="ℹ"

# APT helper settings are fixed here: a root shell's environment must not change them.
COMMON_APT_LOCK_TIMEOUT=300
COMMON_APT_UPDATE_RETRY_DELAY=10
COMMON_APT_UPDATE_ATTEMPTS=30
COMMON_APT_UPDATE_CHECK=""
COMMON_APT_INDEX_FRESH=0
COMMON_TEMP_DIRS=()

log_silent() {
    [ -n "${LOG_FILE:-}" ] || return 0
    local log_dir
    log_dir="$(dirname "$LOG_FILE" 2>/dev/null || echo "")"
    if [ -w "$LOG_FILE" ] || { [ ! -e "$LOG_FILE" ] && [ -n "$log_dir" ] && [ -w "$log_dir" ]; }; then
        mkdir -p "$log_dir" 2>/dev/null || return 0
        printf '[%s] %s\n' "$(date +'%Y-%m-%d %H:%M:%S')" "$1" >>"$LOG_FILE" 2>/dev/null || true
    fi
}

ui_clean_heading() {
    local text="$*"
    local marker

    for marker in \
        "${SYMBOL_WARN:-}" \
        "${SYMBOL_INFO:-}"; do
        [ -n "$marker" ] && text="${text//$marker/}"
    done

    text="${text#"${text%%[![:space:]]*}"}"
    text="${text%"${text##*[![:space:]]}"}"
    printf '%s\n' "$text"
}

ui_title() {
    local text

    text="$(ui_clean_heading "$*")"
    printf '\n%b+ %s%b\n' "$BLUE$BOLD" "$text" "$NC"
}

ui_message() {
    local color="$1"
    local label="$2"
    local message="$3"

    printf '  %b%-7s%b %s\n' "$color" "[$label]" "$NC" "$message"
}

log() {
    ui_message "$GREEN" "ok" "$1"
    log_silent "[OK] $1"
}

warn() {
    ui_message "$YELLOW" "warn" "$1"
    log_silent "[WARN] $1"
}

error() {
    ui_message "$RED" "error" "$1" >&2
    log_silent "[ERROR] $1"
}

info() {
    ui_message "$BLUE" "info" "$1"
    log_silent "[INFO] $1"
}

progress() {
    ui_message "$CYAN" ".." "$1"
    log_silent "[...] $1"
}

section() {
    local title

    title="$(ui_clean_heading "$*")"
    ui_title "$title"
    log_silent "========== $title =========="
}

usage() {
    cat <<USAGE
Usage: sudo bash optimize_vps_universal.sh
       sudo ./optimize_vps_universal.sh [options]

Version: ${SCRIPT_VERSION}

Universal clean Debian 12/13 VPN host baseline: operator, SSH hardening, unattended-upgrades,
Fail2Ban, adaptive sysctl (BBR + qdisc), nftables firewall, adaptive swap for RAM <= 2 GiB, and
optional Docker CE.
By default it does not install or configure VPN protocols (WireGuard, Xray, OpenVPN, IPsec),
a development stack, shell prompt customization, or maintenance helper scripts; pass
--terminal to enable the Noctalia LightGray terminal profile (Fish, Starship, fonts, configs).

Options:
  --user <name>                 Existing or new sudo operator (default: SUDO_USER; required as root)
  --create-user                 Create the target user if it does not exist
  --ssh-public-key <key>        Public key to merge into the operator authorized_keys
  --ssh-public-key-file <path>  File with one or more public keys to merge
  --ssh-port <port>             SSH service port for sshd, Fail2Ban and nftables (default: 22)
  --allow tcp:<port>            Allow an additional TCP port in nftables (repeatable)
  --allow udp:<port>            Allow an additional UDP port in nftables (repeatable)
  --profile <name>              Ports/forwarding preset; repeatable:
                                  wireguard (udp/51820 + forward/NAT)
                                  xray     (tcp/443)
                                  openvpn  (udp/1194 + forward/NAT)
                                  ipsec    (udp/500, udp/4500, ESP)
                                  docker   (forward/NAT for container networks)
  --forward                     Enable IPv4 forwarding and tunnel masquerading/NAT
  --forward-ipv6                Enable IPv6 forwarding (off by default)
  --tproxy                      Load nft_tproxy for manual TPROXY setups
  --qdisc <fq|fq_codel>         Queue discipline for BBR (default: fq)
  --kernel-backports            Debian 12: install kernel and headers from bookworm-backports
  --swap-size-gb <N>            Create /swapfile of N GiB (overrides the automatic policy)
  --skip-swap                   Do not create swap (compatibility alias for --no-swap)
  --no-swap                     Do not create swap
  --docker                      Install vanilla Docker CE and add the operator to docker group
  --journald-limit              Limit the systemd journal to 500M
  --terminal                    Install Fish + Starship and the Noctalia LightGray terminal profile
  --yes                         Run without confirmation
  --version                     Print the script version and exit
  --help, -h                    Show this help and exit

Without --profile or --allow only the SSH port is opened. Profiles define ports and forwarding
only; the VPN service itself is installed and configured separately. By default /swapfile is
created only on hosts with RAM <= 2 GiB (1 GiB at <= 1 GiB, 2 GiB at 1-2 GiB); use
--swap-size-gb N to create it explicitly or --no-swap/--skip-swap to disable it.
USAGE
}

is_supported_debian_version() {
    common_is_supported_debian_version "${1:-}"
}

require_supported_debian_release() {
    if [ "${ID:-}" != "debian" ]; then
        error "This script supports Debian only"
        exit 1
    fi

    if ! is_supported_debian_version "${VERSION_ID:-}"; then
        error "Unsupported Debian version: ${VERSION_ID:-unknown}. Only Debian 12 and 13 are supported."
        exit 1
    fi
}

service_unit_enable_now() {
    systemctl enable --now "$1" >/dev/null 2>&1
}

service_unit_start() {
    systemctl start "$1" >/dev/null 2>&1
}

validate_port() {
    local port="${1:-}"
    [[ "$port" =~ ^[1-9][0-9]*$ ]] && [ "$port" -ge 1 ] && [ "$port" -le 65535 ]
}

validate_swap_size_gb() {
    local size="${1:-}"
    [[ "$size" =~ ^[1-9][0-9]*$ ]] && [ "${#size}" -le 4 ] && [ "$size" -le 1024 ]
}

validate_qdisc() {
    case "${1:-}" in
    fq | fq_codel) return 0 ;;
    *) return 1 ;;
    esac
}

validate_profile() {
    case "${1:-}" in
    wireguard | xray | openvpn | ipsec | docker) return 0 ;;
    *) return 1 ;;
    esac
}

validate_username() {
    common_validate_username "${1:-}"
}

add_allow_port() {
    local proto="$1"
    local port="$2"
    local existing

    case "$proto" in
    tcp)
        for existing in ${ALLOW_TCP[@]+"${ALLOW_TCP[@]}"}; do
            [ "$existing" = "$port" ] && return 0
        done
        ALLOW_TCP+=("$port")
        ;;
    udp)
        for existing in ${ALLOW_UDP[@]+"${ALLOW_UDP[@]}"}; do
            [ "$existing" = "$port" ] && return 0
        done
        ALLOW_UDP+=("$port")
        ;;
    *) return 1 ;;
    esac
}

parse_allow() {
    local value="${1:-}"
    local proto="${value%%:*}"
    local port="${value#*:}"

    case "$value" in
    tcp:* | udp:*) ;;
    *)
        error "--allow expects tcp:<port> or udp:<port>: ${value}"
        exit 1
        ;;
    esac
    if ! validate_port "$port"; then
        error "Invalid port in --allow ${value}. Port must be between 1 and 65535."
        exit 1
    fi
    add_allow_port "$proto" "$port"
}

add_profile() {
    local profile="$1"
    local existing

    for existing in ${PROFILES[@]+"${PROFILES[@]}"}; do
        [ "$existing" = "$profile" ] && return 0
    done
    PROFILES+=("$profile")

    case "$profile" in
    wireguard)
        add_allow_port udp 51820
        FORWARD=true
        ;;
    xray)
        add_allow_port tcp 443
        ;;
    openvpn)
        add_allow_port udp 1194
        FORWARD=true
        ;;
    ipsec)
        add_allow_port udp 500
        add_allow_port udp 4500
        ALLOW_ESP=true
        ;;
    docker)
        FORWARD=true
        ;;
    esac
}

parse_args() {
    local key_line has_valid_key=false

    while [ "$#" -gt 0 ]; do
        case "$1" in
        --user)
            [ "$#" -ge 2 ] && [ -n "$2" ] || {
                error "--user requires a value"
                exit 1
            }
            TARGET_USER="$2"
            shift 2
            ;;
        --create-user)
            CREATE_USER=true
            shift
            ;;
        --ssh-public-key)
            [ "$#" -ge 2 ] && [ -n "$2" ] || {
                error "--ssh-public-key requires a value"
                exit 1
            }
            if ! common_is_valid_ssh_public_key "$2"; then
                error "--ssh-public-key is not a valid OpenSSH public key: $2"
                exit 1
            fi
            SSH_PUBLIC_KEY="$2"
            shift 2
            ;;
        --ssh-public-key-file)
            [ "$#" -ge 2 ] && [ -n "$2" ] || {
                error "--ssh-public-key-file requires a value"
                exit 1
            }
            SSH_PUBLIC_KEY_FILE="$2"
            shift 2
            ;;
        --ssh-port)
            [ "$#" -ge 2 ] && [ -n "$2" ] || {
                error "--ssh-port requires a value"
                exit 1
            }
            SSH_PORT="$2"
            shift 2
            ;;
        --allow)
            [ "$#" -ge 2 ] && [ -n "$2" ] || {
                error "--allow requires a value"
                exit 1
            }
            parse_allow "$2"
            shift 2
            ;;
        --profile)
            [ "$#" -ge 2 ] && [ -n "$2" ] || {
                error "--profile requires a value"
                exit 1
            }
            if ! validate_profile "$2"; then
                error "Unsupported profile: $2. Use wireguard, xray, openvpn, ipsec or docker."
                exit 1
            fi
            add_profile "$2"
            shift 2
            ;;
        --forward)
            FORWARD=true
            shift
            ;;
        --forward-ipv6)
            FORWARD_IPV6=true
            shift
            ;;
        --tproxy)
            ENABLE_TPROXY=true
            shift
            ;;
        --qdisc)
            [ "$#" -ge 2 ] && [ -n "$2" ] || {
                error "--qdisc requires a value"
                exit 1
            }
            QDISC="$2"
            shift 2
            ;;
        --kernel-backports)
            INSTALL_KERNEL_BACKPORTS=true
            shift
            ;;
        --swap-size-gb)
            [ "$#" -ge 2 ] && [ -n "$2" ] || {
                error "--swap-size-gb requires a value"
                exit 1
            }
            SWAP_SIZE_GB="$2"
            SWAP_SIZE_SET=true
            shift 2
            ;;
        --skip-swap | --no-swap)
            SKIP_SWAP=true
            shift
            ;;
        --docker)
            INSTALL_DOCKER=true
            FORWARD=true
            shift
            ;;
        --journald-limit)
            INSTALL_JOURNALD_LIMIT=true
            shift
            ;;
        --terminal)
            INSTALL_TERMINAL=true
            shift
            ;;
        --yes)
            ASSUME_YES=true
            shift
            ;;
        --version)
            printf 'optimize_vps_universal.sh %s\n' "$SCRIPT_VERSION"
            exit 0
            ;;
        --help | -h)
            usage
            exit 0
            ;;
        *)
            error "Unknown argument: $1"
            usage >&2
            exit 2
            ;;
        esac
    done

    if [ "$TARGET_USER" = "root" ]; then
        error "root cannot be the target user: SSH hardening disables root login (PermitRootLogin no) and would lock you out. Pass a regular user with --user"
        exit 1
    fi

    if ! validate_qdisc "$QDISC"; then
        error "Unsupported qdisc: ${QDISC}. Use fq or fq_codel."
        exit 1
    fi

    if ! validate_port "$SSH_PORT"; then
        error "Invalid SSH port: ${SSH_PORT}. Port must be between 1 and 65535."
        exit 1
    fi

    if $SWAP_SIZE_SET && ! validate_swap_size_gb "$SWAP_SIZE_GB"; then
        error "Unsupported swap size: ${SWAP_SIZE_GB}. Use a positive integer number of GiB."
        exit 1
    fi

    if [ -n "$SSH_PUBLIC_KEY_FILE" ]; then
        if [ ! -f "$SSH_PUBLIC_KEY_FILE" ]; then
            error "SSH public key file not found: ${SSH_PUBLIC_KEY_FILE}"
            exit 1
        fi
        has_valid_key=false
        while IFS= read -r key_line || [ -n "$key_line" ]; do
            [ -n "$key_line" ] || continue
            if common_is_valid_ssh_public_key "$key_line"; then
                has_valid_key=true
                break
            fi
        done < "$SSH_PUBLIC_KEY_FILE"
        if ! $has_valid_key; then
            error "No valid OpenSSH public key found in ${SSH_PUBLIC_KEY_FILE}"
            exit 1
        fi
    fi

    if [ -n "$TARGET_USER" ] && ! validate_username "$TARGET_USER"; then
        error "Invalid username: ${TARGET_USER}"
        exit 1
    fi
}

# Without --user the operator is the regular user who invoked sudo. Kept apart
# from parse_args so that the root check in optimize_main reports a missing root first.
resolve_target_user() {
    if [ -n "$TARGET_USER" ]; then
        return 0
    fi

    if [ -n "${SUDO_USER:-}" ] && [ "$SUDO_USER" != "root" ]; then
        TARGET_USER="$SUDO_USER"
        return 0
    fi

    error "Target user is not set: run through sudo as a regular user or pass --user <name>"
    exit 1
}

# resolve_swap_policy: SWAP_POLICY_MODE is skip, auto or explicit; SWAP_POLICY_SIZE_GB is the
# chosen size. Explicit --swap-size-gb overrides the automatic policy; --skip-swap/--no-swap win.
# Automatic policy: RAM <= 1 GiB -> 1 GiB, 1 GiB < RAM <= 2 GiB -> 2 GiB, RAM > 2 GiB -> no swap.
resolve_swap_policy() {
    local total_ram_kb=""

    SWAP_POLICY_MODE="skip"
    SWAP_POLICY_SIZE_GB=0
    if $SKIP_SWAP; then
        return 0
    fi
    if $SWAP_SIZE_SET; then
        SWAP_POLICY_MODE="explicit"
        SWAP_POLICY_SIZE_GB="$SWAP_SIZE_GB"
        return 0
    fi

    SWAP_POLICY_MODE="auto"
    total_ram_kb="$(awk '/^MemTotal:/ { print $2; exit }' "$MEMINFO_FILE" 2>/dev/null || true)"
    if ! [[ "$total_ram_kb" =~ ^[0-9]+$ ]] || [ "$total_ram_kb" -le 0 ]; then
        SWAP_POLICY_SIZE_GB=0
    elif [ "$total_ram_kb" -le 1048576 ]; then
        SWAP_POLICY_SIZE_GB=1
    elif [ "$total_ram_kb" -le 2097152 ]; then
        SWAP_POLICY_SIZE_GB=2
    else
        SWAP_POLICY_SIZE_GB=0
    fi
}

rollback_swapfile() {
    if swapoff "$SWAPFILE_PATH" >/dev/null 2>&1; then
        rm -f "$SWAPFILE_PATH"
    else
        warn "Could not turn off ${SWAPFILE_PATH}; leaving it in place"
    fi
}

confirm_execution() {
    local swap_text

    if $ASSUME_YES; then
        return 0
    fi

    resolve_swap_policy
    if [ "$SWAP_POLICY_SIZE_GB" -gt 0 ]; then
        swap_text="${SWAP_POLICY_SIZE_GB} GiB (${SWAP_POLICY_MODE})"
    elif [ "$SWAP_POLICY_MODE" = "skip" ]; then
        swap_text="no (disabled by flag)"
    else
        swap_text="no (auto policy: RAM > 2 GiB or unknown)"
    fi

    printf '\nTarget user: %s\n' "$TARGET_USER"
    printf 'Profiles: %s\n' "${PROFILES[*]:-none}"
    printf 'Allow TCP ports: %s\n' "${ALLOW_TCP[*]:-none}"
    printf 'Allow UDP ports: %s\n' "${ALLOW_UDP[*]:-none}"
    printf 'Allow ESP protocol: %s\n' "$ALLOW_ESP"
    printf 'IPv4 forwarding/NAT: %s\n' "$FORWARD"
    printf 'IPv6 forwarding: %s\n' "$FORWARD_IPV6"
    printf 'qdisc: %s\n' "$QDISC"
    printf 'Swap: %s\n' "$swap_text"
    printf 'Install Docker CE: %s\n' "$INSTALL_DOCKER"
    printf 'Install Backports kernel: %s\n' "$INSTALL_KERNEL_BACKPORTS"
    printf 'Journald limit: %s\n' "$INSTALL_JOURNALD_LIMIT"
    printf 'Install terminal profile: %s\n' "$INSTALL_TERMINAL"
    printf 'Load nft_tproxy: %s\n' "$ENABLE_TPROXY"
    printf 'SSH port: %s/tcp\n' "$SSH_PORT"
    printf 'Proceed? [y/N]: '

    local reply
    read -r reply || reply=""
    if [[ ! "$reply" =~ ^[Yy]$ ]]; then
        warn "Aborted by user"
        exit 0
    fi
}

current_login_user() {
    if [ -n "${SUDO_USER:-}" ]; then
        printf '%s\n' "$SUDO_USER"
        return 0
    fi

    logname 2>/dev/null || true
}

warn_if_login_user_not_target_user() {
    local login_user
    local reply

    login_user="$(current_login_user || true)"
    if [ -z "$login_user" ]; then
        warn "Cannot determine the logged-in user; make sure ${TARGET_USER} can log in over SSH with a key"
        return 0
    fi

    if [ "$login_user" = "$TARGET_USER" ]; then
        return 0
    fi

    warn "You are logged in as ${login_user}, but SSH hardening allows only ${TARGET_USER} (AllowUsers) and disables root login"
    warn "After the SSH service restarts, ${login_user} will not be able to log in over SSH"

    if $ASSUME_YES; then
        return 0
    fi

    printf 'Continue anyway? [y/N]: '
    read -r reply || reply=""
    if [[ ! "$reply" =~ ^[Yy]$ ]]; then
        warn "Aborted by user"
        exit 0
    fi
}

validate_target_user() {
    if id "$TARGET_USER" >/dev/null 2>&1; then
        local account_status=0
        common_validate_admin_account "$TARGET_USER" || account_status=$?
        case "$account_status" in
        0) return 0 ;;
        2)
            error "User ${TARGET_USER} is root or a system account (UID < 1000); choose a regular administrator"
            exit 1
            ;;
        3)
            error "User ${TARGET_USER} has a non-login shell and cannot be the SSH administrator"
            exit 1
            ;;
        *)
            error "Cannot use ${TARGET_USER} as the SSH administrator"
            exit 1
            ;;
        esac
    fi

    if ! $CREATE_USER; then
        error "User ${TARGET_USER} does not exist. Re-run with --create-user to provision it."
        exit 1
    fi

    if ! validate_username "$TARGET_USER"; then
        error "Invalid username: ${TARGET_USER}"
        exit 1
    fi

    return 0
}

user_home_for() {
    common_user_home "${1:-}"
}

target_user_has_authorized_keys() {
    local username="$1"
    local user_home keys_file line

    user_home="$(user_home_for "$username")" || return 1
    [ -n "$user_home" ] || return 1

    keys_file="$user_home/.ssh/authorized_keys"
    [ -s "$keys_file" ] || return 1
    while IFS= read -r line || [ -n "$line" ]; do
        [ -n "$line" ] || continue
        if common_is_valid_ssh_public_key "$line"; then
            return 0
        fi
    done < "$keys_file"
    return 1
}

authorized_keys_file_has_valid_key() {
    local file="$1" line

    [ -f "$file" ] || return 1
    while IFS= read -r line || [ -n "$line" ]; do
        [ -n "$line" ] || continue
        if common_is_valid_ssh_public_key "$line"; then
            return 0
        fi
    done < "$file"
    return 1
}

resolve_authorized_keys_source() {
    local candidate_user="${SUDO_USER:-}"
    local candidate_path=""

    if [ -n "$SSH_PUBLIC_KEY_FILE" ] && [ -f "$SSH_PUBLIC_KEY_FILE" ] &&
        authorized_keys_file_has_valid_key "$SSH_PUBLIC_KEY_FILE"; then
        printf '%s\n' "$SSH_PUBLIC_KEY_FILE"
        return 0
    fi

    if [ -n "$candidate_user" ] && [ "$candidate_user" != "root" ]; then
        candidate_path="$(user_home_for "$candidate_user" 2>/dev/null || true)/.ssh/authorized_keys"
        if authorized_keys_file_has_valid_key "$candidate_path"; then
            printf '%s\n' "$candidate_path"
            return 0
        fi
    fi

    return 1
}

append_authorized_keys_unique() {
    local source_keys="$1"
    local target_keys="$2"
    local target_user="${TARGET_USER:-}"

    [ -n "$target_user" ] || target_user="$(stat -c %U "$(dirname "$target_keys")" 2>/dev/null || id -un)"
    common_append_authorized_keys "$target_user" "$target_keys" "" "$source_keys"
}

append_authorized_key_line_unique() {
    local source_key="$1"
    local target_keys="$2"
    local target_user="${TARGET_USER:-}"

    [ -n "$target_user" ] || target_user="$(stat -c %U "$(dirname "$target_keys")" 2>/dev/null || id -un)"
    common_append_authorized_keys "$target_user" "$target_keys" "$source_key"
}

create_target_user_if_needed() {
    local validation_result
    local user_home
    local source_keys

    if id "$TARGET_USER" >/dev/null 2>&1; then
        log "Using existing user: ${TARGET_USER}"
        user_home="$(user_home_for "$TARGET_USER")" || {
            error "Cannot resolve the home directory of ${TARGET_USER}"
            exit 1
        }
        if ! common_reject_symlink_path "$user_home/.ssh"; then
            error "Refusing to use a symlinked SSH directory: ${user_home}/.ssh"
            exit 1
        fi
        install -d -m 700 -o "$TARGET_USER" -g "$TARGET_USER" "$user_home/.ssh"
        if [ -n "$SSH_PUBLIC_KEY" ]; then
            append_authorized_key_line_unique "$SSH_PUBLIC_KEY" "$user_home/.ssh/authorized_keys"
            chown "$TARGET_USER:$TARGET_USER" "$user_home/.ssh/authorized_keys"
        elif source_keys="$(resolve_authorized_keys_source)"; then
            append_authorized_keys_unique "$source_keys" "$user_home/.ssh/authorized_keys"
            chown "$TARGET_USER:$TARGET_USER" "$user_home/.ssh/authorized_keys"
        elif ! target_user_has_authorized_keys "$TARGET_USER"; then
            error "Existing user ${TARGET_USER} has no authorized_keys, but SSH password login will be disabled"
            error "Pass --ssh-public-key or --ssh-public-key-file, or add ${user_home}/.ssh/authorized_keys before hardening"
            exit 1
        fi
        if ! target_user_has_authorized_keys "$TARGET_USER"; then
            error "Existing user ${TARGET_USER} has no valid SSH public key after merge; SSH hardening is not applied"
            exit 1
        fi
        return 0
    fi

    section "Target user creation"

    if validate_username "$TARGET_USER"; then
        validation_result=0
    else
        validation_result=$?
        case "$validation_result" in
        1) error "Username cannot be empty" ;;
        2) error "Username cannot be only numbers" ;;
        3) error "Username cannot start with a number or dash" ;;
        4) error "Username can only contain lowercase letters, numbers, underscore, and dash" ;;
        5) error "Username is too long (max 32 characters)" ;;
        esac
        exit 1
    fi

    # Decide the key source before the account exists: stopping later would leave a user without keys.
    source_keys=""
    if [ -z "$SSH_PUBLIC_KEY" ] && ! source_keys="$(resolve_authorized_keys_source)"; then
        if $ASSUME_YES; then
            error "Cannot create ${TARGET_USER} safely: no authorized_keys source found for the invoking sudo user"
            error "Pass --ssh-public-key or --ssh-public-key-file when using --create-user non-interactively"
            exit 1
        fi
        echo ""
        info "No authorized_keys source detected for the invoking sudo user."
        info "Paste a public key for ${TARGET_USER} so SSH access works after hardening."
        while true; do
            read -r -p "SSH Public Key: " SSH_PUBLIC_KEY || SSH_PUBLIC_KEY=""
            if [ -z "$SSH_PUBLIC_KEY" ]; then
                error "SSH public key cannot be empty when creating a new user without a key source"
                exit 1
            fi
            if common_is_valid_ssh_public_key "$SSH_PUBLIC_KEY"; then
                break
            fi
            warn "That is not a valid SSH public key. Try again."
        done
    fi

    "$ADDUSER_BIN" --gecos "" --disabled-password "$TARGET_USER"
    user_home="$(user_home_for "$TARGET_USER")"
    if ! common_reject_symlink_path "$user_home/.ssh"; then
        error "Refusing to use a symlinked SSH directory: ${user_home}/.ssh"
        exit 1
    fi
    install -d -m 700 -o "$TARGET_USER" -g "$TARGET_USER" "$user_home/.ssh"
    if [ -n "$SSH_PUBLIC_KEY" ]; then
        append_authorized_key_line_unique "$SSH_PUBLIC_KEY" "$user_home/.ssh/authorized_keys"
    else
        append_authorized_keys_unique "$source_keys" "$user_home/.ssh/authorized_keys"
    fi
    chown "$TARGET_USER:$TARGET_USER" "$user_home/.ssh/authorized_keys"
    if ! target_user_has_authorized_keys "$TARGET_USER"; then
        error "No valid SSH public key was stored for ${TARGET_USER}; SSH hardening is not applied"
        exit 1
    fi

    log "Created user ${TARGET_USER}"
    log "SSH authorized_keys prepared for ${TARGET_USER}"
}

ensure_passwordless_sudo() {
    if ! command -v sudo >/dev/null 2>&1 || ! command -v visudo >/dev/null 2>&1; then
        error "sudo with visudo is required before configuring passwordless sudo"
        exit 1
    fi
    if ! common_safe_write_sudoers "/etc/sudoers.d/${TARGET_USER}" "$TARGET_USER ALL=(ALL) NOPASSWD:ALL"; then
        error "Failed to configure passwordless sudo for ${TARGET_USER} (sudoers write or visudo check failed, is sudo installed?; the previous file, if any, is unchanged)"
        exit 1
    fi
    log "Passwordless sudo configured for ${TARGET_USER}"

    if ! common_safe_write_sudoers "/etc/sudoers.d/root" "root ALL=(ALL) NOPASSWD:ALL"; then
        error "Failed to configure passwordless sudo for root (sudoers write or visudo check failed, is sudo installed?; the previous file, if any, is unchanged)"
        exit 1
    fi
    log "Passwordless sudo configured for root"
}

ensure_target_user_privileges() {
    section "Target user privileges"

    usermod -aG sudo "$TARGET_USER"
    log "${TARGET_USER} added to the sudo group"
    ensure_passwordless_sudo

    if getent group docker >/dev/null 2>&1; then
        usermod -aG docker "$TARGET_USER"
        log "${TARGET_USER} added to the docker group"
    fi
}

install_base_packages() {
    section "System update and base packages"
    common_apt_update "initial package refresh"
    common_apt_get upgrade -y
    local base_packages=(
        ca-certificates curl sudo gnupg lsb-release iproute2 nftables fail2ban
        python3-systemd unattended-upgrades
    )
    if ! common_safe_install "${base_packages[@]}" ||
        ! common_packages_installed "${base_packages[@]}"; then
        error "Base packages are missing after installation: ${base_packages[*]}"
        exit 1
    fi
}

configure_locales() {
    section "UTF-8 locales for SSH sessions"
    common_safe_install locales || warn "locales package was not installed, locale generation may fail"
    common_generate_utf8_locales /etc/locale.gen
    log "English and Russian UTF-8 locales are available; system language preserved"
}

configure_time_sync() {
    section "Time synchronization"
    common_enable_time_sync || true

    if common_system_clock_synchronized; then
        log "System clock is synchronized"
    else
        warn "System clock is not yet reported as synchronized"
    fi
}

configure_unattended_upgrades() {
    section "Automatic security updates"

    install -d -m 0755 "$(dirname "$UNATTENDED_UPGRADES_CONF")" "$(dirname "$AUTO_UPGRADES_CONF")"
    common_render_debian_unattended_upgrades_conf >"$UNATTENDED_UPGRADES_CONF"
    chmod 644 "$UNATTENDED_UPGRADES_CONF"
    common_render_apt_periodic_auto_upgrades_conf >"$AUTO_UPGRADES_CONF"
    chmod 644 "$AUTO_UPGRADES_CONF"

    if common_systemd_running; then
        service_unit_enable_now unattended-upgrades.service || service_unit_start unattended-upgrades.service || true
    fi
    log "Unattended security upgrades configured (security-only origins)"
}

configure_journald_limit() {
    section "systemd journal size limit"

    install -d -m 0755 "$(dirname "$JOURNALD_CONF")"
    cat >"$JOURNALD_CONF" <<'JOURNALD_EOF'
[Journal]
SystemMaxUse=500M
SystemMaxFileSize=100M
RuntimeMaxUse=100M
JOURNALD_EOF
    chmod 644 "$JOURNALD_CONF"

    if common_systemd_running; then
        systemctl restart systemd-journald >/dev/null 2>&1 || warn "Could not restart systemd-journald"
    fi
    log "systemd journal limited to 500M"
}

configure_swap() {
    local swap_size_mib swap_size_kb swap_tenth swap_margin required_kb
    local active_swap df_output available_kb fstab_tmp fstab_dir fstab_changed=0

    section "Swap baseline"

    resolve_swap_policy
    if [ "$SWAP_POLICY_SIZE_GB" -eq 0 ]; then
        if [ "$SWAP_POLICY_MODE" = "skip" ]; then
            info "Skipping swap creation by request"
        else
            info "Auto swap policy: no swap for RAM > 2 GiB or unknown RAM (pass --swap-size-gb N to create one)"
        fi
        return 0
    fi

    active_swap="$(swapon --show --noheadings 2>/dev/null || true)"
    if [ -n "$active_swap" ]; then
        log "Active swap already detected; leaving existing swap in place"
        return 0
    fi

    if [ -L "$SWAPFILE_PATH" ] || { [ -e "$SWAPFILE_PATH" ] && [ ! -f "$SWAPFILE_PATH" ]; }; then
        error "${SWAPFILE_PATH} exists but is not a regular file; refusing to touch it"
        return 1
    fi
    if [ -f "$SWAPFILE_PATH" ]; then
        warn "${SWAPFILE_PATH} already exists but no active swap was detected; leaving it unchanged to avoid clobbering data"
        return 0
    fi

    swap_size_kb=$((SWAP_POLICY_SIZE_GB * 1024 * 1024))
    swap_tenth=$((swap_size_kb / 10))
    swap_margin=$swap_tenth
    [ "$swap_margin" -ge 262144 ] || swap_margin=262144
    required_kb=$((swap_size_kb + swap_margin))
    [ "$required_kb" -ge 524288 ] || required_kb=524288
    df_output="$(df -Pk -- "$(dirname "$SWAPFILE_PATH")" 2>/dev/null || true)"
    available_kb="$(awk 'NR == 2 { print $4 }' <<<"$df_output")"
    if ! [[ "$available_kb" =~ ^[0-9]+$ ]] || [ "$available_kb" -lt "$required_kb" ]; then
        if [ "$SWAP_POLICY_MODE" = "explicit" ]; then
            error "Not enough free space for ${SWAPFILE_PATH}: need ${required_kb} KiB, available ${available_kb:-unknown} KiB"
            return 1
        fi
        warn "Not enough free space for ${SWAP_POLICY_SIZE_GB}G swapfile (need ${required_kb} KiB, available ${available_kb:-unknown} KiB); skipping auto swap"
        return 0
    fi

    swap_size_mib=$((SWAP_POLICY_SIZE_GB * 1024))
    progress "Creating ${SWAP_POLICY_SIZE_GB}G swapfile at ${SWAPFILE_PATH}"
    if ! (umask 077 && fallocate -l "${SWAP_POLICY_SIZE_GB}G" "$SWAPFILE_PATH" 2>/dev/null); then
        rm -f "$SWAPFILE_PATH"
        if ! (umask 077 && dd if=/dev/zero of="$SWAPFILE_PATH" bs=1M count="$swap_size_mib" status=progress); then
            rm -f "$SWAPFILE_PATH"
            error "Could not create ${SWAPFILE_PATH}"
            return 1
        fi
    fi
    if ! chmod 600 "$SWAPFILE_PATH"; then
        rm -f "$SWAPFILE_PATH"
        error "Could not set permissions on ${SWAPFILE_PATH}"
        return 1
    fi
    if ! mkswap "$SWAPFILE_PATH" >/dev/null; then
        rm -f "$SWAPFILE_PATH"
        error "Could not format ${SWAPFILE_PATH}"
        return 1
    fi
    if ! swapon "$SWAPFILE_PATH"; then
        rm -f "$SWAPFILE_PATH"
        error "Could not enable ${SWAPFILE_PATH}"
        return 1
    fi

    fstab_dir="$(dirname "$FSTAB_FILE")"
    if ! fstab_tmp="$(mktemp "$fstab_dir/.fstab.XXXXXX")"; then
        rollback_swapfile
        error "Could not allocate a temporary /etc/fstab file"
        return 1
    fi
    if [ -f "$FSTAB_FILE" ]; then
        if ! cat "$FSTAB_FILE" >"$fstab_tmp"; then
            rm -f "$fstab_tmp"
            rollback_swapfile
            error "Could not read ${FSTAB_FILE}"
            return 1
        fi
        chmod --reference="$FSTAB_FILE" "$fstab_tmp" 2>/dev/null || true
        chown --reference="$FSTAB_FILE" "$fstab_tmp" 2>/dev/null || true
    else
        chmod 644 "$fstab_tmp" 2>/dev/null || true
    fi
    if ! grep -qE "^[[:space:]]*${SWAPFILE_PATH}[[:space:]]+[^[:space:]]+[[:space:]]+swap([[:space:]]|$)" "$fstab_tmp"; then
        if [ -s "$fstab_tmp" ] && [ -n "$(tail -c 1 "$fstab_tmp")" ]; then
            if ! printf '\n' >>"$fstab_tmp"; then
                rm -f "$fstab_tmp"
                rollback_swapfile
                error "Could not update ${FSTAB_FILE}"
                return 1
            fi
        fi
        if ! printf '%s none swap sw 0 0\n' "$SWAPFILE_PATH" >>"$fstab_tmp"; then
            rm -f "$fstab_tmp"
            rollback_swapfile
            error "Could not update ${FSTAB_FILE}"
            return 1
        fi
        fstab_changed=1
    fi
    if [ "$fstab_changed" -eq 1 ]; then
        if ! mv -fT "$fstab_tmp" "$FSTAB_FILE"; then
            rm -f "$fstab_tmp"
            rollback_swapfile
            error "Could not write ${FSTAB_FILE}"
            return 1
        fi
    else
        rm -f "$fstab_tmp"
    fi
    log "Swapfile enabled (${SWAP_POLICY_SIZE_GB}G, ${SWAP_POLICY_MODE})"
}

install_docker_ce() {
    section "Docker CE (vanilla)"

    install -m 0755 -d "$(dirname "$DOCKER_KEYRING")"

    # The key is fetched on every run and accepted only with its pinned fingerprint.
    progress "Installing Docker APT key"
    if ! common_install_apt_key docker "$DOCKER_KEYRING"; then
        error "The Docker APT key could not be installed"
        return 1
    fi
    local docker_arch
    docker_arch="$(dpkg --print-architecture)"

    common_render_docker_debian_source "$ID" "$VERSION_CODENAME" "$docker_arch" "$DOCKER_KEYRING" >"$DOCKER_SOURCES_FILE"
    common_apt_sources_changed

    common_apt_update "Docker repository refresh"
    local docker_packages=(docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin)
    if ! common_safe_install "${docker_packages[@]}" ||
        ! common_packages_installed "${docker_packages[@]}" ||
        ! command -v docker >/dev/null 2>&1; then
        error "Docker CE packages are not installed; required packages are missing"
        return 1
    fi

    if common_systemd_running; then
        service_unit_enable_now docker.service || service_unit_start docker.service || true
        service_unit_enable_now docker.socket || service_unit_start docker.socket || true
    fi

    groupadd -f docker
    ensure_target_user_privileges
    log "Docker installed and group access refreshed for ${TARGET_USER}"
}

install_backports_kernel() {
    local arch distro_version

    if ! $INSTALL_KERNEL_BACKPORTS; then
        return 0
    fi

    section "Debian Backports Kernel Installation"
    distro_version="${VERSION_ID:-}"
    if [ "$distro_version" != "12" ]; then
        info "Debian $distro_version already includes a modern kernel; skipping backports kernel"
        return 0
    fi

    progress "Configuring bookworm-backports repository"
    common_render_debian_backports_source "bookworm" >"$BACKPORTS_SOURCES_FILE"
    chmod 644 "$BACKPORTS_SOURCES_FILE"
    common_apt_sources_changed

    arch="$(dpkg --print-architecture)"
    progress "Installing latest kernel from backports (linux-image-$arch, linux-headers-$arch)"
    if common_apt_update "Backports repository refresh" &&
        common_install_from_release bookworm-backports "linux-image-$arch" "linux-headers-$arch"; then
        log "Debian Backports kernel and headers installed successfully"
    else
        error "Debian Backports kernel (linux-image-$arch, linux-headers-$arch) was not installed"
        return 1
    fi
    warn "A REBOOT IS REQUIRED to boot into the new Backports kernel"
}

render_sysctl_conf() {
    local total_ram_kb="${1:-0}"
    local rmem_default max_buffer_bytes backlog somaxconn conntrack

    if ! [[ "$total_ram_kb" =~ ^[0-9]+$ ]]; then
        total_ram_kb=0
    fi

    if [ "$total_ram_kb" -le 1048576 ]; then
        rmem_default=262144
        max_buffer_bytes=16777216
        backlog=5000
        somaxconn=4096
        conntrack=32768
    elif [ "$total_ram_kb" -lt 4194304 ]; then
        if [ "$total_ram_kb" -le 2097152 ]; then
            rmem_default=262144
            somaxconn=4096
        else
            rmem_default=524288
            somaxconn=8192
        fi
        max_buffer_bytes=16777216
        backlog=8192
        conntrack=65536
    else
        rmem_default=524288
        max_buffer_bytes=33554432
        backlog=16384
        somaxconn=8192
        conntrack=131072
    fi

    printf '%s\n' '# Universal VPN host tuning (generated by optimize_vps_universal.sh)'
    printf 'net.core.default_qdisc = %s\n' "$QDISC"
    printf '%s\n\n' 'net.ipv4.tcp_congestion_control = bbr'

    if $FORWARD; then
        printf '%s\n' 'net.ipv4.ip_forward = 1'
    fi
    if $FORWARD_IPV6; then
        printf '%s\n' 'net.ipv6.conf.all.forwarding = 1'
    fi
    if $FORWARD || $FORWARD_IPV6; then
        printf '\n'
    fi

    cat <<SYSCTL_EOF
# Adaptive TCP/UDP buffers for VPN traffic
net.core.rmem_default = ${rmem_default}
net.core.wmem_default = ${rmem_default}
net.core.rmem_max = ${max_buffer_bytes}
net.core.wmem_max = ${max_buffer_bytes}
net.core.optmem_max = 2097152
net.ipv4.tcp_rmem = 4096 ${rmem_default} ${max_buffer_bytes}
net.ipv4.tcp_wmem = 4096 ${rmem_default} ${max_buffer_bytes}
net.ipv4.udp_rmem_min = 16384
net.ipv4.udp_wmem_min = 16384

# Queues
net.core.netdev_max_backlog = ${backlog}
net.core.somaxconn = ${somaxconn}

# TCP latency and hardening
net.ipv4.tcp_fastopen = 3
net.ipv4.tcp_slow_start_after_idle = 0
net.ipv4.tcp_tw_reuse = 1
net.ipv4.tcp_fin_timeout = 15
net.ipv4.tcp_mtu_probing = 1
net.ipv4.tcp_syncookies = 1
net.ipv4.conf.all.rp_filter = 2
net.ipv4.conf.default.rp_filter = 2
net.ipv4.conf.all.accept_source_route = 0
net.ipv4.conf.default.accept_source_route = 0
net.ipv6.conf.all.accept_source_route = 0
net.ipv6.conf.default.accept_source_route = 0
net.ipv4.conf.all.accept_redirects = 0
net.ipv4.conf.default.accept_redirects = 0
net.ipv6.conf.all.accept_redirects = 0
net.ipv6.conf.default.accept_redirects = 0
net.ipv4.conf.all.send_redirects = 0
net.ipv4.conf.default.send_redirects = 0

# Connection tracking
net.netfilter.nf_conntrack_max = ${conntrack}
SYSCTL_EOF

    if $FORWARD || $FORWARD_IPV6; then
        cat <<'SYSCTL_CONNTRACK_EOF'
net.netfilter.nf_conntrack_udp_timeout = 60
net.netfilter.nf_conntrack_udp_timeout_stream = 120
net.netfilter.nf_conntrack_tcp_timeout_established = 1800
SYSCTL_CONNTRACK_EOF
    fi

    printf '\n%s\n' 'vm.swappiness = 10'
}

configure_sysctl() {
    local modules=(tcp_bbr tun wireguard nf_conntrack)
    local mod total_ram_kb

    section "Kernel modules and adaptive sysctl"

    if $ENABLE_TPROXY; then
        modules+=(nft_tproxy)
    fi

    install -d -m 0755 "$(dirname "$MODULES_LOAD_FILE")"
    printf '%s\n' "${modules[@]}" >"$MODULES_LOAD_FILE"

    for mod in "${modules[@]}"; do
        modprobe "$mod" >/dev/null 2>&1 || true
    done

    total_ram_kb="$(grep MemTotal /proc/meminfo 2>/dev/null | awk '{print $2}' || true)"
    install -d -m 0755 "$(dirname "$SYSCTL_CONF_FILE")"
    render_sysctl_conf "$total_ram_kb" >"$SYSCTL_CONF_FILE"
    chmod 644 "$SYSCTL_CONF_FILE"
    if sysctl -e -p "$SYSCTL_CONF_FILE" >/dev/null 2>&1; then
        log "Sysctl baseline applied (${QDISC}, BBR, RAM ${total_ram_kb:-unknown} kB)"
    else
        warn "sysctl -e -p ${SYSCTL_CONF_FILE} reported errors; check the values with sysctl --system"
    fi
}

render_fail2ban_jail() {
    cat <<FAIL2BAN_EOF
[DEFAULT]
bantime = 3600
findtime = 600
maxretry = 5
backend = systemd
banaction = nftables-multiport
banaction_allports = nftables-allports

[sshd]
enabled = true
port = ${SSH_PORT}
maxretry = 3
bantime = 7200
FAIL2BAN_EOF
}

configure_fail2ban() {
    local backup

    section "Fail2Ban for SSH"

    install -d -m 0755 "$(dirname "$FAIL2BAN_JAIL_FILE")"
    if [ -e "$FAIL2BAN_JAIL_FILE" ] && cmp -s "$FAIL2BAN_JAIL_FILE" <(render_fail2ban_jail); then
        log "Fail2Ban jail already up to date"
    else
        if [ -e "$FAIL2BAN_JAIL_FILE" ]; then
            backup="${FAIL2BAN_JAIL_FILE}.backup.$(date +%Y%m%d_%H%M%S)"
            cp -p "$FAIL2BAN_JAIL_FILE" "$backup"
            log "Existing Fail2Ban jail saved to $backup"
        fi
        render_fail2ban_jail >"$FAIL2BAN_JAIL_FILE"
    fi

    local failed=0
    if common_systemd_running; then
        if ! service_unit_enable_now fail2ban.service && ! service_unit_start fail2ban.service; then
            warn "Could not enable or start fail2ban.service"
            failed=1
        fi
        if ! systemctl restart fail2ban.service >/dev/null 2>&1; then
            warn "Could not restart fail2ban.service"
            failed=1
        fi
    fi

    if [ "$failed" -eq 0 ]; then
        log "Fail2Ban configured for SSH (port ${SSH_PORT})"
    else
        warn "Fail2Ban configuration was written but the service did not start cleanly"
    fi
}

render_ssh_hardening_dropin() {
    cat <<SSH_EOF
# Universal VPN host SSH baseline
PermitRootLogin no
PasswordAuthentication no
PubkeyAuthentication yes
PermitEmptyPasswords no
KbdInteractiveAuthentication no
ChallengeResponseAuthentication no
X11Forwarding no
ClientAliveInterval 300
ClientAliveCountMax 2
MaxAuthTries 3
AllowUsers ${TARGET_USER}
Port ${SSH_PORT}
SSH_EOF
}

# Restart the SSH unit; on failure print the output of both attempts.
restart_ssh_service() {
    local ssh_output
    local sshd_output

    if ssh_output="$(systemctl restart ssh.service 2>&1)"; then
        return 0
    fi
    if sshd_output="$(systemctl restart sshd.service 2>&1)"; then
        return 0
    fi

    printf 'systemctl restart ssh.service: %s\n' "$ssh_output" >&2
    printf 'systemctl restart sshd.service: %s\n' "$sshd_output" >&2
    return 1
}

# Port sshd listens on now (22 when it cannot be read).
current_ssh_port() {
    local port

    port="$(sshd -T 2>/dev/null | awk '$1 == "port" { print $2; exit }' || true)"
    printf '%s\n' "${port:-22}"
}

# Put the previous drop-in back from its temporary copy $1 (or remove ours when there was none),
# then restore each removed legacy drop-in passed as <path> <backup> pairs. A copy is removed once
# it is back; one that cannot be put back stays, and its path is printed.
revert_ssh_hardening_dropin() {
    local backup="${1:-}"
    local rc=0
    local legacy_path legacy_backup

    shift || true
    if [ -n "$backup" ]; then
        if cp -p "$backup" "$SSH_HARDENING_DROPIN"; then
            rm -f "$backup"
        else
            error "Could not restore ${SSH_HARDENING_DROPIN}; its previous content is in ${backup}"
            rc=1
        fi
    else
        rm -f "$SSH_HARDENING_DROPIN"
    fi

    while [ "$#" -ge 2 ]; do
        legacy_path="$1"
        legacy_backup="$2"
        shift 2
        if cp -p "$legacy_backup" "$legacy_path"; then
            rm -f "$legacy_backup"
        else
            error "Could not restore ${legacy_path}; its previous content is in ${legacy_backup}"
            rc=1
        fi
    done
    return "$rc"
}

ssh_socket_active_or_enabled() {
    common_systemd_running || return 1
    systemctl is-active --quiet ssh.socket 2>/dev/null || systemctl is-enabled --quiet ssh.socket 2>/dev/null
}

# Splits sshd_config arguments into SSHD_CONFIG_ARGS, honoring double quotes.
sshd_split_config_args() {
    local text="$1" char token="" quote="" i

    SSHD_CONFIG_ARGS=()
    for ((i = 0; i < ${#text}; i++)); do
        char="${text:i:1}"
        if [ -n "$quote" ]; then
            if [ "$char" = "$quote" ]; then
                quote=""
            else
                token+="$char"
            fi
        else
            case "$char" in
            ' ' | $'\t')
                if [ -n "$token" ]; then
                    SSHD_CONFIG_ARGS+=("$token")
                    token=""
                fi
                ;;
            '"') quote="$char" ;;
            *) token+="$char" ;;
            esac
        fi
    done
    [ -z "$token" ] || SSHD_CONFIG_ARGS+=("$token")
}

# Prints active ListenAddress values from sshd_config and its Include files as "<file>\t<value>".
# sshd -T on OpenSSH 10 prints the implicit wildcard addresses even when ListenAddress is not
# configured, so only directives in the configuration files identify an explicit listener port.
# Include paths without a leading slash are relative to SSHDIR (/etc/ssh), as sshd_config(5).
sshd_collect_listen_addresses() {
    local config="$1" line keyword rest pattern include_file seen value
    local -a include_patterns=()

    [ -f "$config" ] || return 0
    for seen in ${SSHD_CONFIG_SEEN_FILES[@]+"${SSHD_CONFIG_SEEN_FILES[@]}"}; do
        [ "$seen" != "$config" ] || return 0
    done
    SSHD_CONFIG_SEEN_FILES+=("$config")

    while IFS= read -r line || [ -n "$line" ]; do
        line="${line#"${line%%[![:space:]]*}"}"
        case "$line" in '' | '#'*) continue ;; esac
        keyword="${line%%[[:space:]=]*}"
        [ -n "$keyword" ] || continue
        rest="${line:${#keyword}}"
        rest="${rest#"${rest%%[![:space:]]*}"}"
        if [[ "$rest" == =* ]]; then
            rest="${rest#=}"
            rest="${rest#"${rest%%[![:space:]]*}"}"
        fi
        case "${keyword,,}" in
        listenaddress)
            sshd_split_config_args "$rest"
            if [ "${#SSHD_CONFIG_ARGS[@]}" -gt 0 ]; then
                value="${SSHD_CONFIG_ARGS[0]}"
                [ -n "$value" ] && printf '%s\t%s\n' "$config" "$value"
            fi
            ;;
        include)
            sshd_split_config_args "$rest"
            include_patterns=("${SSHD_CONFIG_ARGS[@]}")
            for pattern in "${include_patterns[@]}"; do
                case "$pattern" in
                /*) ;;
                *) pattern="$SSHD_CONFIG_DIR/$pattern" ;;
                esac
                while IFS= read -r include_file; do
                    [ -n "$include_file" ] || continue
                    sshd_collect_listen_addresses "$include_file"
                done < <(compgen -G "$pattern" | sort)
            done
            ;;
        esac
    done <"$config"
}

# Prints active ListenAddress directives whose explicit port differs from <expected-port>.
sshd_explicit_listen_conflicts() {
    local config="$1" expected_port="$2" file value port

    SSHD_CONFIG_SEEN_FILES=()
    while IFS=$'\t' read -r file value; do
        [ -n "$value" ] || continue
        port=""
        if [[ "$value" =~ ^\[[^]]+\]:([0-9]+)$ ]]; then
            port="${BASH_REMATCH[1]}"
        elif [[ "$value" =~ ^[^:]+:([0-9]+)$ ]]; then
            port="${BASH_REMATCH[1]}"
        fi
        if [ -n "$port" ] && [ "$port" != "$expected_port" ]; then
            printf '%s: ListenAddress %s\n' "$file" "$value"
        fi
    done < <(sshd_collect_listen_addresses "$config")
}

preflight_system_checks() {
    if ! common_systemd_running && [ "$SSH_PORT" != "$(current_ssh_port)" ]; then
        error "systemd is not available, so the SSH service cannot be restarted to move it to port ${SSH_PORT}"
        error "Keep the current SSH port, or restart the SSH service yourself and re-run the script"
        exit 1
    fi
    if [ "$SSH_PORT" != "$(current_ssh_port)" ] && ssh_socket_active_or_enabled; then
        error "ssh.socket is active or enabled, so changing --ssh-port would not move the SSH listener"
        error "Keep the current port or configure an ssh.socket override manually before changing it"
        exit 1
    fi
    local explicit_ports
    if ! sshd -T >/dev/null 2>&1; then
        error "sshd -T failed; cannot verify the SSH port before making changes"
        exit 1
    fi
    explicit_ports="$(sshd_explicit_listen_conflicts "$SSHD_CONFIG_FILE" "$SSH_PORT")"
    if [ -n "$explicit_ports" ]; then
        error "sshd ListenAddress sets another port; refusing to change --ssh-port:"
        while IFS= read -r line; do
            [ -z "$line" ] || printf '  %s\n' "$line" >&2
        done <<<"$explicit_ports"
        exit 1
    fi
}

validate_firewall_candidate() {
    local tmp
    command -v nft >/dev/null 2>&1 || { error "nft is not installed; install nftables and re-run the script"; exit 1; }
    tmp="$(mktemp "$(dirname "$NFTABLES_CONF")/.nftables-precheck.XXXXXX")" || {
        error "Could not allocate a temporary nftables configuration"
        exit 1
    }
    if ! render_nftables_conf >"$tmp" || ! nft -c -f "$tmp" >/dev/null 2>&1; then
        rm -f "$tmp"
        error "nftables configuration check failed before SSH restart; SSH was not changed"
        exit 1
    fi
    rm -f "$tmp"
}

commit_ssh_hardening_rollback() {
    local i

    if [ "${SSH_ROLLBACK_ACTIVE:-false}" != true ]; then
        return 0
    fi
    [ -z "${SSH_ROLLBACK_BACKUP:-}" ] || rm -f "$SSH_ROLLBACK_BACKUP"
    for ((i = 1; i < ${#SSH_ROLLBACK_LEGACY_PAIRS[@]}; i += 2)); do
        rm -f "${SSH_ROLLBACK_LEGACY_PAIRS[$i]}"
    done
    SSH_ROLLBACK_ACTIVE=false
    SSH_ROLLBACK_BACKUP=""
    SSH_ROLLBACK_LEGACY_PAIRS=()
}

rollback_ssh_hardening_after_firewall_failure() {
    local rc=0

    if [ "${SSH_ROLLBACK_ACTIVE:-false}" != true ]; then
        return 0
    fi
    error "Firewall configuration failed after SSH restart; reverting the SSH hardening drop-in"
    if ! revert_ssh_hardening_dropin "${SSH_ROLLBACK_BACKUP:-}" ${SSH_ROLLBACK_LEGACY_PAIRS[@]+"${SSH_ROLLBACK_LEGACY_PAIRS[@]}"}; then
        rc=1
    fi
    SSH_ROLLBACK_ACTIVE=false
    SSH_ROLLBACK_BACKUP=""
    SSH_ROLLBACK_LEGACY_PAIRS=()
    if restart_ssh_service; then
        if [ "$rc" -eq 0 ]; then
            error "Previous SSH drop-in restored (${SSH_HARDENING_DROPIN}) and the SSH service is running again; the new settings are not applied"
        fi
    else
        error "The SSH service still does not start after restoring ${SSH_HARDENING_DROPIN}; check 'systemctl status ssh' and 'journalctl -u ssh' on the console"
    fi
    return "$rc"
}

configure_ssh_hardening() {
    local backup=""
    local legacy legacy_backup
    local legacy_paths=()
    local legacy_backups=()
    local legacy_pairs=()
    local mismatches line

    section "SSH hardening"

    commit_ssh_hardening_rollback
    SSH_ROLLBACK_ACTIVE=false
    SSH_ROLLBACK_BACKUP=""
    SSH_ROLLBACK_LEGACY_PAIRS=()

    # Without systemd sshd is not restarted, so it keeps its old port while
    # configure_firewall opens only the new one.
    if ! common_systemd_running && [ "$SSH_PORT" != "$(current_ssh_port)" ]; then
        error "systemd is not available, so the SSH service cannot be restarted to move it to port ${SSH_PORT}"
        error "Keep the current SSH port, or restart the SSH service yourself and re-run the script"
        exit 1
    fi

    if ! install -d -m 0755 "$(dirname "$SSH_HARDENING_DROPIN")"; then
        error "Could not create the sshd_config.d directory for ${SSH_HARDENING_DROPIN}"
        exit 1
    fi

    if [ -e "$SSH_HARDENING_DROPIN" ]; then
        backup="$(mktemp)" || {
            error "Could not allocate a backup for ${SSH_HARDENING_DROPIN}"
            exit 1
        }
        if ! cp -p "$SSH_HARDENING_DROPIN" "$backup"; then
            rm -f "$backup"
            error "Could not back up ${SSH_HARDENING_DROPIN}"
            exit 1
        fi
    fi

    for legacy in ${SSH_LEGACY_HARDENING_DROPINS[@]+"${SSH_LEGACY_HARDENING_DROPINS[@]}"}; do
        [ "$legacy" != "$SSH_HARDENING_DROPIN" ] || continue
        if common_sshd_legacy_dropin_is_ours "$legacy"; then
            legacy_backup="$(mktemp)" || {
                error "Could not allocate a backup for ${legacy}"
                revert_ssh_hardening_dropin "$backup" || true
                exit 1
            }
            if ! cp -p "$legacy" "$legacy_backup"; then
                rm -f "$legacy_backup"
                error "Could not back up ${legacy}"
                revert_ssh_hardening_dropin "$backup" ${legacy_pairs[@]+"${legacy_pairs[@]}"} || true
                exit 1
            fi
            legacy_paths+=("$legacy")
            legacy_backups+=("$legacy_backup")
            legacy_pairs+=("$legacy" "$legacy_backup")
        fi
    done

    if ! render_ssh_hardening_dropin >"$SSH_HARDENING_DROPIN"; then
        error "Could not write ${SSH_HARDENING_DROPIN}"
        revert_ssh_hardening_dropin "$backup" || true
        exit 1
    fi

    for legacy in ${legacy_paths[@]+"${legacy_paths[@]}"}; do
        rm -f "$legacy"
    done

    if ! sshd -t; then
        error "SSH configuration test failed; reverting the SSH hardening drop-in ${SSH_HARDENING_DROPIN}"
        revert_ssh_hardening_dropin "$backup" ${legacy_pairs[@]+"${legacy_pairs[@]}"} || true
        exit 1
    fi

    if ! mismatches="$(common_sshd_effective_mismatches "permitrootlogin no" "passwordauthentication no" \
        "pubkeyauthentication yes" "permitemptypasswords no" "kbdinteractiveauthentication no" \
        "allowusers ${TARGET_USER}" "port ${SSH_PORT}")"; then
        error "sshd does not take the hardening values (sshd -T); reverting the SSH hardening drop-in ${SSH_HARDENING_DROPIN}"
        if [ -n "$mismatches" ]; then
            while IFS= read -r line; do
                error "  $line"
            done <<<"$mismatches"
        else
            error "  sshd -T failed"
        fi
        error "A drop-in in $(dirname "$SSH_HARDENING_DROPIN") that sorts first, or a line above the Include in /etc/ssh/sshd_config, sets them"
        revert_ssh_hardening_dropin "$backup" ${legacy_pairs[@]+"${legacy_pairs[@]}"} || true
        exit 1
    fi

    if ! common_systemd_running; then
        rm -f "$backup" ${legacy_backups[@]+"${legacy_backups[@]}"}
        for legacy in ${legacy_paths[@]+"${legacy_paths[@]}"}; do
            log "Removed the drop-in of an earlier version: ${legacy}"
        done
        warn "systemd is not available; restart the SSH service manually to apply the drop-in"
        log "SSH hardening drop-in written (port ${SSH_PORT})"
        return 0
    fi

    if ! restart_ssh_service; then
        error "Failed to restart the SSH service with the new configuration (port ${SSH_PORT}); the port may be in use"
        revert_ssh_hardening_dropin "$backup" ${legacy_pairs[@]+"${legacy_pairs[@]}"} || true
        if restart_ssh_service; then
            error "Previous SSH drop-in restored (${SSH_HARDENING_DROPIN}) and the SSH service is running again; the new settings are not applied"
        else
            error "The SSH service still does not start after restoring ${SSH_HARDENING_DROPIN}; check 'systemctl status ssh' and 'journalctl -u ssh' on the console"
        fi
        exit 1
    fi

    if command -v ss >/dev/null 2>&1 &&
        ! grep -Eq "[:.]${SSH_PORT}$" <<<"$(ss -H -ltn 2>/dev/null | awk '{ print $4 }' || true)"; then
        error "SSH restarted but is not listening on port ${SSH_PORT}; reverting the SSH hardening drop-in"
        revert_ssh_hardening_dropin "$backup" ${legacy_pairs[@]+"${legacy_pairs[@]}"} || true
        restart_ssh_service || true
        exit 1
    fi
    SSH_ROLLBACK_ACTIVE=true
    SSH_ROLLBACK_BACKUP="$backup"
    SSH_ROLLBACK_LEGACY_PAIRS=(${legacy_pairs[@]+"${legacy_pairs[@]}"})
    for legacy in ${legacy_paths[@]+"${legacy_paths[@]}"}; do
        log "Removed the drop-in of an earlier version: ${legacy}"
    done
    log "SSH hardening drop-in applied (port ${SSH_PORT})"
}

render_nftables_conf() {
    local port

    cat <<'NFT_HEAD'
#!/usr/sbin/nft -f
# Managed by optimize_vps_universal.sh. Only the table inet vps_universal is replaced;
# nftables tables of other services (for example Docker) are kept.
table inet vps_universal
delete table inet vps_universal

table inet vps_universal {
    chain input {
        type filter hook input priority filter; policy drop;

        iifname "lo" accept
        ct state established,related accept
        ct state invalid drop

        # ICMP and ICMPv6 for PMTU and NDP
        ip protocol icmp accept
        meta l4proto ipv6-icmp accept

        # SSH
NFT_HEAD
    printf '        tcp dport %s accept\n' "$SSH_PORT"
    for port in ${ALLOW_TCP[@]+"${ALLOW_TCP[@]}"}; do
        [ "$port" = "$SSH_PORT" ] || printf '        tcp dport %s accept\n' "$port"
    done
    for port in ${ALLOW_UDP[@]+"${ALLOW_UDP[@]}"}; do
        printf '        udp dport %s accept\n' "$port"
    done
    if $ALLOW_ESP; then
        printf '%s\n' '        meta l4proto esp accept'
    fi
    cat <<'NFT_INPUT_END'
    }
NFT_INPUT_END

    if $FORWARD; then
        cat <<'NFT_FORWARD'
    chain forward {
        type filter hook forward priority filter; policy accept;

        # Keep application and tunnel NAT working; detail rules stay with the VPN/Docker app.
        ct state established,related accept
        iifname { "wg*", "tun*", "tap*", "docker0", "br-*" } accept
        oifname { "wg*", "tun*", "tap*", "docker0", "br-*" } accept
    }

    chain postrouting {
        type nat hook postrouting priority srcnat; policy accept;

        iifname { "wg*", "tun*", "tap*", "docker0", "br-*" } oifname != "lo" masquerade
    }
NFT_FORWARD
    fi
    printf '}\n'
}

configure_firewall() {
    local conf_dir tmp_conf backup="" output status=0 applied=false
    local unit_was_enabled=false enabled_by_us=false

    section "Firewall (nftables)"

    if ! command -v nft >/dev/null 2>&1; then
        error "nft is not installed; install nftables and re-run the script"
        return 1
    fi

    conf_dir="$(dirname "$NFTABLES_CONF")"
    if ! install -d -m 0755 "$conf_dir"; then
        error "Could not create ${conf_dir}"
        return 1
    fi
    tmp_conf="$(mktemp "$conf_dir/.nftables-check.XXXXXX")" || {
        error "Could not allocate a temporary nftables configuration"
        return 1
    }
    if ! render_nftables_conf >"$tmp_conf"; then
        rm -f "$tmp_conf"
        error "Could not render the nftables configuration"
        return 1
    fi

    if ! output="$(nft -c -f "$tmp_conf" 2>&1)"; then
        rm -f "$tmp_conf"
        error "nftables configuration check failed; ${NFTABLES_CONF} was not changed"
        if [ -n "$output" ]; then
            printf '%s\n' "$output" | sed 's/^/    /' >&2
        fi
        return 1
    fi

    if [ -e "$NFTABLES_CONF" ]; then
        backup="$(mktemp)" || {
            rm -f "$tmp_conf"
            error "Could not allocate a backup for ${NFTABLES_CONF}"
            return 1
        }
        if ! cp -p "$NFTABLES_CONF" "$backup"; then
            rm -f "$tmp_conf" "$backup"
            error "Could not back up ${NFTABLES_CONF}"
            return 1
        fi
    fi

    chmod 644 "$tmp_conf"
    if ! mv -f "$tmp_conf" "$NFTABLES_CONF"; then
        rm -f "$tmp_conf" ${backup:+"$backup"}
        error "Could not write ${NFTABLES_CONF}"
        return 1
    fi

    if ! output="$(nft -f "$NFTABLES_CONF" 2>&1)"; then
        status=1
        error "Failed to apply the nftables configuration:"
        if [ -n "$output" ]; then
            printf '%s\n' "$output" | sed 's/^/    /' >&2
        fi
    else
        applied=true
    fi

    if [ "$status" -eq 0 ] && common_systemd_running; then
        if systemctl is-enabled --quiet nftables.service; then
            unit_was_enabled=true
        fi
        if ! output="$(systemctl enable nftables.service 2>&1)"; then
            error "Could not enable nftables.service for boot"
            [ -z "$output" ] || printf '%s\n' "$output" | sed 's/^/    /' >&2
            status=1
        else
            [ "$unit_was_enabled" = true ] || enabled_by_us=true
        fi
        if [ "$status" -eq 0 ]; then
            if ! output="$(systemctl start nftables.service 2>&1)"; then
                error "Could not start nftables.service"
                [ -z "$output" ] || printf '%s\n' "$output" | sed 's/^/    /' >&2
                status=1
            elif ! systemctl is-enabled --quiet nftables.service; then
                error "nftables.service is not enabled after enabling it"
                status=1
            elif ! systemctl is-active --quiet nftables.service; then
                error "nftables.service is not active after start"
                status=1
            fi
        fi
    elif [ "$status" -eq 0 ]; then
        warn "systemd is not available; nftables rules are active until reboot; load ${NFTABLES_CONF} manually (nft -f ${NFTABLES_CONF})"
    fi

    if [ "$status" -ne 0 ]; then
        if [ "$enabled_by_us" = true ]; then
            systemctl disable nftables.service >/dev/null 2>&1 || \
                warn "Could not restore the disabled state of nftables.service; check 'systemctl is-enabled nftables.service'"
        fi
        if [ -n "$backup" ]; then
            if cp -p "$backup" "$NFTABLES_CONF"; then
                rm -f "$backup"
                if $applied; then
                    nft delete table inet vps_universal >/dev/null 2>&1 || \
                        warn "Could not remove table inet vps_universal before restoring ${NFTABLES_CONF}; check 'nft list ruleset'"
                fi
                if nft -f "$NFTABLES_CONF" >/dev/null 2>&1; then
                    log "Restored the previous nftables configuration ${NFTABLES_CONF}"
                else
                    warn "Previous configuration restored to ${NFTABLES_CONF}, but nft -f could not apply it; check 'nft list ruleset'"
                fi
            else
                error "Could not restore ${NFTABLES_CONF}; its previous content is in ${backup}"
            fi
        else
            rm -f "$NFTABLES_CONF"
            if $applied; then
                nft delete table inet vps_universal >/dev/null 2>&1 || \
                    warn "Removed the failed ${NFTABLES_CONF}; could not remove table inet vps_universal; check 'nft list ruleset'"
            else
                warn "Removed the failed ${NFTABLES_CONF}; no previous nftables configuration existed"
            fi
        fi
        return "$status"
    fi
    rm -f "$backup"

    log "nftables rules applied (input drop, SSH ${SSH_PORT}/tcp)"
    if [ "${#ALLOW_TCP[@]}" -eq 0 ] && [ "${#ALLOW_UDP[@]}" -eq 0 ] && ! $ALLOW_ESP; then
        info "Only the SSH port is open; add --profile or --allow for VPN services"
    fi
    if $INSTALL_DOCKER || [[ " ${PROFILES[*]:-} " == *" docker "* ]]; then
        warn "Docker publishes container ports in its own netfilter rules; verify them with 'docker ps' and 'ss -tulpn'"
    fi
}

report_docker_published_ports() {
    local line output

    warn "Docker publishes container ports in its own netfilter rules and can bypass the host input firewall"
    warn "Verify published ports with: docker ps; ss -tulpn"

    if command -v docker >/dev/null 2>&1 && output="$(docker ps --format '{{.Names}} {{.Ports}}' 2>/dev/null)"; then
        if [ -n "$output" ]; then
            while IFS= read -r line; do
                warn "Docker running container: $line"
            done <<<"$output"
        else
            info "No running Docker containers with published ports at the moment"
        fi
    fi

    if command -v ss >/dev/null 2>&1 && output="$(ss -tulpn 2>/dev/null | grep -E 'docker|containerd|conmon' || true)"; then
        if [ -n "$output" ]; then
            while IFS= read -r line; do
                warn "Docker-related listener: $line"
            done <<<"$output"
        fi
    fi
}

print_summary() {
    local profiles_text="${PROFILES[*]:-none}"
    local tcp_text="${ALLOW_TCP[*]:-none}"
    local udp_text="${ALLOW_UDP[*]:-none}"

    section "Summary"
    log "Universal VPN host baseline completed"
    log "Target user: ${TARGET_USER}"
    log "Profiles: ${profiles_text}"
    log "TCP allowed (besides SSH ${SSH_PORT}/tcp): ${tcp_text}"
    log "UDP allowed: ${udp_text}"
    log "IPsec ESP protocol: ${ALLOW_ESP}"
    log "IPv4 forwarding/NAT: ${FORWARD}"
    log "IPv6 forwarding: ${FORWARD_IPV6}"
    log "qdisc / congestion control: ${QDISC} / bbr"
    resolve_swap_policy
    if [ "$SWAP_POLICY_SIZE_GB" -gt 0 ]; then
        log "Swap target: ${SWAP_POLICY_SIZE_GB}G (${SWAP_POLICY_MODE})"
    elif [ "$SWAP_POLICY_MODE" = "skip" ]; then
        log "Swap target: not created (disabled by flag)"
    else
        log "Swap target: not created (auto policy: RAM > 2 GiB or unknown; use --swap-size-gb N to override)"
    fi
    log "Docker CE: ${INSTALL_DOCKER}"
    log "Backports kernel: ${INSTALL_KERNEL_BACKPORTS}"
    log "Journald limit: ${INSTALL_JOURNALD_LIMIT}"
    log "Terminal profile: ${INSTALL_TERMINAL}"
    log "nft_tproxy module: ${ENABLE_TPROXY}"
    log "Firewall: nftables table inet vps_universal, input drop, SSH ${SSH_PORT}/tcp"

    if $INSTALL_DOCKER; then
        warn "Log out and back in before using Docker as ${TARGET_USER}"
        warn "Verify container port publications with 'docker ps' and 'ss -tulpn'"
    fi
    if $INSTALL_KERNEL_BACKPORTS && [ "${VERSION_ID:-}" = "12" ]; then
        warn "Reboot to boot the Backports kernel, then check 'uname -r'"
    fi
    if $ENABLE_TPROXY; then
        info "nft_tproxy is loaded; TPROXY routing rules are configured by the proxy software"
    fi
}

# configure_terminal: opt-in Noctalia LightGray terminal profile (Fish, Starship, kitty/
# fontconfig/atuin configs, JetBrainsMono Nerd Font and optional CLI helpers) for root and
# the target operator. Kept opt-in so the clean VPN host baseline stays minimal by default.
configure_terminal() {
    local user user_home status=0

    if ! $INSTALL_TERMINAL; then
        info "Skipping terminal profile; pass --terminal to install Fish, Starship and Noctalia LightGray configs"
        return 0
    fi
    section "Noctalia LightGray terminal profile"

    common_safe_install fish git curl fontconfig fonts-jetbrains-mono xz-utils || {
        warn "Terminal shell prerequisites were not fully installed"
        status=1
    }
    common_install_starship || {
        warn "Starship could not be installed"
        status=1
    }
    common_install_nerd_font || {
        warn "JetBrainsMono Nerd Font could not be installed"
        status=1
    }
    common_install_terminal_tools

    for user in root "$TARGET_USER"; do
        user_home="$(common_user_home "$user" 2>/dev/null || true)"
        if [ -z "$user_home" ] || [ ! -d "$user_home" ]; then
            warn "Home directory of ${user} is missing; terminal profile skipped for ${user}"
            status=1
            continue
        fi
        common_setup_fish "$user" "$user_home" vps || {
            warn "Fish configuration failed for ${user}"
            status=1
        }
        common_setup_bashrc "$user" "$user_home" vps || {
            warn "Bash configuration failed for ${user}"
            status=1
        }
    done
    if [ "$status" -eq 0 ]; then
        log "Noctalia LightGray terminal profile configured for root and ${TARGET_USER}"
    else
        warn "Terminal profile completed with warnings; review the messages above"
    fi
}

optimize_run_steps() {
    resolve_target_user

    if [ -r /etc/os-release ]; then
        # shellcheck disable=SC1091
        . /etc/os-release
    else
        error "/etc/os-release is missing"
        exit 1
    fi

    require_supported_debian_release
    validate_target_user
    preflight_system_checks
    confirm_execution
    warn_if_login_user_not_target_user

    install_base_packages
    configure_locales
    install_backports_kernel
    create_target_user_if_needed
    ensure_target_user_privileges
    configure_time_sync
    configure_terminal
    configure_unattended_upgrades
    configure_swap
    if $INSTALL_DOCKER; then
        install_docker_ce
    else
        info "Skipping Docker CE installation; pass --docker to install it"
    fi
    configure_sysctl
    configure_fail2ban
    if $INSTALL_JOURNALD_LIMIT; then
        configure_journald_limit
    fi
    validate_firewall_candidate
    configure_ssh_hardening
    if ! configure_firewall; then
        rollback_ssh_hardening_after_firewall_failure || true
        exit 1
    fi
    commit_ssh_hardening_rollback
    if $INSTALL_DOCKER; then
        report_docker_published_ports
    fi
    print_summary
}

optimize_main() {
    parse_args "$@"

if [[ $EUID -ne 0 ]]; then
    error "This script must be run as root (use sudo)"
    exit 1
fi

    optimize_run_steps
}

# shellcheck disable=SC2317
if [[ "${OPTIMIZE_SOURCE_ONLY:-0}" = "1" ]]; then
    return 0 2>/dev/null || exit 0
fi

optimize_main "$@"
