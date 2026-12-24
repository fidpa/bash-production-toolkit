#!/bin/bash
# Copyright (c) 2025 Marc Allgeier (fidpa)
# SPDX-License-Identifier: MIT
# https://github.com/fidpa/bash-production-toolkit
#
# Smart Alerts Library
# Version: 2.3.0 (Updated: 2026-12-24)
# Changelog v2.3.0 (2026-12-24): No event is lost or counted as reported too early
#   - FIX: An event is marked as alerted only after send_alert() succeeded. A
#     failed delivery used to count as reported, so the alert never arrived,
#     even with the webhook back and the outage still going on
#   - FIX: An undelivered critical event is retried on its next registration
#     and by sa_check_pending_alerts(), without waiting for the grace period
#   - FIX: An alert suppressed by the rate limit no longer counts as reported,
#     and each identifier has its own cooldown: the second critical service
#     within RATE_LIMIT_SECONDS was never reported
#   - FIX: The severity is derived from the event type alone. With the
#     identifier appended, SERVICE_DOWN was reported as info
#   - FIX: sa_cleanup_old_events keeps an undelivered event for up to 7 days
#   - FIX: Without a usable state directory the functions return 1 and log the
#     lost event; a critical one is sent anyway
#   - SMART_ALERT_RETRY_INTERVAL (default: 300) - pause between two
#     attempts to deliver the same alert
#   - FIX: The script's own log_* functions are kept; fallbacks write to stderr
#   - FIX: A long identifier no longer makes a file name that cannot be written
#   - FIX: Events whose names lead to the same file name (a/b_c and a_b/c, or
#     /var and var) are kept apart. The second one was never reported, and its
#     recovery cleared the first
#   - FIX: An unreadable event file is replaced on the next registration. It
#     led to alerts without text, and the event itself was never reported
#   - Under systemd, the state directory defaults to a subdirectory of the
#     StateDirectory of the unit
# Changelog v2.2.0 (2026-10-03): Housekeeping by last_seen
#   - NEW: sa_cleanup_old_events [max_quiet_seconds] drops events that have not
#     been registered for longer than the quiet period. Without it an event
#     that was alerted but never passed to sa_register_recovery() kept its
#     state file forever, and every later occurrence of the same
#     event_type/identifier only refreshed last_seen - it never alerted again
#   - NEW: SMART_ALERT_QUIET_PERIOD (default: 3600) - quiet time after which
#     housekeeping considers an event over
#   - Quiet time is measured from last_seen inside the state file, not from the
#     file's mtime; an unreadable timestamp counts as stale instead of aborting
#     the caller with an arithmetic error
# Changelog v2.1.0 (2026-07-15): Library Flag Hygiene
#   - FIX: Removed file-scope set -uo pipefail (a sourced library must not
#     change the caller's shell options)
# Changelog v2.0.0 (24.02.2026): Aligned with alerts.sh v2.0.0 webhook backend
#   - BREAKING: Uses send_alert() instead of send_telegram_alert()
#   - BREAKING: Uses send_recovery_alert() with new signature (no send_telegram_alert)
#   - IMPROVED: _sa_send_immediate_alert() → uses send_alert() with CRITICAL suffix
#   - IMPROVED: _sa_send_pending_alert() → uses send_alert()
#   - ALIGNED: With alerts.sh v2.0.0 generic webhook backend
# Changelog v1.0.1 (2026-01-01): Dependency Loading Improvements
#   - FIX: Explicit error handling for secure-file-utils.sh dependency
#   - ADDED: Function check (declare -F sfu_write_file) before sourcing
#   - IMPROVED: Clear error messages when dependencies are missing
#   - ALIGNED: With server repo v1.1.1 best practices
# Changelog v1.0.0 (2026-01-01): Initial public release
#
# Purpose:
#   Intelligent alert management to reduce alert fatigue through
#   grace periods, event aggregation, and smart recovery alerts.
#
# Features:
#   - Grace period: Delay alerts to filter transient issues (default: 3min)
#   - Recovery suppression: Only alert if downtime > threshold (default: 5min)
#   - Event aggregation: Collect events and send summary
#   - Critical fast-track: Bypass grace period for critical events
#   - State machine: JSON-based event tracking
#
# Usage:
#   source "/path/to/smart-alerts.sh"
#   sa_register_event "service_down" "nginx" "Service nginx is not responding"
#   sa_check_pending_alerts  # Call periodically to process pending alerts
#   sa_cleanup_old_events    # Call periodically to drop events that went quiet
#
# Dependencies:
#   - alerts.sh v2.0.0+ (for sending via send_alert())
#   - secure-file-utils.sh (for atomic state file operations)
#   - logging.sh (optional)
#   - jq (required for JSON state files)
#
# Configuration (environment variables):
#   SMART_ALERT_GRACE_PERIOD       - Seconds before alerting (default: 180)
#   SMART_ALERT_RECOVERY_THRESHOLD - Minimum downtime for recovery alert (default: 300)
#   SMART_ALERT_AGGREGATION_WINDOW - Seconds to aggregate events (default: 300)
#   SMART_ALERT_QUIET_PERIOD       - Quiet seconds before housekeeping drops an event (default: 3600)
#   SMART_ALERT_RETRY_INTERVAL     - Seconds between two delivery attempts (default: 300)
#   SMART_ALERT_STATE_DIR          - State file directory (default: smart-alerts/ in the unit's
#                                    StateDirectory under systemd, else /var/lib/smart-alerts)
#   SMART_ALERT_ENABLED            - Enable/disable smart alerts (default: true)
#   ALERT_WEBHOOK_URL              - Webhook URL (passed through to alerts.sh)

