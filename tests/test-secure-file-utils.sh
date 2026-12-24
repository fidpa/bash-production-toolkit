#!/bin/bash
# Copyright (c) 2025 Marc Allgeier (fidpa)
# SPDX-License-Identifier: MIT
# https://github.com/fidpa/bash-production-toolkit
#
# Tests for src/foundation/secure-file-utils.sh: where the temp file is
# created, whose temp directory is trusted, what sudo leaves behind, and which
# paths and variable names the library leaves to the script.
#
# sudo is always replaced by a function that only records its arguments.
#
# Usage:
#   bash tests/test-secure-file-utils.sh

set -uo pipefail

TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TOOLKIT="${TESTS_DIR}/../src"

WORK_DIR=$(mktemp -d) || exit 1
trap 'chmod -R u+rwX "$WORK_DIR"; rm -rf "$WORK_DIR"' EXIT

# Own TMPDIR: the shared directory under /tmp takes no part in the test
export TMPDIR="${WORK_DIR}/tmp"
mkdir "$TMPDIR"

source "${TESTS_DIR}/lib/assert.sh"
unset STATE_DIRECTORY
source "${TOOLKIT}/foundation/secure-file-utils.sh"

LOG="${WORK_DIR}/log"
OUT="${WORK_DIR}/out"
mkdir "$OUT"

echo "== the temp file lies next to the target =="
MV_SOURCE=""
mv() { MV_SOURCE="$1"; command mv "$@"; }
printf 'old' >"${OUT}/app.conf"
sfu_write_file "new" "${OUT}/app.conf" 644
assert_rc 0 "$?" "write succeeds"
assert_eq "$OUT" "$(dirname "$MV_SOURCE")" "temp file is in the target's directory"
assert_eq "new" "$(cat "${OUT}/app.conf")" "content is replaced"
assert_eq "644" "$(stat -c '%a' "${OUT}/app.conf")" "mode is set"
ln -s app.conf "${OUT}/link"
sfu_append_file "more" "${OUT}/link"
assert_eq "$OUT" "$(dirname "$MV_SOURCE")" "copy-and-replace append uses the target's directory too"
unset -f mv

echo "== a failed write leaves the old content and no temp file =="
printf 'old' >"${OUT}/keep"
sfu_write_file "new" "${OUT}/keep" "not-a-mode" 2>/dev/null
assert_rc 1 "$?" "write fails"
assert_eq "old" "$(cat "${OUT}/keep")" "old content is still there"
assert_eq "" "$(find "$OUT" -name '.sfu.*')" "no temp file is left"

echo "== a temp file swapped for a symlink during the write hits nothing =="
# What another user can do who may write in the target directory
swap_temp_file() {
    local temp_file
    temp_file=$(find "$OUT" -name '.sfu.*' -type f)
    [[ -n "$temp_file" ]] && ln -sf "${WORK_DIR}/victim" "$temp_file"
}
printf "secret" >"${WORK_DIR}/victim"
chmod 600 "${WORK_DIR}/victim"
if [[ -e /proc/self/fd ]]; then
    ln -sf app.conf "${OUT}/link"
    # The symlink is there before the file is opened for writing
    mktemp() {
        local path
        path=$(command mktemp "$@")
        ln -sf "${WORK_DIR}/victim" "$path"
        echo "$path"
    }
    sfu_write_file "attack" "${OUT}/swapped" 644 2>/dev/null
    assert_rc 1 "$?" "write refuses an existing temp file"
    sfu_append_file "attack" "${OUT}/link" 2>/dev/null
    assert_rc 1 "$?" "so does the append"
    unset -f mktemp
    assert_eq "secret" "$(cat "${WORK_DIR}/victim")" "content does not go through the symlink"
    chmod() { swap_temp_file; command chmod "$@"; }
    sfu_write_file "attack" "${OUT}/swapped" 644 >/dev/null 2>&1
    unset -f chmod
    assert_eq "600" "$(stat -c '%a' "${WORK_DIR}/victim")" "chmod does not follow the symlink"
    ln -sf app.conf "${OUT}/link"
    cat() { swap_temp_file; command cat "$@"; }
    sfu_append_file "attack" "${OUT}/link" >/dev/null 2>&1
    unset -f cat
    assert_eq "secret" "$(cat "${WORK_DIR}/victim")" "neither does the append"
    rm -f "${OUT}/swapped" "${OUT}/link"
else
    echo "  SKIP: needs /proc"
fi

