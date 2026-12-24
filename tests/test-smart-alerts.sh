#!/bin/bash
# Copyright (c) 2025 Marc Allgeier (fidpa)
# SPDX-License-Identifier: MIT
# https://github.com/fidpa/bash-production-toolkit
#
# Tests for src/monitoring/smart-alerts.sh: an event counts as alerted only
# once its alert was delivered, and no event takes the place of another.
#
# Runs against the real alerts.sh; only curl is replaced, so the HTTP status
# evaluation and the rate limit take part in the test.
#
# Usage:
#   bash tests/test-smart-alerts.sh

set -uo pipefail

TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TOOLKIT="${TESTS_DIR}/../src"

WORK_DIR=$(mktemp -d) || exit 1
trap 'rm -rf "$WORK_DIR"' EXIT

export STATE_DIR="${WORK_DIR}/alerts"
export SMART_ALERT_STATE_DIR="${WORK_DIR}/smart"
export SMART_ALERT_GRACE_PERIOD=180
export SMART_ALERT_RECOVERY_THRESHOLD=300
# Retries are due at once; the pause itself has its own case below
export SMART_ALERT_RETRY_INTERVAL=0
export ALERT_WEBHOOK_URL="http://webhook.invalid/hook"

source "${TESTS_DIR}/lib/assert.sh"
source "${TOOLKIT}/monitoring/smart-alerts.sh"

EVENTS="${SMART_ALERT_STATE_DIR}/events"
SENT="${WORK_DIR}/sent"
HTTP_STATUS=200

# Stand-in webhook: records each payload and answers with $HTTP_STATUS
curl() {
    jq -r '.text' >>"$SENT"
    printf '\n%s' "$HTTP_STATUS"
}

reset_state() {
    rm -rf "${WORK_DIR:?}/alerts" "${WORK_DIR:?}/smart"
    mkdir -p "$STATE_DIR"
    : >"$SENT"
}

# Requests that reached the webhook since the last reset
requests() { grep -c '' "$SENT" || true; }

field() { jq -r ".$2" "${EVENTS}/$1.json"; }

# Move first_seen (or the field in $3) of event $1 into the past by $2 seconds
age_event() {
    local file="${EVENTS}/$1.json" aged
    aged=$(jq --argjson by "$2" --arg field "${3:-first_seen}" '.[$field] -= $by' "$file")
    printf '%s' "$aged" >"$file"
}

echo "== pending alert: failed delivery is retried until it succeeds =="
reset_state
sa_register_event "wan_down" "primary" "WAN unreachable"
age_event "wan_down_primary" 200
HTTP_STATUS=503
sa_check_pending_alerts 2>"${WORK_DIR}/log"
assert_rc 0 "$?" "failed delivery does not fail the caller"
assert_eq 1 "$(requests)" "delivery was attempted"
assert_eq "false" "$(field wan_down_primary alert_sent)" "event is not marked as alerted"
assert_eq "pending" "$(field wan_down_primary status)" "event stays pending"
assert_contains "$(cat "${WORK_DIR}/log")" "wan_down/primary stays pending" "log says that the alert is retried"

HTTP_STATUS=200
sa_register_event "wan_down" "primary" "WAN unreachable"
sa_check_pending_alerts
assert_eq 2 "$(requests)" "next check delivers the alert"
assert_eq "true" "$(field wan_down_primary alert_sent)" "event is marked after delivery"
assert_eq "alerted" "$(field wan_down_primary status)" "status is alerted after delivery"

clear_rate_limit "wan_down_primary"
sa_register_event "wan_down" "primary" "WAN unreachable"
sa_check_pending_alerts
assert_eq 2 "$(requests)" "a delivered alert is not sent again"