# NOTE: No set -e/-u/pipefail here - a sourced library must not change the
# caller's shell options (this file is written to be set -u clean)

# ============================================================================
# INCLUDE GUARD
# ============================================================================

[[ -n "${SMART_ALERTS_LOADED:-}" ]] && return 0
readonly SMART_ALERTS_LOADED=1

# ============================================================================
# CONFIGURATION
# ============================================================================

readonly SA_GRACE_PERIOD="${SMART_ALERT_GRACE_PERIOD:-180}"
readonly SA_RECOVERY_THRESHOLD="${SMART_ALERT_RECOVERY_THRESHOLD:-300}"
readonly SA_AGGREGATION_WINDOW="${SMART_ALERT_AGGREGATION_WINDOW:-300}"
# An event not registered for longer than this is over: housekeeping drops it,
# and its next occurrence alerts again
readonly SA_QUIET_PERIOD="${SMART_ALERT_QUIET_PERIOD:-3600}"
# Pause between two attempts to deliver the same alert: an attempt can block for
# about 40 seconds while the webhook is unreachable
readonly SA_RETRY_INTERVAL="${SMART_ALERT_RETRY_INTERVAL:-300}"
# Housekeeping keeps an undelivered event past the quiet period, but not
# forever: the state directory must not grow while a webhook is dead (7 days)
readonly SA_UNDELIVERED_MAX_AGE=604800
# systemd sets STATE_DIRECTORY for units with StateDirectory=, several entries
# separated by colons
_SA_SYSTEMD_DIR="${STATE_DIRECTORY:-}"
_SA_SYSTEMD_DIR="${_SA_SYSTEMD_DIR%%:*}"
readonly SA_STATE_DIR="${SMART_ALERT_STATE_DIR:-${_SA_SYSTEMD_DIR:-/var/lib}/smart-alerts}"
readonly SA_ENABLED="${SMART_ALERT_ENABLED:-true}"

# State directories
readonly SA_EVENTS_DIR="${SA_STATE_DIR}/events"
readonly SA_PENDING_DIR="${SA_STATE_DIR}/pending"
readonly SA_AGGREGATION_QUEUE="${SA_STATE_DIR}/aggregation.queue"
readonly SA_DOWNTIME_TRACKING="${SA_STATE_DIR}/downtime_tracking.json"

# Critical events that bypass grace period
readonly SA_CRITICAL_EVENTS=(
    "BOTH_WANS_DOWN"
    "SELF_HEALING_FAILED"
    "CRITICAL_SERVICE_DOWN"
)

# jq filter constants (single quotes are intentional — these are jq expressions, not bash)
# shellcheck disable=SC2016,SC2034
readonly JQ_PARSE_EVENT_STATE='[.first_seen, .last_seen, .alert_sent, .message, .details] | @tsv'
# shellcheck disable=SC2016
readonly JQ_UPDATE_LAST_SEEN='.last_seen = ($timestamp | tonumber)'
# shellcheck disable=SC2016
readonly JQ_MARK_ALERTED='.alert_sent = true | .status = "alerted"'

