#!/usr/bin/env bash
# shellcheck disable=SC1091
set -Eeuo pipefail

export LC_ALL=C
export LANG=C

SCRIPT_VERSION="1.0.0"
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
Unattended-Upgrade::Allowed-Origins {
    "${distro_id}:${distro_codename}-security";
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
fi

if ! declare -F common_apt_get >/dev/null; then
common_apt_get() {
    DEBIAN_FRONTEND=noninteractive apt-get \
        -o "DPkg::Lock::Timeout=${COMMON_APT_LOCK_TIMEOUT:-300}" \
        -o Acquire::Retries=3 -o Dpkg::Use-Pty=0 "$@"
}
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
common_apt_sources_changed() {
    COMMON_APT_INDEX_FRESH=0
}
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
common_package_installed_from() {
    local release="${1:-}"
    local package version
    shift || true

    [ -n "$release" ] && [ $# -gt 0 ] || return 1
    for package in "$@"; do
        version="$(dpkg-query -W -f='${Version}' "$package" 2>/dev/null)" || return 1
        [ -n "$version" ] || return 1
        LC_ALL=C apt-cache madison "$package" 2>/dev/null | \
            awk -F'|' -v suite=" ${release}/" -v version="$version" \
                'index($3, suite) { gsub(/[[:space:]]/, "", $2); if ($2 == version) found = 1 } END { exit !found }' || return 1
    done
}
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
common_install_from_release() {
    local release="${1:-}"
    shift || true

    [ -n "$release" ] && [ $# -gt 0 ] || return 1
    common_safe_install -t "$release" "$@" && common_package_installed_from "$release" "$@"
}
fi

if ! declare -F common_systemd_running >/dev/null; then
common_systemd_running() {
    command -v systemctl >/dev/null 2>&1 && [ -d /run/systemd/system ]
}
common_system_clock_synchronized() {
    [ "$(timedatectl show -p NTPSynchronized --value 2>/dev/null)" = yes ]
}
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
common_remove_temp_dirs() {
    local dir

    for dir in ${COMMON_TEMP_DIRS[@]+"${COMMON_TEMP_DIRS[@]}"}; do
        [ ! -d "$dir" ] || rm -rf -- "$dir"
    done
    COMMON_TEMP_DIRS=()
}
common_keep_temp_dir() {
    local dir kept=()

    for dir in ${COMMON_TEMP_DIRS[@]+"${COMMON_TEMP_DIRS[@]}"}; do
        [ "$dir" = "${1:-}" ] || kept+=("$dir")
    done
    COMMON_TEMP_DIRS=(${kept[@]+"${kept[@]}"})
}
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
common_apt_key_pin() {
    case "${1:-}" in
        docker) printf '%s %s\n' https://download.docker.com/linux/debian/gpg 9DC858229FC7DD38854AE2D88D81803C0EBFCD88 ;;
        nvidia-container-toolkit) printf '%s %s\n' https://nvidia.github.io/libnvidia-container/gpgkey C95B321B61E88C1809C4F759DDCAE044F796ECB0 ;;
        *) return 1 ;;
    esac
}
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
    if [ "$status" -ne 0 ] || ! install -m 644 "$tmp_dir/keyring" "$keyring"; then
        rm -rf "$tmp_dir"
        error "Could not write the APT key $keyring"
        return 1
    fi
    rm -rf "$tmp_dir"
}
fi

if ! declare -F common_sshd_effective_mismatches >/dev/null; then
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

TARGET_USER=""
ADDUSER_BIN="/usr/sbin/adduser"
# The hardening drop-in sorts before other drop-ins; earlier versions of the Amnezia profile
# wrote 00-amnezia-host-hardening.conf and 99-amnezia-host-hardening.conf.
SSH_HARDENING_DROPIN="/etc/ssh/sshd_config.d/00-vps-universal-hardening.conf"
SSH_LEGACY_HARDENING_DROPINS=(
    "/etc/ssh/sshd_config.d/00-amnezia-host-hardening.conf"
    "/etc/ssh/sshd_config.d/99-amnezia-host-hardening.conf"
)
SYSCTL_CONF_FILE="/etc/sysctl.d/99-vps-universal.conf"
MODULES_LOAD_FILE="/etc/modules-load.d/99-vps-universal.conf"
SWAPFILE_PATH="/swapfile"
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
INSTALL_DOCKER=false
INSTALL_KERNEL_BACKPORTS=false
INSTALL_JOURNALD_LIMIT=false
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
Fail2Ban, adaptive sysctl (BBR + qdisc), nftables firewall, optional swap and Docker CE.
It does not install or configure VPN protocols (WireGuard, AmneziaWG, Xray, OpenVPN, IPsec)
or a development stack, shell prompt customization, or maintenance helper scripts.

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
                                  amnezia  (tcp/443, udp/8443 + forward/NAT)
                                  xray     (tcp/443)
                                  openvpn  (udp/1194 + forward/NAT)
                                  ipsec    (udp/500, udp/4500, ESP)
                                  docker   (forward/NAT for container networks)
  --forward                     Enable IPv4 forwarding and tunnel masquerading/NAT
  --forward-ipv6                Enable IPv6 forwarding (off by default)
  --tproxy                      Load nft_tproxy for manual TPROXY setups
  --qdisc <fq|fq_codel>         Queue discipline for BBR (default: fq)
  --kernel-backports            Debian 12: install kernel and headers from bookworm-backports
  --swap-size-gb <N>            Create /swapfile of N GiB (default: no swap)
  --skip-swap                   Do not create swap (compatibility flag)
  --docker                      Install vanilla Docker CE and add the operator to docker group
  --journald-limit              Limit the systemd journal to 500M
  --yes                         Run without confirmation
  --version                     Print the script version and exit
  --help, -h                    Show this help and exit