echo "== pending alert: one failing event does not stop the others =="
reset_state
sa_register_event "disk_full" "a" "disk a"
sa_register_event "disk_full" "b" "disk b"
age_event "disk_full_a" 200
age_event "disk_full_b" 200
HTTP_STATUS=503
sa_check_pending_alerts 2>/dev/null
assert_eq 2 "$(requests)" "both events were attempted"

echo "== critical event: retried on the next registration =="
reset_state
HTTP_STATUS=503
sa_register_event "BOTH_WANS_DOWN" "network" "All WANs lost" 2>/dev/null
assert_rc 0 "$?" "failed delivery does not fail the caller"
assert_eq "false" "$(field BOTH_WANS_DOWN_network alert_sent)" "event is not marked as alerted"
HTTP_STATUS=200
sa_register_event "BOTH_WANS_DOWN" "network" "All WANs lost"
assert_eq 2 "$(requests)" "second registration delivers without waiting for the grace period"
assert_eq "true" "$(field BOTH_WANS_DOWN_network alert_sent)" "event is marked after delivery"
clear_rate_limit "BOTH_WANS_DOWN_CRITICAL_network"
sa_register_event "BOTH_WANS_DOWN" "network" "All WANs lost"
assert_eq 2 "$(requests)" "a delivered critical alert is not sent again"

echo "== critical event: retried by sa_check_pending_alerts =="
reset_state
HTTP_STATUS=503
sa_register_event "BOTH_WANS_DOWN" "network" "All WANs lost" 2>/dev/null
HTTP_STATUS=200
sa_check_pending_alerts
assert_eq 2 "$(requests)" "check delivers without waiting for the grace period"
assert_contains "$(tail -n 1 "$SENT")" "CRITICAL: All WANs lost" "retry keeps the critical message format"
assert_eq "true" "$(field BOTH_WANS_DOWN_network alert_sent)" "event is marked after delivery"

echo "== normal event: grace period still applies =="
reset_state
sa_register_event "wan_down" "primary" "WAN unreachable"
sa_register_event "wan_down" "primary" "WAN unreachable"
sa_check_pending_alerts
assert_eq 0 "$(requests)" "nothing is sent within the grace period"

echo "== recovery: silent when the alert was never delivered =="
reset_state
sa_register_event "wan_down" "primary" "WAN unreachable"
age_event "wan_down_primary" 400
HTTP_STATUS=503
sa_check_pending_alerts 2>/dev/null
HTTP_STATUS=200
sa_register_recovery "wan_down" "primary" "WAN restored"
assert_eq 1 "$(requests)" "no recovery message without a delivered alert"

echo "== set -e: a failed delivery does not abort the caller =="
reset_state
HTTP_STATUS=503
survived=$(
    set -e
    sa_register_event "BOTH_WANS_DOWN" "network" "All WANs lost" >/dev/null 2>&1
    sa_check_pending_alerts >/dev/null 2>&1
    echo yes
)
assert_eq "yes" "$survived" "caller with set -e keeps running"

echo "== two critical events of one type both arrive =="
reset_state
HTTP_STATUS=200
sa_register_event "CRITICAL_SERVICE_DOWN" "nginx" "nginx is down"
sa_register_event "CRITICAL_SERVICE_DOWN" "postgres" "postgres is down"
assert_eq 2 "$(requests)" "both alerts are sent"
assert_contains "$(tail -n 1 "$SENT")" "postgres is down" "the second one names its service"
age_event "CRITICAL_SERVICE_DOWN_nginx" 400
age_event "CRITICAL_SERVICE_DOWN_postgres" 400
sa_register_recovery "CRITICAL_SERVICE_DOWN" "nginx" "nginx is back"
sa_register_recovery "CRITICAL_SERVICE_DOWN" "postgres" "postgres is back"
assert_eq 4 "$(requests)" "both recoveries are sent"