echo "== a directory as target is refused =="
mkdir "${OUT}/dir"
sfu_write_file "x" "${OUT}/dir" 2>/dev/null
assert_rc 1 "$?" "sfu_write_file refuses a directory"
sfu_append_file "x" "${OUT}/dir" 2>/dev/null
assert_rc 1 "$?" "sfu_append_file refuses a directory"
assert_eq "" "$(find "${OUT}/dir" -type f)" "nothing was written into it"

echo "== a signal during the write leaves no temp file =="
# Prints the number of temp files at the moment of the signal
# shellcheck disable=SC2016  # Expanded by the child
output=$("$BASH" -c '
    source "$1"
    sfu_setup_wd_protection
    mv() { find . -name ".sfu.*" | grep -c ""; kill -TERM "$$"; sleep 5; }
    cd "$2"
    sfu_write_file "x" "interrupted"
' _ "${TOOLKIT}/foundation/secure-file-utils.sh" "$OUT" 2>/dev/null)
assert_eq "1" "$output" "a temp file existed when the signal arrived"
assert_eq "" "$(find "$OUT" -name '.sfu.*')" "interrupted write is cleaned up"

echo "== PID stays free for the script =="
# shellcheck disable=SC2016  # Expanded by the child
output=$("$BASH" -c 'source "$1"; sleep 0 & PID=$!; [[ "$PID" == "$!" ]] && echo free' \
    _ "${TOOLKIT}/foundation/secure-file-utils.sh" 2>&1)
assert_eq "free" "$output" "PID=\$! works after sourcing"
for library in secure-file-utils.sh logging.sh simple-logging.sh; do
    # shellcheck disable=SC2016  # Expanded by the child
    output=$(LOG_FILE="${WORK_DIR}/own.log" "$BASH" -c '
        source "$1"
        [[ "$1" != */secure-file-utils.sh ]] || sfu_setup_wd_protection
        SCRIPT_NAME=own; SCRIPT_PATH=/own; SCRIPT_DIR=/dir
        echo "$SCRIPT_NAME $SCRIPT_PATH $SCRIPT_DIR"' _ "${TOOLKIT}/foundation/${library}" 2>&1)
    assert_eq "own /own /dir" "$output" "${library}: so do SCRIPT_NAME, SCRIPT_PATH and SCRIPT_DIR"
done

echo "== sfu_validate_path =="
sfu_validate_path "${OUT}/x" "$OUT"
assert_rc 0 "$?" "a path below the base is accepted"
sfu_validate_path "${OUT}/../x" "$OUT" 2>/dev/null
assert_rc 1 "$?" "one that leaves it is refused"
sfu_validate_path "${OUT}x" "$OUT" 2>/dev/null
assert_rc 1 "$?" "so is a sibling with the same prefix"
sfu_validate_path "${OUT}/x" /
assert_rc 0 "$?" "the base / accepts every path"
error=$(sfu_validate_path "${OUT}/x" 2>&1)
assert_rc 1 "$?" "without a base nothing is accepted"
assert_contains "$error" "base path is missing" "and the error says why"

echo "== cleanup leaves the files of a second instance alone =="
mkdir "$SECURE_TEMP_DIR"
touch "${SECURE_TEMP_DIR}/${SCRIPT_NAME}.new" "${SECURE_TEMP_DIR}/sfu.new"
touch -d '2 hours ago' "${SECURE_TEMP_DIR}/sfu.old"
STATE_DIRECTORY=x sfu_cleanup_wd_protection
assert_eq "sfu.new ${SCRIPT_NAME}.new" "$(find "$SECURE_TEMP_DIR" -type f -printf '%f\n' | LC_ALL=C sort | paste -sd ' ')" \
    "only files older than an hour are removed"
rm -r "${SECURE_TEMP_DIR:?}"

echo "== several StateDirectory entries =="
# shellcheck disable=SC2016  # Expanded by the child
output=$(STATE_DIRECTORY=/run/a:/run/b "$BASH" -c 'source "$1"; echo "${SECURE_TEMP_DIR%/*}"' _ "${TOOLKIT}/foundation/secure-file-utils.sh")
assert_eq "/run/a" "$output" "the first one is used"

echo "== temp directory for targets that need sudo: only the caller's own =="
planted="${WORK_DIR}/planted"
mkdir "$planted"
ln -s "$planted" "$SECURE_TEMP_DIR"
_sfu_temp_dir_is_ours
assert_rc 1 "$?" "a symlink of that name is not trusted"
touch -d '2 hours ago' "${planted}/${SCRIPT_NAME}.old"
sfu_cleanup_wd_protection
assert_eq "${planted}/${SCRIPT_NAME}.old" "$(command find "$planted" -type f)" "cleanup deletes nothing behind it"
rm "$SECURE_TEMP_DIR"

mkdir -m 777 "$SECURE_TEMP_DIR"
_sfu_temp_dir_is_ours
assert_rc 0 "$?" "an own directory is trusted"
# Same directory, seen by another user
find() {
    local args=("$@") i
    for i in "${!args[@]}"; do
        [[ "${args[i]}" == "$EUID" && "${args[i - 1]}" == "-user" ]] && args[i]=$((EUID + 1))
    done
    command find "${args[@]}"
}
_sfu_temp_dir_is_ours
assert_rc 1 "$?" "another user's directory is not trusted"

# /proc/version belongs to root and nobody can write there, root included
if [[ $EUID -eq 0 || ! -f /proc/version ]]; then
    echo "  SKIP: sudo path (needs a normal user and /proc)"
    assert_summary
    exit
fi

# Records its arguments and the state of the temp file, changes nothing
SUDO_FAILS=""
sudo() {
    local temp_file="${*: -2:1}"
    [[ "$1" == */chown ]] && temp_file="${*: -1}"
    printf '%s|%s|%s\n' "${1##*/}" "$(stat -c '%a' "$temp_file")" "${temp_file%/*}" >>"$LOG"
    [[ "${1##*/}" != "$SUDO_FAILS" ]]
}
calls() { cut -d'|' -f1 "$LOG" | paste -sd ' '; }

: >"$LOG"
warning=$(sfu_append_file "x" /proc/version 2>&1)
assert_contains "$warning" "does not belong to this user" "the fallback is reported"
assert_eq "$TMPDIR" "$(tail -n 1 "$LOG" | cut -d'|' -f3)" "temp file avoids another user's directory"
unset -f find

echo "== sudo keeps owner and mode of an existing target =="
: >"$LOG"
sfu_append_file "x" /proc/version
assert_rc 0 "$?" "append with sudo succeeds"
assert_eq "chown mv" "$(calls)" "owner is transferred before the move"
assert_eq "$SECURE_TEMP_DIR" "$(tail -n 1 "$LOG" | cut -d'|' -f3)" "own temp directory is used"
assert_eq "700" "$(stat -c '%a' "$SECURE_TEMP_DIR")" "own temp directory is closed for others"
target_mode=$(stat -c '%a' /proc/version)
assert_eq "$target_mode" "$(tail -n 1 "$LOG" | cut -d'|' -f2)" "append keeps the mode"

: >"$LOG"
sfu_write_file "x" /proc/version
assert_eq "$target_mode" "$(tail -n 1 "$LOG" | cut -d'|' -f2)" "write without a mode keeps the mode"
: >"$LOG"
sfu_write_file "x" /proc/version 640
assert_eq "640" "$(tail -n 1 "$LOG" | cut -d'|' -f2)" "write with a mode sets it"
: >"$LOG"
sfu_heredoc /proc/version <<<"x"
assert_eq "$target_mode" "$(tail -n 1 "$LOG" | cut -d'|' -f2)" "heredoc without --perms keeps the mode"

rm -f "${SECURE_TEMP_DIR:?}"/*
: >"$LOG"
SUDO_FAILS="chown"
error=$(sfu_write_file "x" /proc/version 2>&1)
assert_rc 1 "$?" "write fails when sudo refuses chown"
assert_eq "chown" "$(calls)" "the target is not replaced"
assert_contains "$error" "test-secure-file-utils.sh" "the error names the calling script"
assert_eq "" "$(find "$SECURE_TEMP_DIR" -type f)" "no temp file is left"
SUDO_FAILS=""

echo "== sudo: a new file and an own file need no chown =="
closed="${WORK_DIR}/closed"
mkdir "$closed"
printf 'old' >"${closed}/own"
chmod 555 "$closed"
: >"$LOG"
sfu_write_file "x" "${closed}/new"
assert_eq "mv" "$(calls)" "new file: only mv"
: >"$LOG"
sfu_write_file "x" "${closed}/own" 644
assert_rc 0 "$?" "own file in a closed directory goes through sudo"
assert_eq "mv" "$(calls)" "own file: only mv"

echo "== sudo: an unreadable directory is refused =="
chmod 444 "$closed"
: >"$LOG"
sfu_append_file "x" "${closed}/own" 2>/dev/null
assert_rc 1 "$?" "append fails: an existing file would look like a new one"
assert_eq "" "$(calls)" "sudo is not called"

assert_summary