Without --profile or --allow only the SSH port is opened. Profiles define ports and forwarding
only; the VPN service itself is installed and configured separately.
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
    [[ "$port" =~ ^[0-9]+$ ]] && [ "$port" -ge 1 ] && [ "$port" -le 65535 ]
}

validate_swap_size_gb() {
    [[ "${1:-}" =~ ^[1-9][0-9]*$ ]]
}

validate_qdisc() {
    case "${1:-}" in
    fq | fq_codel) return 0 ;;
    *) return 1 ;;
    esac
}

validate_profile() {
    case "${1:-}" in
    wireguard | amnezia | xray | openvpn | ipsec | docker) return 0 ;;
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
    amnezia)
        add_allow_port tcp 443
        add_allow_port udp 8443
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
                error "Unsupported profile: $2. Use wireguard, amnezia, xray, openvpn, ipsec or docker."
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
        --skip-swap)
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

    if [ -n "$SSH_PUBLIC_KEY_FILE" ] && [ ! -f "$SSH_PUBLIC_KEY_FILE" ]; then
        error "SSH public key file not found: ${SSH_PUBLIC_KEY_FILE}"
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

confirm_execution() {
    local swap_text="no"

    if $ASSUME_YES; then
        return 0
    fi

    if ! $SKIP_SWAP && [ "$SWAP_SIZE_GB" -gt 0 ]; then
        swap_text="${SWAP_SIZE_GB} GiB"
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
        return 0
    fi

    if ! $CREATE_USER; then
        error "User ${TARGET_USER} does not exist. Re-run with --create-user to provision it."
        exit 1
    fi

    return 0
}

user_home_for() {
    common_user_home "${1:-}"
}

target_user_has_authorized_keys() {
    local username="$1"
    local user_home
    local keys_file

    user_home="$(user_home_for "$username")" || return 1
    [ -n "$user_home" ] || return 1

    keys_file="$user_home/.ssh/authorized_keys"
    [ -s "$keys_file" ] || return 1
    grep -Eq '^[[:space:]]*(ssh-|ecdsa-|sk-)' "$keys_file"
}

resolve_authorized_keys_source() {
    local candidate_user="${SUDO_USER:-}"
    local candidate_path=""

    if [ -n "$SSH_PUBLIC_KEY_FILE" ] && [ -f "$SSH_PUBLIC_KEY_FILE" ]; then
        printf '%s\n' "$SSH_PUBLIC_KEY_FILE"
        return 0
    fi

    if [ -n "$candidate_user" ] && [ "$candidate_user" != "root" ]; then
        candidate_path="$(user_home_for "$candidate_user" 2>/dev/null || true)/.ssh/authorized_keys"
        if [ -f "$candidate_path" ]; then
            printf '%s\n' "$candidate_path"
            return 0
        fi
    fi

    return 1
}

append_authorized_keys_unique() {
    local source_keys="$1"
    local target_keys="$2"
    local source_line=""

    touch "$target_keys"
    chmod 600 "$target_keys"

    while IFS= read -r source_line || [ -n "$source_line" ]; do
        [ -n "$source_line" ] || continue
        if ! grep -Fqx "$source_line" "$target_keys"; then
            printf '%s\n' "$source_line" >>"$target_keys"
        fi
    done <"$source_keys"
}

