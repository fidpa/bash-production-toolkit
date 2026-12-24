#!/bin/bash
# Copyright (c) 2025 Marc Allgeier (fidpa)
# SPDX-License-Identifier: MIT
# https://github.com/fidpa/bash-production-toolkit
#
# Tests for src/monitoring/alerts.sh: outcome of a call, cooldown per key, what
# curl is given, and the state directory. curl is replaced, no request leaves
# the machine.
#
# Usage:
#   bash tests/test-alerts.sh

set -uo pipefail

TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TOOLKIT="${TESTS_DIR}/../src"

WORK_DIR=$(mktemp -d) || exit 1
trap 'rm -rf "$WORK_DIR"' EXIT

export STATE_DIR="${WORK_DIR}/alerts"
export ALERT_WEBHOOK_URL="http://webhook.invalid/hook"

source "${TESTS_DIR}/lib/assert.sh"
source "${TOOLKIT}/monitoring/alerts.sh"

REQUESTS=0
SENT="${WORK_DIR}/sent"
HTTP_STATUS=200
curl() {
    local previous="" arg
    printf '%s\n' "$*" >"${WORK_DIR}/arguments"
    for arg in "$@"; do
        [[ "$previous" == "-K" ]] && cat "$arg" >"${WORK_DIR}/config"
        previous="$arg"
    done
    cat >"${WORK_DIR}/payload"
    echo x >>"$SENT"
    printf '\n%s' "$HTTP_STATUS"
}
requests() { REQUESTS=$(grep -c '' "$SENT" 2>/dev/null); echo "${REQUESTS:-0}"; }

exec 3>&2 2>"${WORK_DIR}/log"

echo "== ALERT_OUTCOME tells sent, suppressed and failed apart =="
send_alert "DISK_HIGH" "full"
assert_rc 0 "$?" "delivered: returns 0"
assert_eq "sent" "$ALERT_OUTCOME" "delivered: outcome is sent"
send_alert "DISK_HIGH" "full"
assert_rc 0 "$?" "rate limited: still returns 0"
assert_eq "suppressed" "$ALERT_OUTCOME" "rate limited: outcome is suppressed"
HTTP_STATUS=500
send_alert "CPU_HIGH" "busy"
assert_rc 1 "$?" "rejected: returns 1"
assert_eq "failed" "$ALERT_OUTCOME" "rejected: outcome is failed"
HTTP_STATUS=200

echo "== rate_key: instances of one type do not silence each other =="
: >"$SENT"
send_alert "SERVICE_DOWN" "nginx" "" "" "SERVICE_DOWN_nginx"
send_alert "SERVICE_DOWN" "postgres" "" "" "SERVICE_DOWN_postgres"
send_alert "SERVICE_DOWN" "nginx" "" "" "SERVICE_DOWN_nginx"
assert_eq 2 "$(requests)" "one alert per key"
assert_contains "$(cat "${WORK_DIR}/log")" "SERVICE_DOWN_nginx (severity: critical)" "severity comes from the type"
clear_rate_limit "SERVICE_DOWN_nginx"
send_alert "SERVICE_DOWN" "nginx" "" "" "SERVICE_DOWN_nginx"
assert_eq "sent" "$ALERT_OUTCOME" "clear_rate_limit takes the key"

send_alert "DISK_FULL" "a" "" "" "DISK_FULL_var"
send_alert "DISK_FULL" "b" "" "" "DISK_FULL_/var"
assert_eq "sent" "$ALERT_OUTCOME" "a key that differs only in a slash has its own cooldown"
send_alert "DISK_FULL" "b" "" "" "DISK_FULL_/var"
assert_eq "suppressed" "$ALERT_OUTCOME" "and that cooldown works"
clear_rate_limit "DISK_FULL_/var"
send_alert "DISK_FULL" "b" "" "" "DISK_FULL_/var"
assert_eq "sent" "$ALERT_OUTCOME" "and can be cleared"

echo "== the token and the message are not in the process list =="
ALERT_WEBHOOK_URL='http://webhook.invalid/hooks/TOKEN"\x' send_alert "LOGIN_FAILED" "secret text"
arguments=$(cat "${WORK_DIR}/arguments")
assert_eq 0 "$(grep -c -e TOKEN -e "secret text" <<<"$arguments")" "curl gets neither as an argument"
assert_eq 'url = "http://webhook.invalid/hooks/TOKEN\"\\x"' "$(cat "${WORK_DIR}/config")" "the URL is in the config file, quoted"
assert_contains "$(cat "${WORK_DIR}/payload")" "secret text" "the message is on stdin"
: >"$SENT"
ALERT_WEBHOOK_URL=$'http://webhook.invalid/\noutput = "x"' send_alert "LOGIN_FAILED" "x" "" "" "newline"
assert_rc 1 "$?" "a URL with a line break is refused"
assert_eq 0 "$(requests)" "and nothing is sent"