echo "== an alert suppressed by the rate limit is not marked as alerted =="
reset_state
sa_register_event "CRITICAL_SERVICE_DOWN" "nginx" "first outage"
sa_register_recovery "CRITICAL_SERVICE_DOWN" "nginx"
sa_register_event "CRITICAL_SERVICE_DOWN" "nginx" "second outage"
assert_rc 0 "$?" "suppression does not fail the caller"
assert_eq 1 "$(requests)" "the second alert is suppressed"
assert_eq "false" "$(field CRITICAL_SERVICE_DOWN_nginx alert_sent)" "event stays pending"
clear_rate_limit "CRITICAL_SERVICE_DOWN_CRITICAL_nginx"
sa_check_pending_alerts
assert_contains "$(tail -n 1 "$SENT")" "second outage" "it is sent once the cooldown is over"

echo "== the severity comes from the event type =="
reset_state
sa_register_event "SERVICE_DOWN" "nginx" "nginx is down"
age_event "SERVICE_DOWN_nginx" 200
sa_check_pending_alerts
assert_contains "$(cat "$SENT")" "🔴" "SERVICE_DOWN is reported as critical"

echo "== housekeeping keeps an event until its alert was delivered =="
reset_state
sa_register_event "wan_down" "primary" "WAN unreachable"
age_event "wan_down_primary" 7200
age_event "wan_down_primary" 7200 last_seen
HTTP_STATUS=503
sa_check_pending_alerts 2>/dev/null
sa_cleanup_old_events
assert_eq "false" "$(field wan_down_primary alert_sent)" "undelivered event survives the quiet period"
HTTP_STATUS=200
sa_check_pending_alerts
assert_eq 2 "$(requests)" "it is delivered once the webhook is back"
sa_cleanup_old_events
assert_eq "" "$(ls "$EVENTS")" "then housekeeping drops it"
sa_register_event "wan_down" "primary" "WAN unreachable"
age_event "wan_down_primary" 700000 last_seen
sa_cleanup_old_events 2>"${WORK_DIR}/log"
assert_eq "" "$(ls "$EVENTS")" "an undelivered event is dropped after 7 days"
assert_contains "$(cat "${WORK_DIR}/log")" "never delivered: wan_down_primary" "and the log says so"

