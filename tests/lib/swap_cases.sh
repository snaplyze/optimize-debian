#!/usr/bin/env bash
# Shared swap test cases sourced by tests/test_vps.sh and tests/test_mini_pc.sh.
# Every case uses run_case and the assertion helpers of the sourcing test file.
# shellcheck shell=bash disable=SC2016
# Mocks for the swap step: the swap file and fstab live in the temporary tree, and the swap
# binaries are scripts (SWAPON_BIN and the others are variables) over a registry of active swaps
# ($SWAPS, lines "name bytes"). SWAPOFF_FAIL / FALLOCATE_FAIL make them fail.
SWAP_MOCKS='
    SWAPFILE_PATH="$T/swapfile"
    FSTAB_FILE="$T/fstab"
    SWAPS="$T/swaps"
    : > "$SWAPS"
    printf "UUID=abc / ext4 defaults 0 1\n" > "$FSTAB_FILE"
    export EVENTS SWAPS
    SWAPON_BIN="$T/swapon"
    SWAPOFF_BIN="$T/swapoff"
    MKSWAP_BIN="$T/mkswap"
    FALLOCATE_BIN="$T/fallocate"
    cat > "$SWAPON_BIN" <<"MOCK"
#!/bin/sh
case "$*" in
    "--show=NAME --noheadings") awk "{ print \$1 }" "$SWAPS" ;;
    "--show --noheadings --bytes") awk "{ print \$1, \"file\", \$2, 0, -2 }" "$SWAPS" ;;
    /*) echo "swapon $1" >> "$EVENTS"; printf "%s %s\n" "$1" "$(stat -c %s "$1")" >> "$SWAPS" ;;
    *) exit 2 ;;
esac
MOCK
    cat > "$SWAPOFF_BIN" <<"MOCK"
#!/bin/sh
echo "swapoff $1" >> "$EVENTS"
[ -z "${SWAPOFF_FAIL:-}" ] || { echo "swapoff: $1: Cannot allocate memory" >&2; exit 1; }
awk -v p="$1" "\$1 != p" "$SWAPS" > "$SWAPS.new"
mv "$SWAPS.new" "$SWAPS"
MOCK
    cat > "$MKSWAP_BIN" <<"MOCK"
#!/bin/sh
echo "mkswap $1" >> "$EVENTS"
MOCK
    cat > "$FALLOCATE_BIN" <<"MOCK"
#!/bin/sh
echo "fallocate $*" >> "$EVENTS"
[ -z "${FALLOCATE_FAIL:-}" ] || exit 1
truncate -s "$2" "$3"
MOCK
    chmod +x "$SWAPON_BIN" "$SWAPOFF_BIN" "$MKSWAP_BIN" "$FALLOCATE_BIN"
    dd() {
        local arg count=0 out=""
        for arg in "$@"; do
            case "$arg" in of=*) out="${arg#of=}" ;; count=*) count="${arg#count=}" ;; esac
        done
        event "dd count=$count"
        truncate -s "${count}G" "$out"
    }
    # An active swap file of $1 (a size for truncate) with $2 lines in fstab.
    seed_swapfile() {
        local n
        truncate -s "$1" "$SWAPFILE_PATH"
        printf "%s %s\n" "$SWAPFILE_PATH" "$(stat -c %s "$SWAPFILE_PATH")" >> "$SWAPS"
        for ((n = 0; n < $2; n++)); do printf "%s none swap sw 0 0\n" "$SWAPFILE_PATH" >> "$FSTAB_FILE"; done
    }
    fstab_swap_lines() { grep -c "^$SWAPFILE_PATH " "$FSTAB_FILE" || true; }
    assert_one_fstab_line() {
        [ "$(fstab_swap_lines)" = 1 ] || die "fstab must have exactly one swap file line: $(cat "$FSTAB_FILE")"
        grep -Fxq "UUID=abc / ext4 defaults 0 1" "$FSTAB_FILE" || die "other fstab lines must stay: $(cat "$FSTAB_FILE")"
    }
'

test_swap_active_file_of_the_right_size_is_kept() {
    run_case "$SWAP_MOCKS"'
        seed_swapfile 2G 2
        inode="$(stat -c %i "$SWAPFILE_PATH")"
        run_status setup_swap_file 2
        assert_rc 0 "an active swap file of the right size"
        assert_out "keeping it" "the kept swap file must be said"
        assert_no_event_matches "^(swapoff|mkswap|swapon|fallocate|dd) "
        [ "$(stat -c %i "$SWAPFILE_PATH")" = "$inode" ] || die "the swap file must not be recreated"
        assert_one_fstab_line
    '
}

test_swap_active_file_of_another_size_is_recreated() {
    run_case "$SWAP_MOCKS"'
        seed_swapfile 1G 1
        run_status setup_swap_file 2
        assert_rc 0 "an active swap file of another size"
        [ "$(event_log)" = "swapoff $SWAPFILE_PATH|fallocate -l 2G $SWAPFILE_PATH|mkswap $SWAPFILE_PATH|swapon $SWAPFILE_PATH|" ] || \
            die "expected swapoff, new file, mkswap, swapon in this order: $(event_log)"
        [ "$(stat -c %s "$SWAPFILE_PATH")" = $((2 * 1024 * 1024 * 1024)) ] || die "the new swap file must have the new size"
        [ "$(stat -c %a "$SWAPFILE_PATH")" = 600 ] || die "the swap file must be 600"
        assert_one_fstab_line
    '
}

test_swap_failed_swapoff_keeps_the_active_file() {
    run_case "$SWAP_MOCKS"'
        seed_swapfile 1G 1
        export SWAPOFF_FAIL=1
        run_status setup_swap_file 2
        assert_rc 0 "a failed swapoff must not stop the script"
        assert_out "Could not turn off" "the failed swapoff must be warned about"
        assert_event "swapoff $SWAPFILE_PATH"
        assert_no_event_matches "^(mkswap|swapon|fallocate|dd) "
        [ "$(stat -c %s "$SWAPFILE_PATH")" = $((1024 * 1024 * 1024)) ] || die "the active swap file must stay as it was"
        grep -Fxq "$SWAPFILE_PATH 1073741824" "$SWAPS" || die "the swap must stay active"
        assert_one_fstab_line
    '
}

test_swap_created_once_and_kept_on_a_second_run() {
    run_case "$SWAP_MOCKS"'
        run_status setup_swap_file 2
        assert_rc 0 "no swap yet"
        [ "$(event_log)" = "fallocate -l 2G $SWAPFILE_PATH|mkswap $SWAPFILE_PATH|swapon $SWAPFILE_PATH|" ] || \
            die "expected a new file, mkswap, swapon: $(event_log)"
        assert_no_event_matches "^swapoff "
        assert_one_fstab_line
        # The second run changes nothing.
        : > "$EVENTS"
        run_status setup_swap_file 2
        assert_rc 0 "a second run"
        assert_no_event_matches "^(swapoff|mkswap|swapon|fallocate|dd) "
        assert_out "keeping it" "the second run must keep the swap file"
        assert_one_fstab_line
    '
}

test_swap_falls_back_to_dd() {
    run_case "$SWAP_MOCKS"'
        export FALLOCATE_FAIL=1
        run_status setup_swap_file 2
        assert_rc 0 "fallocate unavailable"
        assert_event "dd count=2"
        assert_event "mkswap $SWAPFILE_PATH"
        assert_event "swapon $SWAPFILE_PATH"
        assert_one_fstab_line
    '
}

test_swap_review_cases() {
    # A kept file gets mode 600: swapped-out memory must not be readable by others.
    run_case "$SWAP_MOCKS"'
        seed_swapfile 2G 1
        chmod 644 "$SWAPFILE_PATH"
        setup_swap_file 2 > "$T/out" 2>&1
        [ "$(stat -c %a "$SWAPFILE_PATH")" = 600 ] || die "a kept swap file must become 600"
        [ "$SWAP_FILE_STATE" = kept ] || die "the state must be kept, got $SWAP_FILE_STATE"
    '
    # The operator swap line with its own fields and options stays as it is.
    run_case "$SWAP_MOCKS"'
        seed_swapfile 2G 0
        printf "%s swap swap defaults,pri=5 0 0\n" "$SWAPFILE_PATH" >> "$FSTAB_FILE"
        run_status setup_swap_file 2
        assert_rc 0 "an operator fstab line"
        grep -Fxq "$SWAPFILE_PATH swap swap defaults,pri=5 0 0" "$FSTAB_FILE" || die "the operator fstab line must stay: $(cat "$FSTAB_FILE")"
        assert_one_fstab_line
    '
    # An fstab without a final newline gets ours on a line of its own.
    run_case "$SWAP_MOCKS"'
        printf "UUID=abc / ext4 defaults 0 1" > "$FSTAB_FILE"
        setup_swap_file 2 > "$T/out" 2>&1
        assert_one_fstab_line
        [ "$SWAP_FILE_STATE" = created ] || die "the state must be created, got $SWAP_FILE_STATE"
    '
    # A failed swapoff leaves the state unchanged for the messages of the caller.
    run_case "$SWAP_MOCKS"'
        seed_swapfile 1G 1
        export SWAPOFF_FAIL=1
        setup_swap_file 2 >/dev/null 2>&1
        [ "$SWAP_FILE_STATE" = unchanged ] || die "the state must be unchanged, got $SWAP_FILE_STATE"
    '
    # Something that is not a regular file is left alone.
    run_case "$SWAP_MOCKS"'
        mkdir "$SWAPFILE_PATH"
        run_status setup_swap_file 2
        assert_rc 0 "a directory at the swap file path"
        assert_out "not a regular file" "the skipped path must be named"
        assert_no_event_matches "^(swapoff|mkswap|swapon|fallocate|dd) "
        [ -d "$SWAPFILE_PATH" ] || die "the directory must stay"
    '
}