append_authorized_key_line_unique() {
    local source_key="$1"
    local target_keys="$2"

    touch "$target_keys"
    chmod 600 "$target_keys"

    if ! grep -Fqx "$source_key" "$target_keys"; then
        printf '%s\n' "$source_key" >>"$target_keys"
    fi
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
        read -r -p "SSH Public Key: " SSH_PUBLIC_KEY || true
        if [ -z "$SSH_PUBLIC_KEY" ]; then
            error "SSH public key cannot be empty when creating a new user without a key source"
            exit 1
        fi
    fi

    "$ADDUSER_BIN" --gecos "" --disabled-password "$TARGET_USER"
    user_home="$(user_home_for "$TARGET_USER")"
    install -d -m 700 -o "$TARGET_USER" -g "$TARGET_USER" "$user_home/.ssh"
    if [ -n "$SSH_PUBLIC_KEY" ]; then
        append_authorized_key_line_unique "$SSH_PUBLIC_KEY" "$user_home/.ssh/authorized_keys"
    else
        append_authorized_keys_unique "$source_keys" "$user_home/.ssh/authorized_keys"
    fi
    chown "$TARGET_USER:$TARGET_USER" "$user_home/.ssh/authorized_keys"

    log "Created user ${TARGET_USER}"
    log "SSH authorized_keys prepared for ${TARGET_USER}"
}

ensure_passwordless_sudo() {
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
    common_safe_install ca-certificates curl sudo gnupg lsb-release iproute2 nftables fail2ban python3-systemd unattended-upgrades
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
    local swap_size_mib

    section "Swap baseline"

    if $SKIP_SWAP; then
        info "Skipping swap creation by request"
        return 0
    fi

    if [ "${SWAP_SIZE_GB:-0}" -eq 0 ]; then
        info "Swap creation is disabled by default; pass --swap-size-gb N to create /swapfile"
        return 0
    fi

    if swapon --show --noheadings 2>/dev/null | grep -q .; then
        log "Active swap already detected; leaving existing swap in place"
        return 0
    fi

    if [ -e "$SWAPFILE_PATH" ]; then
        warn "${SWAPFILE_PATH} already exists but no active swap was detected; leaving it unchanged to avoid clobbering data"
        warn "Review ${SWAPFILE_PATH} manually if you still want a ${SWAP_SIZE_GB}G swapfile"
        return 0
    fi

    swap_size_mib=$((SWAP_SIZE_GB * 1024))
    progress "Creating ${SWAP_SIZE_GB}G swapfile at ${SWAPFILE_PATH}"
    if command -v fallocate >/dev/null 2>&1; then
        fallocate -l "${SWAP_SIZE_GB}G" "$SWAPFILE_PATH"
    else
        dd if=/dev/zero of="$SWAPFILE_PATH" bs=1M count="${swap_size_mib}" status=progress
    fi

    chmod 600 "$SWAPFILE_PATH"
    mkswap "$SWAPFILE_PATH" >/dev/null
    swapon "$SWAPFILE_PATH"

    if ! grep -qE "^[[:space:]]*${SWAPFILE_PATH}[[:space:]]+none[[:space:]]+swap[[:space:]]" "$FSTAB_FILE"; then
        printf '%s none swap sw 0 0\n' "$SWAPFILE_PATH" >>"$FSTAB_FILE"
    fi

    log "Swapfile enabled (${SWAP_SIZE_GB}G)"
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
    common_safe_install docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin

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
    local modules=(tcp_bbr tun wireguard)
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
    sysctl -e -p "$SYSCTL_CONF_FILE" >/dev/null 2>&1 || true
    log "Sysctl baseline applied (${QDISC}, BBR, RAM ${total_ram_kb:-unknown} kB)"
}