# ============================================================================
# DEPENDENCIES
# ============================================================================

_SA_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Check for jq
if ! command -v jq &>/dev/null; then
    echo "ERROR: jq is required for smart-alerts.sh" >&2
    return 1
fi

# Load dependencies
if [[ -f "${_SA_LIB_DIR}/../foundation/logging.sh" ]]; then
    # Loads nothing if the caller has its own log_* functions
    _LOGGING_AS_DEPENDENCY=true source "${_SA_LIB_DIR}/../foundation/logging.sh" 2>/dev/null || true
fi

# Load secure-file-utils.sh with strict error handling (required for sfu_write_file)
if ! declare -F sfu_write_file >/dev/null 2>&1; then
    if [[ -f "${_SA_LIB_DIR}/../foundation/secure-file-utils.sh" ]]; then
        # shellcheck source=../foundation/secure-file-utils.sh
        source "${_SA_LIB_DIR}/../foundation/secure-file-utils.sh" || {
            echo "ERROR: Failed to source secure-file-utils.sh" >&2
            return 1
        }
    else
        echo "ERROR: secure-file-utils.sh not found at ${_SA_LIB_DIR}/../foundation/secure-file-utils.sh" >&2
        return 1
    fi
fi

if [[ -f "${_SA_LIB_DIR}/alerts.sh" ]]; then
    source "${_SA_LIB_DIR}/alerts.sh" 2>/dev/null || true
fi

# Fallback for each function that neither the caller nor logging.sh provides
declare -F log_info >/dev/null    || log_info()    { echo "[INFO] $*" >&2; }
declare -F log_error >/dev/null   || log_error()   { echo "[ERROR] $*" >&2; }
declare -F log_warning >/dev/null || log_warning() { echo "[WARNING] $*" >&2; }
declare -F log_debug >/dev/null   || log_debug()   { :; }

# ============================================================================
# INITIALIZATION
# ============================================================================

# Returns: 0 if events can be recorded, 1 if the state directory is not usable
sa_init() {
    if ! mkdir -p "${SA_EVENTS_DIR}" "${SA_PENDING_DIR}" 2>/dev/null || [[ ! -w "${SA_EVENTS_DIR}" ]]; then
        log_error "Smart alerts cannot record events: ${SA_STATE_DIR} is not writable (SMART_ALERT_STATE_DIR)"
        return 1
    fi

    if [[ ! -f "${SA_DOWNTIME_TRACKING}" ]]; then
        sfu_write_file '{}' "${SA_DOWNTIME_TRACKING}" || return 1
    fi

    if [[ ! -f "${SA_AGGREGATION_QUEUE}" ]]; then
        sfu_write_file '[]' "${SA_AGGREGATION_QUEUE}" || return 1
    fi
}

# ============================================================================
# PATH SANITIZATION
# ============================================================================

# Sanitize identifier for use in file paths (prevent directory traversal)
_sa_sanitize_id() {
    local input="$1"
    printf '%s' "${input//[^a-zA-Z0-9_.-]/}"
}

