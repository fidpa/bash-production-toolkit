#!/bin/bash
# Copyright (c) 2025 Marc Allgeier (fidpa)
# SPDX-License-Identifier: MIT
# https://github.com/fidpa/bash-production-toolkit
#
# Tests for src/foundation/logging.sh: rotation deletes only its own files,
# JSON lines are valid and complete, no line gets lost or passes for another
# entry, and sourcing leaves the script's functions alone.
#
# Usage:
#   bash tests/test-logging.sh

# The snippets in single quotes are expanded by the child shell
# shellcheck disable=SC2016

set -uo pipefail

TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export TOOLKIT="${TESTS_DIR}/../src"

WORK_DIR=$(mktemp -d) || exit 1
trap 'rm -rf "$WORK_DIR"' EXIT
export WORK_DIR

source "${TESTS_DIR}/lib/assert.sh"

# Every case runs in its own shell: sourcing is what is being tested
run() { "$BASH" -c "$1" 2>&1; }

echo "== rotation keeps files it did not create =="
logs="${WORK_DIR}/logs"
mkdir -p "${logs}/other-service"
touch "${logs}/other-service/app.log.20260101-000000.gz" "${logs}/other-service/app.log.9" \
    "${logs}/app.log.important" "${logs}/app.log.1" "${logs}/xapp.log.20260101-000000"
for day in 01 02 03; do touch "${logs}/app.log.202601${day}-000000.gz"; done
head -c 3000 /dev/zero >"${logs}/app.log"
LOG_ROTATE_SIZE=1K LOG_ROTATE_COUNT=2 run 'source "$TOOLKIT/foundation/logging.sh"; check_log_rotation "$WORK_DIR/logs/app.log"' >/dev/null
assert_eq "2" "$(find "${logs}/other-service" -type f | grep -c '')" "same names in a subdirectory stay"
assert_eq "yes" "$([[ -e "${logs}/app.log.important" && -e "${logs}/app.log.1" ]] && echo yes)" "other files NAME.* stay"
assert_eq "yes" "$([[ -e "${logs}/xapp.log.20260101-000000" ]] && echo yes)" "rotated files of another log stay"
rotated=$(find "$logs" -maxdepth 1 -name 'app.log.2*' -printf '%f\n' | sort)
assert_eq "2" "$(grep -c '' <<<"$rotated")" "LOG_ROTATE_COUNT rotated files are kept"
assert_eq "app.log.20260103-000000.gz" "$(head -n 1 <<<"$rotated")" "the oldest ones are removed, the new one stays"

echo "== set -e: a log directory that cannot be created =="
touch "${WORK_DIR}/file"
output=$(LOG_TO_FILE=true LOG_FILE="${WORK_DIR}/file/sub/x.log" run 'set -e; source "$TOOLKIT/foundation/logging.sh"; log_info one; echo survived')
assert_contains "$output" "survived" "the script goes on"

echo "== JSON fields keep values with spaces =="
line=$(LOG_FORMAT=json run 'source "$TOOLKIT/foundation/logging.sh"; log_error "Backup failed" "reason=No space left" "path=/a b/*" "code=1"')
assert_eq "No space left" "$(jq -r .reason <<<"$line")" "value is complete"
assert_eq "/a b/*" "$(jq -r .path <<<"$line")" "value is not expanded as a glob"
assert_eq "1" "$(jq -r .code <<<"$line")" "following field is still there"
line=$(LOG_FORMAT=json run 'set -u; source "$TOOLKIT/foundation/logging.sh"; log_error "No fields"')
assert_eq "No fields" "$(jq -r .message <<<"$line")" "a message without fields works under set -u"
output=$(run 'source "$TOOLKIT/foundation/logging.sh"; log_error "Text" "reason=No space left" "code=1"')
assert_contains "$output" "[ERROR] Text reason=No space left code=1" "standard format is unchanged"

