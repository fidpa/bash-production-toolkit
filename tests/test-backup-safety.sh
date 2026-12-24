#!/bin/bash
# Copyright (c) 2025 Marc Allgeier (fidpa)
# SPDX-License-Identifier: MIT
# https://github.com/fidpa/bash-production-toolkit
#
# Tests for src/utilities/backup-safety.sh: targets on the root partition, and
# callers with set -e. df is replaced, so the result does not depend on how the
# machine is partitioned.
#
# Usage:
#   bash tests/test-backup-safety.sh

set -uo pipefail

TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LIBRARY="${TESTS_DIR}/../src/utilities/backup-safety.sh"

WORK_DIR=$(mktemp -d) || exit 1
trap 'rm -rf "$WORK_DIR"' EXIT

source "${TESTS_DIR}/lib/assert.sh"
unset BACKUP_ALLOW_ROOT
source "$LIBRARY"

# / is on /dev/root, everything else on $TARGET_DEVICE; 100 of 200 GB are free
TARGET_DEVICE=/dev/root
df() {
    local device="$TARGET_DEVICE"
    [[ "${*: -1}" == "/" ]] && device=/dev/root
    printf 'Filesystem 1G-blocks Used Available Capacity Mounted\n%s 200G 100G 100G 50%% /\n' "$device"
}
export -f df
export TARGET_DEVICE

echo "== target on the root partition =="
error=$(check_backup_target "${WORK_DIR}/backup" 1 2>&1)
assert_rc 1 "$?" "is refused"
assert_contains "$error" "BACKUP_ALLOW_ROOT=true" "the error names the way out"
assert_eq "" "$(find "$WORK_DIR" -mindepth 1)" "no directory is created"
error=$(BACKUP_ALLOW_ROOT=true check_backup_target "${WORK_DIR}/backup" 1 2>&1)
assert_rc 0 "$?" "BACKUP_ALLOW_ROOT=true accepts it"
assert_contains "$error" "WARNING" "with a warning"

echo "== target on another partition =="
TARGET_DEVICE=/dev/other
error=$(check_backup_target "${WORK_DIR}/other" 1 2>&1)
assert_rc 0 "$?" "is accepted"
assert_eq "" "$error" "without output"

echo "== relative path that does not exist yet =="
# shellcheck disable=SC2016  # Expanded by the child
(cd "$WORK_DIR" && TARGET_DEVICE=/dev/root timeout 10 "$BASH" -c 'source "$1"; is_on_root_partition new-dir' _ "$LIBRARY")
assert_rc 0 "$?" "is resolved against the current directory"

echo "== mountpoints below /mnt =="
# Directories under /mnt cannot be created here: a target that passes the mount
# check ends with the next error
MOUNTED=""
mountpoint() { [[ "${*: -1}" == "$MOUNTED" ]]; }
mkdir() { return 1; }
check_mnt() { MOUNTED="$1" check_backup_target "$2" 1 2>&1; }
assert_contains "$(check_mnt /mnt/bpt-a/backup /mnt/bpt-a/backup/data)" "Cannot create" "a nested mount is found"
assert_contains "$(check_mnt /mnt/bpt-a/backup /mnt/bpt-a/backup/)" "Cannot create" "also as the target itself"
assert_contains "$(check_mnt /mnt/bpt-a /mnt/bpt-a/backup/data)" "Cannot create" "a mount on the first level is found"
assert_contains "$(check_mnt "" /mnt/bpt-a/backup/data)" "NOT mounted" "without a mount the target is refused"
assert_contains "$(check_mnt /mnt /mnt/bpt-a/backup)" "NOT mounted" "/mnt itself does not count"
assert_contains "$(check_mnt /mnt/bpt-a/other /mnt/bpt-a/backup)" "NOT mounted" "nor does a neighbour"
unset -f mountpoint mkdir

echo "== caller with set -u =="
# shellcheck disable=SC2016  # Expanded by the child
output=$("$BASH" -c 'set -u; source "$1"; pre_backup_checks "$2"; echo "rc $?"' _ "$LIBRARY" "${WORK_DIR}/other" 2>&1)
assert_contains "$output" "rc 0" "pre_backup_checks works without a minimum"

echo "== caller with set -e =="
# shellcheck disable=SC2016  # Expanded by the child
output=$("$BASH" -c 'set -e; source "$1"; check_backup_target "$2" 1; echo "backup runs"' _ "$LIBRARY" "${WORK_DIR}/other" 2>&1)
assert_eq "backup runs" "$output" "passed checks do not end the script"

assert_summary