# Path of the event file for an event type and identifier
#
# Normally <type>_<identifier>.json. Different events can lead to the same name
# (a/b_c and a_b/c, or /var and var). If the file belongs to another event, this
# one gets a checksum in its name.
_sa_event_file() {
    local plain with_checksum checksum
    plain="$(_sa_sanitize_id "$1")_$(_sa_sanitize_id "$2")"
    checksum=$(printf '%s\n%s' "$1" "$2" | cksum)
    # A file name has 255 bytes at most. A cut name needs the checksum always
    if [[ ${#plain} -gt 200 ]]; then
        printf '%s/%s~%s.json' "$SA_EVENTS_DIR" "${plain:0:200}" "${checksum%% *}"
        return
    fi
    plain="${SA_EVENTS_DIR}/${plain}"
    with_checksum="${plain}~${checksum%% *}.json"

    # shellcheck disable=SC2016  # jq expression
    if [[ -f "$with_checksum" ]] || { _sa_event_readable "${plain}.json" &&
        [[ "$(jq --arg type "$1" --arg id "$2" '.event_type == $type and .identifier == $id' \
            "${plain}.json" 2>/dev/null)" == "false" ]]; }; then
        printf '%s' "$with_checksum"
    else
        printf '%s.json' "$plain"
    fi
}

# Does the file hold a complete event? A full disk or a crash can leave an empty
# one, and jq reports success on empty input. Compare the output, not the status.
_sa_event_readable() {
    [[ "$(jq -r '(.event_type | type) == "string" and (.identifier | type) == "string"
        and (.message | type) == "string" and (.first_seen | type) == "number"' "$1" 2>/dev/null)" == "true" ]]
}

# ============================================================================
# EVENT REGISTRATION
# ============================================================================

# Register an event (may or may not trigger immediate alert)
#
# Usage: sa_register_event "event_type" "identifier" "message" ["details"]
# Returns: 0 if the event was recorded, 1 if not. A critical event is sent
#          even if it cannot be recorded.
#
sa_register_event() {
    local event_type="$1"
    local identifier="$2"
    local message="$3"
    local details="${4:-}"

    [[ "${SA_ENABLED}" != "true" ]] && return 0

    local event_file now rc=0
    event_file=$(_sa_event_file "$event_type" "$identifier")
    now=$(date +%s)

    if ! sa_init; then
        rc=1
    elif _sa_event_readable "$event_file"; then
        _sa_update_event "$event_file" --arg timestamp "$now" "$JQ_UPDATE_LAST_SEEN" || rc=1
        log_debug "Event updated: $event_type/$identifier"
    elif [[ -e "$event_file" && ! -r "$event_file" ]]; then
        # Another user's file, not a damaged one
        rc=1
    else
        [[ ! -e "$event_file" ]] || log_warning "Replacing unreadable event file $event_file"
        # Create new event (jq for proper JSON escaping)
        local new_event
        new_event=$(jq -n \
            --arg event_type "$event_type" \
            --arg identifier "$identifier" \
            --arg message "$message" \
            --arg details "$details" \
            --argjson now "$now" \
            '{
                event_type: $event_type,
                identifier: $identifier,
                message: $message,
                details: $details,
                first_seen: $now,
                last_seen: $now,
                alert_sent: false,
                status: "pending"
            }') && sfu_write_file "$new_event" "$event_file" || rc=1
        log_debug "Event registered: $event_type/$identifier"
    fi

    # Critical events: immediate alert, repeated until one was delivered
    if _sa_is_critical_event "$event_type" && _sa_alert_due "$event_file" "$now"; then
        _sa_deliver "$event_type" "$identifier" "$message" "$event_file" || rc=1
    fi

    if [[ $rc -ne 0 ]]; then
        log_error "Event not recorded: $event_type/$identifier: $message"
    fi
    return "$rc"
}

# ============================================================================
# ALERT PROCESSING
# ============================================================================

# Check and send pending alerts (call periodically)
#
# Returns: 0, also if a delivery failed (the event stays pending);
#          1 if the event state cannot be read or written
#
sa_check_pending_alerts() {
    [[ "${SA_ENABLED}" != "true" ]] && return 0

    sa_init || return 1

    local now event_file rc=0
    now=$(date +%s)

    # Process all pending events
    for event_file in "${SA_EVENTS_DIR}"/*.json; do
        if ! _sa_event_readable "$event_file"; then
            # Gone since the glob: recovered in the meantime
            [[ -f "$event_file" ]] || continue
            log_error "Unreadable event file $event_file: reported once the event is registered again"
            rc=1
            continue
        fi

        local event_data
        event_data=$(cat "$event_file")

        local alert_sent first_seen event_type identifier message
        alert_sent=$(echo "$event_data" | jq -r '.alert_sent')
        first_seen=$(echo "$event_data" | jq -r '.first_seen')
        event_type=$(echo "$event_data" | jq -r '.event_type')
        identifier=$(echo "$event_data" | jq -r '.identifier')
        message=$(echo "$event_data" | jq -r '.message')

        # Skip if already alerted
        [[ "$alert_sent" == "true" ]] && continue

        # Check grace period. A critical event has none: it is still pending
        # only because its delivery failed
        local elapsed=$((now - first_seen))
        if ! _sa_is_critical_event "$event_type" && [[ $elapsed -lt $SA_GRACE_PERIOD ]]; then
            continue
        fi

        if _sa_alert_due "$event_file" "$now"; then
            _sa_deliver "$event_type" "$identifier" "$message" "$event_file" || rc=1
        fi
    done
    return "$rc"
}

# Register event recovery
#
# Usage: sa_register_recovery "event_type" "identifier" "recovery_message"
#
sa_register_recovery() {
    local event_type="$1"
    local identifier="$2"
    local recovery_message="${3:-Service recovered}"

    [[ "${SA_ENABLED}" != "true" ]] && return 0

    local event_file
    event_file=$(_sa_event_file "$event_type" "$identifier")

    if [[ -f "$event_file" ]]; then
        local first_seen="" alert_sent="" downtime=0
        if _sa_event_readable "$event_file"; then
            first_seen=$(jq -r '.first_seen' "$event_file")
            alert_sent=$(jq -r '.alert_sent' "$event_file")
            downtime=$(($(date +%s) - first_seen))
        else
            log_warning "Unreadable event file $event_file: no recovery message for $event_type/$identifier"
        fi

        # Only send recovery if alert was sent AND downtime > threshold
        if [[ "$alert_sent" == "true" ]] && [[ $downtime -ge $SA_RECOVERY_THRESHOLD ]]; then
            if declare -F send_alert &>/dev/null; then
                send_alert "${event_type}_RECOVERED" "$recovery_message (downtime: ${downtime}s)" "✅" "[Recovery]" \
                    "${event_type}_RECOVERED_${identifier}" ||
                    log_warning "Recovery message not delivered: $event_type/$identifier"
            else
                log_info "Recovery: $event_type/$identifier - $recovery_message (${downtime}s)"
            fi
        fi

        # Clean up event file
        if ! rm -f "$event_file" 2>/dev/null; then
            log_error "Cannot remove $event_file: $event_type/$identifier will not alert again"
            return 1
        fi
        log_debug "Event cleared: $event_type/$identifier"
    fi
}

# ============================================================================
# HOUSEKEEPING
# ============================================================================

# Drop events that have been quiet for longer than the quiet period
#
# Usage: sa_cleanup_old_events [max_quiet_seconds]
#
# A recurring event keeps a fresh last_seen and stays. A quiet one is removed
# without an alert (no recovery message), so its next occurrence starts a new
# grace period and alerts again. Call it periodically, e.g. next to
# sa_check_pending_alerts().
#
# An event whose alert was not delivered yet stays, so that it still arrives
# after a longer webhook outage. It is dropped after SA_UNDELIVERED_MAX_AGE.
#
sa_cleanup_old_events() {
    local max_quiet="${1:-$SA_QUIET_PERIOD}"

    [[ "${SA_ENABLED}" != "true" ]] && return 0

    if [[ ! "$max_quiet" =~ ^[0-9]+$ ]]; then
        log_error "sa_cleanup_old_events: max_quiet_seconds must be a non-negative integer, got '$max_quiet'"
        return 1
    fi

    sa_init || return 1

    local now
    now=$(date +%s)
    local cleaned=0 rc=0
    local event_file last_seen

    for event_file in "${SA_EVENTS_DIR}"/*.json; do
        [[ -f "$event_file" ]] || continue

        # An unreadable timestamp counts as stale: arithmetic on it would abort the caller
        last_seen=$(jq -r '.last_seen // .first_seen // empty' "$event_file" 2>/dev/null) || last_seen=""
        if [[ "$last_seen" =~ ^[0-9]+$ ]]; then
            (( now - last_seen < max_quiet )) && continue
            if [[ "$(jq -r '.alert_sent' "$event_file" 2>/dev/null)" != "true" ]]; then
                (( now - last_seen < SA_UNDELIVERED_MAX_AGE )) && continue
                log_error "Giving up on an alert that was never delivered: $(basename "$event_file" .json)"
            fi
        fi

        log_info "Cleaning up quiet event: $(basename "$event_file" .json) (last_seen: ${last_seen:-unreadable})"
        if rm -f "$event_file" 2>/dev/null; then
            ((cleaned++)) || true
        else
            log_error "Cannot remove $event_file"
            rc=1
        fi
    done

    if [[ $cleaned -gt 0 ]]; then
        log_info "Cleaned up $cleaned quiet event(s)"
    fi
    return "$rc"
}

# ============================================================================
# INTERNAL HELPERS
# ============================================================================

# Critical events bypass the grace period
_sa_is_critical_event() {
    local critical
    for critical in "${SA_CRITICAL_EVENTS[@]}"; do
        [[ "$1" == "$critical" ]] && return 0
    done
    return 1
}

# Change an event file with jq (atomic write)
# Usage: _sa_update_event "event_file" jq_arguments...
_sa_update_event() {
    local event_file="$1"
    shift
    local updated
    updated=$(jq "$@" "$event_file") && sfu_write_file "$updated" "$event_file"
}

# Is the alert of an event outstanding, and the last attempt long enough ago?
# An event without a file (state directory not writable) is always due.
_sa_alert_due() {
    local event_file="$1"
    local now="$2"
    local alert_sent last_attempt

    [[ -f "$event_file" ]] || return 0
    alert_sent=$(jq -r '.alert_sent' "$event_file" 2>/dev/null) || alert_sent=""
    [[ "$alert_sent" != "true" ]] || return 1

    last_attempt=$(jq -r '.last_attempt // empty' "$event_file" 2>/dev/null) || last_attempt=""
    [[ "$last_attempt" =~ ^[0-9]+$ ]] || return 0
    # A time in the future means the clock was set back
    (( now - last_attempt >= SA_RETRY_INTERVAL || last_attempt > now ))
}

# Send the alert of an event and mark the event as alerted once it was delivered
#
# A failed or rate-limited delivery returns 0: the event stays pending for the
# next attempt. Returns 1 only if the event file cannot be written.
#
# alert_type ends with the event type, not the identifier, because alerts.sh
# derives the severity from its ending. The cooldown counts per identifier, so
# that a second service is not silenced by the first.
_sa_deliver() {
    local event_type="$1"
    local identifier="$2"
    local message="$3"
    local event_file="$4"

    # Events that share a file name would share a cooldown, too
    local distinct=""
    [[ "$event_file" =~ (~[0-9]+)\.json$ ]] && distinct="${BASH_REMATCH[1]}"

    local alert_type="$event_type" emoji="" outcome="sent"
    if _sa_is_critical_event "$event_type"; then
        alert_type="${event_type}_CRITICAL"
        emoji="🚨"
        message="🚨 CRITICAL: $message"
    fi

    log_info "Sending alert: $event_type/$identifier"

    if declare -F send_alert &>/dev/null; then
        ALERT_OUTCOME=""
        if ! send_alert "$alert_type" "$message" "$emoji" "" "${alert_type}_${identifier}${distinct}"; then
            outcome="failed"
            log_warning "Alert not delivered, $event_type/$identifier stays pending"
        elif [[ "$ALERT_OUTCOME" == "suppressed" ]]; then
            outcome="suppressed"
            log_info "Alert suppressed by the rate limit, $event_type/$identifier stays pending"
        fi
    else
        log_error "Alert (no send_alert available): $message"
    fi

    [[ -f "$event_file" ]] || return 0
    if [[ "$outcome" == "sent" ]]; then
        _sa_update_event "$event_file" "$JQ_MARK_ALERTED"
    else
        # shellcheck disable=SC2016  # jq expression
        _sa_update_event "$event_file" --argjson now "$(date +%s)" '.last_attempt = $now'
    fi
}

# ============================================================================
# SELF-TEST
# ============================================================================

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    echo "Smart Alerts Library v2.3.0"
    echo ""
    echo "Required (via alerts.sh):"
    echo "  ALERT_WEBHOOK_URL - Webhook endpoint URL"
    echo ""
    echo "Configuration:"
    echo "  SMART_ALERT_GRACE_PERIOD       = ${SA_GRACE_PERIOD}s"
    echo "  SMART_ALERT_RECOVERY_THRESHOLD = ${SA_RECOVERY_THRESHOLD}s"
    echo "  SMART_ALERT_AGGREGATION_WINDOW = ${SA_AGGREGATION_WINDOW}s"
    echo "  SMART_ALERT_QUIET_PERIOD       = ${SA_QUIET_PERIOD}s"
    echo "  SMART_ALERT_RETRY_INTERVAL     = ${SA_RETRY_INTERVAL}s"
    echo "  SMART_ALERT_STATE_DIR          = ${SA_STATE_DIR}"
    echo "  SMART_ALERT_ENABLED            = ${SA_ENABLED}"
    echo ""
    echo "Available functions:"
    echo "  - sa_register_event(type, identifier, message, [details])"
    echo "  - sa_check_pending_alerts()"
    echo "  - sa_register_recovery(type, identifier, [message])"
    echo "  - sa_cleanup_old_events([max_quiet_seconds])"
fi