echo "== events whose names lead to the same file name =="
reset_state
sa_register_event "a" "b_c" "one"
sa_register_event "a_b" "c" "two"
sa_register_event "disk" "/var" "three"
sa_register_event "disk" "var" "four"
sa_register_event "a_b" "c" "two"
assert_eq "four one three two" "$(jq -r .message "$EVENTS"/*.json | sort | paste -sd ' ')" "each has its own state"
for file in "$EVENTS"/*.json; do
    age_event "$(basename "$file" .json)" 400
done
sa_check_pending_alerts
assert_eq 4 "$(requests)" "each is reported"
sa_register_recovery "disk" "/var" "three is over"
sa_register_event "disk" "var" "four"
assert_eq "four one two" "$(jq -r .message "$EVENTS"/*.json | sort | paste -sd ' ')" "an event keeps its state when the plain name becomes free"
sa_register_event "disk" "/var" "three"
sa_register_recovery "a_b" "c" "two is over"
assert_eq "four one three" "$(jq -r .message "$EVENTS"/*.json | sort | paste -sd ' ')" "a recovery clears its own event"
assert_contains "$(tail -n 1 "$SENT")" "two is over" "and is reported"
sa_register_recovery "a_b" "c" "two is over"
assert_eq 3 "$(find "$EVENTS" -type f | wc -l | tr -d ' ')" "a recovery without an event clears nothing"

echo "== unreadable event file =="
reset_state
sa_register_event "disk" "srv1" "Disk full"
: >"${EVENTS}/disk_srv1.json"
sa_check_pending_alerts 2>"${WORK_DIR}/log"
assert_rc 1 "$?" "the check returns 1"
assert_eq 0 "$(requests)" "no alert without text"
assert_contains "$(cat "${WORK_DIR}/log")" "Unreadable event file" "the log names the file"
sa_register_event "disk" "srv1" "Disk full" 2>/dev/null
assert_rc 0 "$?" "the next registration succeeds"
age_event "disk_srv1" 200
sa_check_pending_alerts
assert_contains "$(cat "$SENT")" "Disk full" "and the event is reported"
echo '{"first_seen": "x"' >"${EVENTS}/disk_srv1.json"
sa_register_recovery "disk" "srv1" "over" 2>/dev/null
assert_rc 0 "$?" "a recovery removes a damaged file"
assert_eq "" "$(ls "$EVENTS")" "and leaves nothing behind"

echo "== state directory of a systemd unit =="
state_dir_with() {
    # shellcheck disable=SC2016  # Expanded by the child
    env -u SMART_ALERT_STATE_DIR "$@" "$BASH" -c 'source "$1"; echo "$SA_STATE_DIR"' _ "${TOOLKIT}/monitoring/smart-alerts.sh"
}
assert_eq "/run/a/smart-alerts" "$(state_dir_with STATE_DIRECTORY=/run/a:/run/b)" "is the default"
assert_eq "/var/lib/smart-alerts" "$(state_dir_with -u STATE_DIRECTORY)" "without one it stays /var/lib"
assert_eq "/own" "$(state_dir_with STATE_DIRECTORY=/run/a SMART_ALERT_STATE_DIR=/own)" "SMART_ALERT_STATE_DIR takes precedence"

echo "== pause between two attempts =="
reset_state
# shellcheck disable=SC2016  # Expanded by the child
output=$(export -f curl; export SENT HTTP_STATUS=503 SMART_ALERT_RETRY_INTERVAL=300
    "$BASH" -c '
        source "$1"
        sa_register_event "BOTH_WANS_DOWN" "network" "All WANs lost"
        sa_check_pending_alerts
        grep -c "" "$SENT"
        file="$SMART_ALERT_STATE_DIR/events/BOTH_WANS_DOWN_network.json"
        aged=$(jq ".last_attempt -= 301" "$file"); printf "%s" "$aged" >"$file"
        sa_check_pending_alerts
        grep -c "" "$SENT"
    ' _ "${TOOLKIT}/monitoring/smart-alerts.sh" 2>/dev/null)
assert_eq $'1\n2' "$output" "the next attempt waits for SMART_ALERT_RETRY_INTERVAL"

echo "== long identifier =="
reset_state
long_id=$(printf 'u%.0s' {1..300})
sa_register_event "CRITICAL_SERVICE_DOWN" "$long_id" "down" 2>/dev/null
assert_rc 0 "$?" "the event is recorded"
sa_register_event "CRITICAL_SERVICE_DOWN" "$long_id" "down" 2>/dev/null
assert_eq 1 "$(requests)" "and alerted once"

echo "== state directory that cannot be written =="
reset_state
touch "${WORK_DIR}/file"
# shellcheck disable=SC2016  # Expanded by the child
output=$(export -f curl; export SENT HTTP_STATUS=200 SMART_ALERT_STATE_DIR="${WORK_DIR}/file/smart"
    "$BASH" -c '
        source "$1"
        sa_register_event "disk_full" "a" "disk a"; echo "register $?"
        sa_check_pending_alerts; echo "check $?"
        sa_cleanup_old_events; echo "cleanup $?"
        sa_register_event "BOTH_WANS_DOWN" "network" "All WANs lost"; echo "critical $?"
    ' _ "${TOOLKIT}/monitoring/smart-alerts.sh" 2>"${WORK_DIR}/log")
assert_eq $'register 1\ncheck 1\ncleanup 1\ncritical 1' "$output" "every call reports the failure"
assert_contains "$(cat "${WORK_DIR}/log")" "Event not recorded: disk_full/a: disk a" "the log names the lost event"
assert_contains "$(cat "$SENT")" "All WANs lost" "a critical event is sent anyway"

assert_summary