echo "== the webhook cannot hold up the caller =="
assert_contains "$arguments" "--max-time 10 " "each attempt has a limit"
assert_contains "$arguments" "--retry-max-time 30 " "all retries together have one, whatever Retry-After says"

echo "== large message =="
large=$(head -c 200000 /dev/zero | tr '\0' A)
send_alert "LOG_FAILED" "$large"
assert_eq "sent" "$ALERT_OUTCOME" "is sent"
assert_eq 200000 "$(tr -cd A <"${WORK_DIR}/payload" | wc -c | tr -d ' ')" "with its whole text"

echo "== payload that cannot be built =="
: >"$SENT"
jq() { return 5; }
send_alert "JSON_FAILED" "text"
assert_eq "failed" "$ALERT_OUTCOME" "counts as failed"
assert_eq 0 "$(requests)" "no empty request is sent"
unset -f jq

echo "== recovery messages: one cooldown per identifier =="
: >"$SENT"
touch "${STATE_DIR}/.smart_service_down_nginx" "${STATE_DIR}/.smart_service_down_postgres"
send_recovery_alert "service_down" "nginx"
send_recovery_alert "service_down" "postgres"
assert_eq 2 "$(requests)" "both recoveries are sent"

echo "== state directory that cannot be written =="
: >"$SENT"
: >"${WORK_DIR}/log"
touch "${WORK_DIR}/file"
STATE_DIR="${WORK_DIR}/file/state"
send_alert "DISK_HIGH" "full"
assert_rc 0 "$?" "the alert still goes out"
assert_eq 1 "$(requests)" "it reached the webhook"
assert_contains "$(cat "${WORK_DIR}/log")" "rate limiting is off" "the log names the consequence"

echo "== long rate key =="
STATE_DIR="${WORK_DIR}/alerts"
: >"$SENT"
long_key=$(printf 'k%.0s' {1..300})
send_alert "URL_DOWN" "x" "" "" "$long_key"
send_alert "URL_DOWN" "x" "" "" "$long_key"
assert_eq 1 "$(requests)" "has a cooldown"
send_alert "URL_DOWN" "x" "" "" "${long_key}2"
assert_eq 2 "$(requests)" "one of its own"

echo "== a log_error of the script that ends it =="
HTTP_STATUS=500
(
    log_error() { exit 9; }
    send_alert "EXIT_FAILED" "x"
)
assert_rc 9 "$?" "the script ends"
send_alert "EXIT_FAILED" "x"
assert_eq "failed" "$ALERT_OUTCOME" "the cooldown was released before: it is tried again"
HTTP_STATUS=200

# Root may write everywhere, so this needs a normal user
if [[ $EUID -ne 0 ]]; then
    echo "== state directory that only sudo can write =="
    : >"$SENT"
    STATE_DIR="${WORK_DIR}/rootdir"
    mkdir -m 555 "$STATE_DIR"
    # Stand-in for sudo: opens the directory for the one command
    sudo() {
        chmod 755 "$STATE_DIR"
        command "$@"
        local rc=$?
        chmod 555 "$STATE_DIR"
        return "$rc"
    }
    send_alert "SUDO_HIGH" "full"
    send_alert "SUDO_HIGH" "full"
    assert_eq 1 "$(requests)" "the cooldown is written through sudo"
    unset -f sudo
    chmod 755 "$STATE_DIR"
fi

echo "== state directory of a systemd unit =="
state_dir_with() {
    # shellcheck disable=SC2016  # Expanded by the child
    env -u STATE_DIR "$@" "$BASH" -c 'source "$1"; echo "$STATE_DIR"' _ "${TOOLKIT}/monitoring/alerts.sh"
}
mkdir "${WORK_DIR}/unit"
assert_eq "${WORK_DIR}/unit" "$(state_dir_with STATE_DIRECTORY="${WORK_DIR}/unit")" "is the default"
assert_eq "${WORK_DIR}/unit" "$(state_dir_with STATE_DIRECTORY="${WORK_DIR}/unit:/var/lib/second")" "the first one of several"
assert_eq "${WORK_DIR}/own" "$(state_dir_with STATE_DIRECTORY="${WORK_DIR}/unit" STATE_DIR="${WORK_DIR}/own")" "STATE_DIR takes precedence"

exec 2>&3 3>&-
assert_summary