echo "== JSON lines are valid with control characters =="
line=$(LOG_FORMAT=json run 'source "$TOOLKIT/foundation/logging.sh"; log_error $'\''red \e[31m \x01 \x1f tab\t &'\'' $'\''out=\e[0m'\'' $'\''a"b=1'\''')
assert_eq $'red \e[31m \x01 \x1f tab\t &' "$(jq -r .message <<<"$line")" "the message arrives unchanged"
assert_eq $'\e[0m' "$(jq -r .out <<<"$line")" "so does a field"
assert_eq "1" "$(jq -r '."a\"b"' <<<"$line")" "and its name"
for level in debug info notice warning error critical; do
    line=$(LOG_LEVEL=DEBUG LOG_FORMAT=json LEVEL="$level" run 'source "$TOOLKIT/foundation/logging.sh"; "log_${LEVEL}_structured" "text" "path=/a b"')
    assert_eq "${level^^} text /a b" "$(jq -r '"\(.level) \(.message) \(.path)"' <<<"$line")" "log_${level}_structured writes JSON"
done
output=$(run 'source "$TOOLKIT/foundation/logging.sh"; log_info_structured "text" "a=1" "b=2"; log_info_structured "none"')
assert_contains "$output" "[INFO] text [a=1 b=2]" "the standard format is unchanged"

echo "== rotation size =="
for size in 1K 1k 1KB 1kb 1KiB 2000 2000B 0002K; do
    rm -f "$logs"/size.log*
    head -c 3000 /dev/zero >"${logs}/size.log"
    LOG_ROTATE_SIZE="$size" run 'source "$TOOLKIT/foundation/logging.sh"; check_log_rotation "$WORK_DIR/logs/size.log"' >/dev/null
    assert_eq "no" "$([[ -e "${logs}/size.log" ]] && echo yes || echo no)" "$size rotates 3000 bytes"
done
for size in 3K 1M 1gb; do
    head -c 3000 /dev/zero >"${logs}/size.log"
    LOG_ROTATE_SIZE="$size" run 'source "$TOOLKIT/foundation/logging.sh"; check_log_rotation "$WORK_DIR/logs/size.log"' >/dev/null
    assert_eq "yes" "$([[ -e "${logs}/size.log" ]] && echo yes || echo no)" "$size does not"
done
output=$(LOG_ROTATE_SIZE="10 MB" run 'set -e; source "$TOOLKIT/foundation/logging.sh"; check_log_rotation "$WORK_DIR/logs/size.log"; echo survived')
assert_contains "$output" "[ERROR] LOG_ROTATE_SIZE='10 MB' is not a size" "an unknown value is reported"
assert_contains "$output" "survived" "and does not end the script"

echo "== log file: every format, and a directory that does not exist yet =="
for format in standard compact json; do
    file="${WORK_DIR}/new-${format}/x.log"
    output=$(LOG_FORMAT="$format" LOG_TO_FILE=true LOG_FILE="$file" run 'source "$TOOLKIT/foundation/logging.sh"; log_error "Disk full"')
    assert_contains "$(cat "$file" 2>/dev/null)" "Disk full" "${format}: the line is in the file"
    assert_contains "$output" "Disk full" "${format}: and on the console"
done

echo "== log file: a line break cannot start an entry of its own =="
forged=$'Login of x\n[2026-01-01 10:00:00] [CRITICAL] forged & \\1'
LOG_TO_FILE=true LOG_FILE="${WORK_DIR}/forged.log" MESSAGE="$forged" run 'source "$TOOLKIT/foundation/logging.sh"; log_info "$MESSAGE"' >/dev/null
assert_eq 2 "$(grep -cE '^\[[0-9: -]+\] \[INFO\] ' "${WORK_DIR}/forged.log")" "every line has the real level"
assert_contains "$(cat "${WORK_DIR}/forged.log")" "[INFO] [2026-01-01 10:00:00] [CRITICAL] forged & \\1" "the text is unchanged"
LOG_FILE="${WORK_DIR}/forged-simple.log" MESSAGE="$forged" run 'source "$TOOLKIT/foundation/simple-logging.sh"; log_info "$MESSAGE"' >/dev/null
assert_eq 2 "$(grep -cE '^[0-9: -]+ \[INFO\] ' "${WORK_DIR}/forged-simple.log")" "simple-logging.sh does the same"

echo "== log file that cannot be written =="
# A path below a file: not writable for root either
unwritable="${WORK_DIR}/file/x.log"
# logging.sh discards the output of a failed write, so sudo records its calls
snippet='sudo() { echo "$*" >>"$WORK_DIR/sudo-calls"; return 1; }
    source "$TOOLKIT/foundation/logging.sh"; log_error "Disk full"; log_error "Second"; echo "rc $?"'
output=$(LOG_TO_FILE=true LOG_FILE="$unwritable" run "$snippet")
assert_eq 1 "$(grep -c "cannot write to log file ${unwritable}" <<<"$output")" "is reported once"
assert_eq 1 "$(grep -c "Disk full" <<<"$output")" "a line on the console is not repeated"
assert_contains "$output" "rc 0" "logging still returns 0"
for format in standard compact json; do
    output=$(LOG_FORMAT="$format" LOG_TO_STDOUT=false LOG_FILE="$unwritable" run "$snippet")
    assert_eq 2 "$(grep -c -e "Disk full" -e "Second" <<<"$output")" "${format}: lines that would be lost go to stderr"
done
if [[ $EUID -ne 0 ]]; then
    mkdir -m 555 "${WORK_DIR}/closed"
    output=$(LOG_TO_FILE=true LOG_FILE="${WORK_DIR}/closed/x.log" run "$snippet")
    assert_eq "" "$(cat "${WORK_DIR}/sudo-calls" 2>/dev/null)" "sudo is never used"
    assert_contains "$output" "cannot write to log file" "the closed directory is reported"
    chmod 755 "${WORK_DIR}/closed"
    touch "${WORK_DIR}/closed/x.log"
    chmod 555 "${WORK_DIR}/closed"
    LOG_TO_FILE=true LOG_FILE="${WORK_DIR}/closed/x.log" run "$snippet" >/dev/null
    assert_contains "$(cat "${WORK_DIR}/closed/x.log")" "Disk full" "an own file in a closed directory is written"
    chmod 755 "${WORK_DIR}/closed"
fi

echo "== a device or pipe as log file =="
mkfifo "${WORK_DIR}/pipe"
# Open for reading and writing, so that no writer waits for a reader
exec 4<>"${WORK_DIR}/pipe"
# The limit ends a version that reads the pipe in order to copy it (macOS has no
# timeout command, there such a version hangs)
limited() { if command -v timeout >/dev/null; then timeout 10 "$@"; else "$@"; fi; }
LOG_TO_FILE=true LOG_FILE="${WORK_DIR}/pipe" limited "$BASH" -c \
    'source "$TOOLKIT/foundation/logging.sh"; log_info "into the pipe"' >/dev/null 2>&1
assert_rc 0 "$?" "logging returns"
assert_eq "pipe" "$([[ -p "${WORK_DIR}/pipe" ]] && echo pipe || echo replaced)" "the pipe is not replaced by a file"
line=""
read -r -t 2 line <&4
assert_contains "$line" "into the pipe" "and gets the line"
exec 4>&-
# As root a broken version would replace the real /dev/null
if [[ $EUID -ne 0 ]]; then
    : >"${WORK_DIR}/sudo-calls"
    output=$(LOG_TO_FILE=true LOG_FILE=/dev/null run 'sudo() { echo "$*" >>"$WORK_DIR/sudo-calls"; return 1; }
        source "$TOOLKIT/foundation/logging.sh"; log_info "gone"')
    assert_eq "" "$(cat "${WORK_DIR}/sudo-calls")" "/dev/null: sudo is never used"
    assert_eq 0 "$(grep -c "cannot write" <<<"$output")" "/dev/null: no warning"
fi

echo "== error-handling.sh next to a single log function of the script =="
output=$(run 'log_info() { :; }; source "$TOOLKIT/utilities/retry.sh"
    source "$TOOLKIT/foundation/error-handling.sh"; handle_error 1 boom test; echo "rc $?"')
assert_eq 0 "$(grep -c "command not found" <<<"$output")" "every log function it uses exists"
assert_contains "$output" "boom" "the error is logged"

echo "== the script's own functions survive sourcing =="
libraries=(foundation/logging.sh foundation/error-handling.sh utilities/retry.sh
    utilities/path-calculator.sh monitoring/alerts.sh monitoring/smart-alerts.sh)
export STATE_DIR="${WORK_DIR}/alerts" SMART_ALERT_STATE_DIR="${WORK_DIR}/smart"
for library in "${libraries[@]}"; do
    output=$(LIBRARY="$library" run '
        error() { echo "FATAL $*"; exit 3; }
        log() { echo "own log"; }
        source "$TOOLKIT/$LIBRARY"
        log x; error broken; echo "went on"')
    assert_rc 3 "$?" "${library}: error() still ends the script"
    assert_eq $'own log\nFATAL broken' "$output" "${library}: own functions are called"
done
output=$(run 'error() { echo own; }; source "$TOOLKIT/foundation/logging.sh"; warn "still an alias"; bash -c "declare -F error warn"')
assert_contains "$output" "[WARNING] still an alias" "names the script does not use stay available"
assert_eq "warn" "$(grep -xE "error|warn" <<<"$output")" "own functions are not exported to child processes"

echo "== own log_* functions survive the other libraries =="
for library in utilities/retry.sh utilities/path-calculator.sh monitoring/alerts.sh monitoring/smart-alerts.sh; do
    output=$(LIBRARY="$library" run '
        log_error() { echo "own $*"; }
        source "$TOOLKIT/$LIBRARY"
        log_error x')
    assert_eq "own x" "$output" "${library}: log_error() is the script's"
    output=$(LIBRARY="$library" run 'source "$TOOLKIT/$LIBRARY"; log_error x')
    assert_contains "$output" "] [ERROR] x" "${library}: logging.sh is loaded otherwise"
    output=$(LIBRARY="$library" run 'source "$TOOLKIT/foundation/logging.sh"; LOG_LEVEL=DEBUG bash -c "source \"\$TOOLKIT/\$LIBRARY\"; log_debug x"')
    assert_contains "$output" "] [DEBUG] x" "${library}: functions inherited from logging.sh do not count as own"
done
output=$(run 'log_error() { echo own; }; source "$TOOLKIT/foundation/logging.sh"; log_error x')
assert_contains "$output" "[ERROR] x" "sourcing logging.sh directly provides log_error()"

echo "== simple-logging.sh keeps its log file =="
LOG_FILE="${WORK_DIR}/simple.log" run '
    source "$TOOLKIT/foundation/simple-logging.sh"; log_info before
    source "$TOOLKIT/utilities/retry.sh"; log_info after' >/dev/null
assert_contains "$(cat "${WORK_DIR}/simple.log")" "after" "lines after sourcing retry.sh still reach the file"

assert_summary