render_fail2ban_jail() {
    cat <<FAIL2BAN_EOF
[DEFAULT]
bantime = 3600
findtime = 600
maxretry = 5
backend = systemd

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

    if common_systemd_running; then
        service_unit_enable_now fail2ban.service || service_unit_start fail2ban.service || true
        systemctl restart fail2ban.service >/dev/null 2>&1 || true
    fi

    log "Fail2Ban configured for SSH (port ${SSH_PORT})"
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

configure_ssh_hardening() {
    local backup=""
    local legacy legacy_backup
    local legacy_paths=()
    local legacy_backups=()
    local mismatches line

    section "SSH hardening"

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
                revert_ssh_hardening_dropin "$backup" ${legacy_paths[@]+"${legacy_paths[@]}"} ${legacy_backups[@]+"${legacy_backups[@]}"} || true
                exit 1
            fi
            legacy_paths+=("$legacy")
            legacy_backups+=("$legacy_backup")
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
        revert_ssh_hardening_dropin "$backup" ${legacy_paths[@]+"${legacy_paths[@]}"} ${legacy_backups[@]+"${legacy_backups[@]}"} || true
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
        revert_ssh_hardening_dropin "$backup" ${legacy_paths[@]+"${legacy_paths[@]}"} ${legacy_backups[@]+"${legacy_backups[@]}"} || true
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
        revert_ssh_hardening_dropin "$backup" ${legacy_paths[@]+"${legacy_paths[@]}"} ${legacy_backups[@]+"${legacy_backups[@]}"} || true
        if restart_ssh_service; then
            error "Previous SSH drop-in restored (${SSH_HARDENING_DROPIN}) and the SSH service is running again; the new settings are not applied"
        else
            error "The SSH service still does not start after restoring ${SSH_HARDENING_DROPIN}; check 'systemctl status ssh' and 'journalctl -u ssh' on the console"
        fi
        exit 1
    fi

    rm -f "$backup" ${legacy_backups[@]+"${legacy_backups[@]}"}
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
    local conf_dir tmp_conf backup="" output nft_tmp="" status=0

    section "Firewall (nftables)"

    if ! command -v nft >/dev/null 2>&1; then
        error "nft is not installed; install nftables and re-run the script"
        exit 1
    fi

    conf_dir="$(dirname "$NFTABLES_CONF")"
    if ! install -d -m 0755 "$conf_dir"; then
        error "Could not create ${conf_dir}"
        exit 1
    fi
    tmp_conf="$(mktemp "$conf_dir/.nftables-check.XXXXXX")" || {
        error "Could not allocate a temporary nftables configuration"
        exit 1
    }
    if ! render_nftables_conf >"$tmp_conf"; then
        rm -f "$tmp_conf"
        error "Could not render the nftables configuration"
        exit 1
    fi

    if ! output="$(nft -c -f "$tmp_conf" 2>&1)"; then
        rm -f "$tmp_conf"
        error "nftables configuration check failed; ${NFTABLES_CONF} was not changed"
        if [ -n "$output" ]; then
            printf '%s\n' "$output" | sed 's/^/    /' >&2
        fi
        exit 1
    fi

    if [ -e "$NFTABLES_CONF" ]; then
        backup="$(mktemp)" || {
            rm -f "$tmp_conf"
            error "Could not allocate a backup for ${NFTABLES_CONF}"
            exit 1
        }
        if ! cp -p "$NFTABLES_CONF" "$backup"; then
            rm -f "$tmp_conf" "$backup"
            error "Could not back up ${NFTABLES_CONF}"
            exit 1
        fi
    fi

    chmod 644 "$tmp_conf"
    if ! mv -f "$tmp_conf" "$NFTABLES_CONF"; then
        rm -f "$tmp_conf" ${backup:+"$backup"}
        error "Could not write ${NFTABLES_CONF}"
        exit 1
    fi

    if ! output="$(nft -f "$NFTABLES_CONF" 2>&1)"; then
        status=1
        error "Failed to apply the nftables configuration:"
        if [ -n "$output" ]; then
            printf '%s\n' "$output" | sed 's/^/    /' >&2
        fi
        if [ -n "$backup" ]; then
            if cp -p "$backup" "$NFTABLES_CONF"; then
                rm -f "$backup"
                if nft -f "$NFTABLES_CONF" >/dev/null 2>&1; then
                    log "Restored the previous nftables configuration ${NFTABLES_CONF}"
                else
                    warn "Previous configuration restored to ${NFTABLES_CONF}, but nft -f could not apply it; check 'nft list ruleset'"
                fi
            else
                error "Could not restore ${NFTABLES_CONF}; its previous content is in ${backup}"
            fi
        else
            rm -f "$NFTABLES_CONF" "$nft_tmp"
            warn "Removed the failed ${NFTABLES_CONF}; no previous nftables configuration existed"
        fi
        exit "$status"
    fi
    rm -f "$backup"

    if common_systemd_running; then
        systemctl enable nftables.service >/dev/null 2>&1 || warn "Could not enable nftables.service for boot"
    fi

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
    if $SKIP_SWAP || [ "$SWAP_SIZE_GB" -eq 0 ]; then
        log "Swap target: not created"
    else
        log "Swap target: ${SWAP_SIZE_GB}G"
    fi
    log "Docker CE: ${INSTALL_DOCKER}"
    log "Backports kernel: ${INSTALL_KERNEL_BACKPORTS}"
    log "Journald limit: ${INSTALL_JOURNALD_LIMIT}"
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
    confirm_execution
    warn_if_login_user_not_target_user

    install_base_packages
    configure_locales
    install_backports_kernel
    create_target_user_if_needed
    ensure_target_user_privileges
    configure_time_sync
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
    configure_ssh_hardening
    configure_firewall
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
