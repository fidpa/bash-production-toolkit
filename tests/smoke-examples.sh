#!/bin/bash
# Copyright (c) 2025 Marc Allgeier (fidpa)
# SPDX-License-Identifier: MIT
# https://github.com/fidpa/bash-production-toolkit
#
# Smoke test: run the dependency-free examples and assert they exit cleanly and
# cause no shell error, such as a call to a function that does not exist.
# Examples requiring a webhook (03, 06) are skipped here.
#
# Usage:
#   bash tests/smoke-examples.sh

set -uo pipefail

TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
EXAMPLES_DIR="$(cd "${TESTS_DIR}/../examples" && pwd)"

WORK_DIR=$(mktemp -d) || exit 1
trap 'rm -rf "$WORK_DIR"' EXIT

source "${TESTS_DIR}/lib/assert.sh"

# Prints messages of the shell itself ("x.sh: line 5: foo: command not found").
# The examples go on after such an error and still exit with 0
shell_errors() {
    grep -E '\.sh: line [0-9]+: ' <<<"$1"
}

# The examples run in the C locale: elsewhere Bash translates "line"
echo "== examples: dependency-free smoke run =="
for ex in 01-logging-basics 02-file-operations 04-device-detection 05-error-handling; do
    output=$(LC_ALL=C bash "${EXAMPLES_DIR}/${ex}.sh" 2>&1)
    assert_rc 0 "$?" "${ex}.sh exits cleanly"
    assert_eq "" "$(shell_errors "$output")" "${ex}.sh causes no shell error"
done
assert_contains "$(bash "${EXAMPLES_DIR}/02-file-operations.sh" 2>&1)" "Path is valid" "02 accepts its own path"

echo "== example 07: self-healing daemon (fast demo) =="
# Fast settings: zero backoff, isolated lock, terminates after 2 cycles.
export DAEMON_LOCK_FILE="${WORK_DIR}/lock" STATE_DIR="${WORK_DIR}/alerts"
export RETRY_BASE_DELAY=0 RETRY_MAX_DELAY=0 RETRY_JITTER=0
output=$(LC_ALL=C MAX_RESTARTS=2 bash "${EXAMPLES_DIR}/07-self-healing-daemon.sh" 2>&1)
assert_rc 0 "$?" "07-self-healing-daemon.sh exits cleanly"
assert_eq "" "$(shell_errors "$output")" "07-self-healing-daemon.sh causes no shell error"

echo "== example 07: only one instance runs =="
# The first instance runs until the file "stop" exists, 20 seconds at most
export WORK_DIR MAX_RESTARTS=1
# shellcheck disable=SC2016  # Expanded by the workload's shell
export SUPERVISE_CMD='echo x >>"$WORK_DIR/started"; for _ in {1..100}; do [[ -e "$WORK_DIR/stop" ]] && break; sleep 0.2; done'
bash "${EXAMPLES_DIR}/07-self-healing-daemon.sh" >/dev/null 2>&1 &
first=$!
for _ in {1..50}; do [[ -e "${WORK_DIR}/started" ]] && break; sleep 0.1; done
for attempt in second third; do
    output=$(bash "${EXAMPLES_DIR}/07-self-healing-daemon.sh" 2>&1)
    assert_rc 1 "$?" "a ${attempt} start is refused"
    assert_contains "$output" "already running (PID ${first})" "and names the running instance"
done
touch "${WORK_DIR}/stop"
wait "$first"
assert_rc 0 "$?" "the first instance ends normally"
assert_eq 1 "$(grep -c '' "${WORK_DIR}/started")" "the workload was started once"
bash "${EXAMPLES_DIR}/07-self-healing-daemon.sh" >/dev/null 2>&1
assert_rc 0 "$?" "afterwards it can be started again"
output=$(DAEMON_LOCK_FILE="${WORK_DIR}/missing/lock" bash "${EXAMPLES_DIR}/07-self-healing-daemon.sh" 2>&1)
assert_contains "$output" "Could not open lock file" "an unusable lock file is reported"
echo "keep me" >"${WORK_DIR}/victim"
ln -s "${WORK_DIR}/victim" "${WORK_DIR}/link.lock"
output=$(DAEMON_LOCK_FILE="${WORK_DIR}/link.lock" bash "${EXAMPLES_DIR}/07-self-healing-daemon.sh" 2>&1)
assert_rc 1 "$?" "a symbolic link as lock file is refused"
assert_eq "keep me" "$(cat "${WORK_DIR}/victim")" "and its target is untouched"

assert_summary
