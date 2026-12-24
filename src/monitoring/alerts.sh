#!/bin/bash
# Copyright (c) 2025 Marc Allgeier (fidpa)
# SPDX-License-Identifier: MIT
# https://github.com/fidpa/bash-production-toolkit
#
# Alerts Library
# Version: 2.2.0 (Updated: 24.12.2026)
# Changelog v2.2.0 (24.12.2026): Suppressed alerts are visible
#   - ALERT_OUTCOME tells whether send_alert() sent, suppressed or failed;
#     the return value stays 0 for a suppressed alert
#   - send_alert() takes a fifth argument rate_key, so that several
#     instances of one alert type do not silence each other
#   - FIX: send_recovery_alert() has one cooldown per identifier
#   - FIX: A STATE_DIR that cannot be written is reported on every send. Without
#     it there is no rate limit, and nothing said so
#   - FIX: The script's own log_* functions are kept; fallbacks write to stderr
#   - SECURITY: The webhook URL (which contains the token) and the message are no
#     longer curl arguments, where any local user could read them
#   - FIX: Retries end after 30 seconds. A webhook answering 429 or 503 decided
#     with Retry-After how long the calling script stood still
#   - FIX: A message over 128 KB was sent as an empty request and counted as
#     delivered if the webhook accepted that
#   - FIX: A long rate key no longer makes a file name that cannot be written
#   - FIX: Rate keys that differ only in characters not allowed in a file name
#     (/var and var) no longer share a cooldown
#   - Under systemd, STATE_DIR defaults to the StateDirectory of the unit
# Changelog v2.1.0 (03.10.2026): Delivery measured by HTTP status
#   - FIX: Delivery success is judged by the HTTP status, not by curl's exit
#     code. curl exits 0 on HTTP 4xx/5xx, so a webhook that rejected every
#     message (revoked token, deleted channel, malformed payload) was logged
#     as "Alert sent" and send_alert() returned 0
#   - FIX: A failed delivery releases the rate-limit slot it had reserved, so
#     the next call for the same alert type retries instead of staying silent
#     for RATE_LIMIT_SECONDS
#   - IMPROVED: Failure log names the HTTP status, or "no HTTP response" for
#     DNS, TLS and timeout errors, so a dead webhook no longer looks like a
#     network problem
# Changelog v2.0.0 (24.02.2026): Webhook-Generic Backend (Breaking Change)
#   - BREAKING: Removed Telegram delivery (TELEGRAM_BOT_TOKEN, TELEGRAM_CHAT_ID)
#   - BREAKING: Removed send_telegram_alert() - use send_alert() instead
#   - BREAKING: Renamed TELEGRAM_PREFIX → ALERTS_PREFIX
#   - NEW: send_alert() - Generic webhook delivery (Mattermost/Slack/Discord)
#   - NEW: _derive_severity() - Auto-derive severity from alert_type name pattern
#   - NEW: ALERT_WEBHOOK_URL - Required environment variable for webhook endpoint
#   - NEW: ALERT_WEBHOOK_CACERT - Optional path to CA cert for self-signed TLS
#   - IMPROVED: Rate limiting via .last_alert_TYPE files (unchanged from v1.x)
#   - IMPROVED: Severity auto-derived: *_FAILED→error, *_RECOVERED→notice, etc.
#   - KEPT: send_recovery_alert(), clear_rate_limit() (updated to use send_alert)
# Changelog v1.0.1 (17.01.2026): send_recovery_alert default message
#   - FIX: send_recovery_alert() now has default message "Recovered" (matches docs)
# Changelog v1.0.0 (01.01.2026): Initial public release (Telegram-based)
#
# Purpose:
#   Generic webhook alerting with rate limiting and smart deduplication
#   to reduce alert fatigue. Works with any Slack-compatible webhook
#   (Mattermost, Slack, Discord, custom endpoints).
#
# Features:
#   - Rate-limited alerts (configurable cooldown per alert type)
#   - Severity auto-derivation from alert type name patterns
#   - Generic JSON webhook delivery (vendor-agnostic)
#   - Recovery alerts (service restored notifications)
#   - Content hashing for duplicate detection
#
# Usage:
#   source "/path/to/alerts.sh"
#   export ALERT_WEBHOOK_URL="https://mattermost.example/hooks/xxx"
#
#   send_alert "BACKUP_FAILED" "Backup job failed at 03:00"
#   # → severity auto-derived as "error", emoji "🟠"
#
#   send_alert "SERVICE_RECOVERED" "nginx is back online"
#   # → severity auto-derived as "notice", emoji "🔵"
#
# Supported webhook formats (Slack-compatible JSON):
#   - Mattermost: https://your-mm/hooks/TOKEN
#   - Slack:      https://hooks.slack.com/services/T/B/TOKEN
#   - Discord:    https://discord.com/api/webhooks/ID/TOKEN/slack
#                 (without /slack Discord rejects this format)
#   - Custom:    Any endpoint accepting {"text": "..."}
#
# Dependencies:
#   - logging.sh (optional, falls back to echo)
#   - secure-file-utils.sh (optional, for atomic writes)
#   - curl (required for webhook delivery)
#
# Configuration (environment variables):
#   ALERT_WEBHOOK_URL        - Webhook endpoint URL (required)
#   ALERT_WEBHOOK_CACERT     - Path to CA cert for self-signed TLS (optional)
#   ALERTS_PREFIX            - Message prefix (default: [System])
#   RATE_LIMIT_SECONDS       - Cooldown between same alerts (default: 1800)
#   STATE_DIR                - Directory for state files (default: the unit's
#                              StateDirectory under systemd, else /var/lib/alerts)
#   ENABLE_RECOVERY_ALERTS   - Send recovery notifications (default: true)

# ============================================================================
# INCLUDE GUARD
# ============================================================================

[[ -n "${MONITORING_ALERTS_LOADED:-}" ]] && return 0
readonly MONITORING_ALERTS_LOADED=1

# ============================================================================
# DEPENDENCIES
# ============================================================================

_ALERTS_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Try to load logging.sh (loads nothing if the caller has its own log_* functions)
if [[ -f "${_ALERTS_LIB_DIR}/../foundation/logging.sh" ]]; then
    # shellcheck source=../foundation/logging.sh
    _LOGGING_AS_DEPENDENCY=true source "${_ALERTS_LIB_DIR}/../foundation/logging.sh" 2>/dev/null || true
fi

# Fallback for each function that neither the caller nor logging.sh provides
declare -F log_info >/dev/null    || log_info()    { echo "[INFO] $*" >&2; }
declare -F log_error >/dev/null   || log_error()   { echo "[ERROR] $*" >&2; }
declare -F log_warning >/dev/null || log_warning() { echo "[WARNING] $*" >&2; }
declare -F log_debug >/dev/null   || log_debug()   { [[ "${DEBUG:-false}" != "true" ]] || echo "[DEBUG] $*" >&2; }

# Try to load secure-file-utils.sh
if [[ -f "${_ALERTS_LIB_DIR}/../foundation/secure-file-utils.sh" ]]; then
    # shellcheck source=../foundation/secure-file-utils.sh
    source "${_ALERTS_LIB_DIR}/../foundation/secure-file-utils.sh" 2>/dev/null || true
fi

# ============================================================================
# CONFIGURATION
# ============================================================================

: "${ALERTS_PREFIX:=[System]}"
: "${RATE_LIMIT_SECONDS:=1800}"
# systemd sets STATE_DIRECTORY for units with StateDirectory=, several entries
# separated by colons
_ALERTS_SYSTEMD_DIR="${STATE_DIRECTORY:-}"
: "${STATE_DIR:=${_ALERTS_SYSTEMD_DIR%%:*}}"
: "${STATE_DIR:=/var/lib/alerts}"
: "${ENABLE_RECOVERY_ALERTS:=true}"

# What the last send_alert() call did: sent, suppressed (rate limit) or failed.
# Its return value is 0 for sent and suppressed alike.
ALERT_OUTCOME=""

# Ensure state directory exists
mkdir -p "${STATE_DIR}" 2>/dev/null || true

# ============================================================================
# INTERNAL HELPERS
# ============================================================================

_alerts_write_file() {
    local content="$1"
    local target="$2"

    if command -v sfu_write_file &>/dev/null; then
        sfu_write_file "$content" "$target"
    else
        echo "$content" > "$target"
    fi
}

_alerts_get_hash() {
    echo -n "$1" | md5sum | cut -d' ' -f1
}

# Sanitize identifier for use in file paths (prevent directory traversal)
# Only allows: a-z, A-Z, 0-9, underscore, hyphen, dot
_sanitize_alert_id() {
    local input="$1"
    printf '%s' "${input//[^a-zA-Z0-9_.-]/}"
}

# ─────────────────────────────────────────────────────────────────────────────
# _derive_severity <alert_type>
# Derive severity from alert_type name pattern (RFC-aligned)
# Returns: "critical", "error", "warning", "notice", or "info"
# ─────────────────────────────────────────────────────────────────────────────
_derive_severity() {
    local alert_type="$1"
    case "$alert_type" in
        *_CRITICAL|*_DOWN)
            echo "critical" ;;
        *_ERROR|*_FAILURE|*_FAILED)
            echo "error" ;;
        *_WARNING|*_DEGRADED|*_HIGH|*_THROTTLED)
            echo "warning" ;;
        *_RECOVERED|*_RESOLVED|*_SUCCESS|*_COMPLETE|*_BOOT)
            echo "notice" ;;
        *_NEW|*)
            echo "info" ;;
    esac
}

# ============================================================================
# RATE LIMITING
# ============================================================================

_rate_limit_file() {
    local safe_type
    safe_type=$(_sanitize_alert_id "$1")
    if [[ "$safe_type" != "$1" || ${#safe_type} -gt 200 ]]; then
        # Characters were dropped, or the name is too long for a file (255
        # bytes): a checksum keeps "/var" and "var" apart
        local checksum
        checksum=$(printf '%s' "$1" | cksum)
        safe_type="${safe_type:0:200}-${checksum%% *}"
    fi
    printf '%s' "${STATE_DIR}/.last_alert_${safe_type}"
}

# Atomically check and update rate limit (prevents TOCTOU race condition)
# Returns 0 if alert is allowed, 1 if rate-limited
_check_and_update_rate_limit() {
    local alert_type="$1"
    local rate_file
    rate_file=$(_rate_limit_file "$alert_type")
    local now
    now=$(date +%s)

    if [[ -f "$rate_file" ]]; then
        local last_sent
        last_sent=$(cat "$rate_file" 2>/dev/null || echo 0)
        local elapsed=$((now - last_sent))

        if [[ $elapsed -lt $RATE_LIMIT_SECONDS ]]; then
            local remaining=$((RATE_LIMIT_SECONDS - elapsed))
            log_debug "Rate limited: $alert_type (${remaining}s remaining)"
            return 1
        fi
    fi

    # Update timestamp atomically before sending (minimizes race window)
    # Without a writable STATE_DIR the alert still goes out: one too many is
    # better than one that is missing. Try the write instead of testing for -w:
    # sfu_write_file can write to a directory of root through sudo
    if ! _alerts_write_file "$now" "$rate_file"; then
        log_error "Cannot write to STATE_DIR ($STATE_DIR): rate limiting is off, $alert_type is sent on every call"
    fi
    return 0
}

# Release the slot reserved by _check_and_update_rate_limit after a failed
# delivery. The check only passes when no timestamp exists or the old one has
# expired, so removing the file is equivalent to restoring the previous state.
_release_rate_limit() {
    rm -f "$(_rate_limit_file "$1")" 2>/dev/null || true
}

# ============================================================================
# WEBHOOK DELIVERY
# ============================================================================

# Internal: send JSON payload to webhook URL
# Usage: _send_webhook_message "text content"
_send_webhook_message() {
    local text="$1"

    if [[ -z "${ALERT_WEBHOOK_URL:-}" ]]; then
        log_error "ALERT_WEBHOOK_URL not configured - cannot send alert"
        return 1
    fi
    if [[ "$ALERT_WEBHOOK_URL" == *$'\n'* ]]; then
        log_error "ALERT_WEBHOOK_URL contains a line break - cannot send alert"
        return 1
    fi

    # Build JSON payload (prefer jq for RFC 8259 compliance). The text goes
    # through stdin: one argument must not exceed 128 KB on Linux
    local json_payload
    if command -v jq &>/dev/null; then
        if ! json_payload=$(printf '%s' "$text" | jq -Rs '{"text": .}') || [[ -z "$json_payload" ]]; then
            log_error "Cannot build the JSON payload - alert not sent"
            return 1
        fi
    else
        # Bash fallback: escape known special characters
        local escaped="${text//\\/\\\\}"
        escaped="${escaped//\"/\\\"}"
        escaped="${escaped//$'\n'/\\n}"
        escaped="${escaped//$'\r'/\\r}"
        escaped="${escaped//$'\t'/\\t}"
        escaped="${escaped//$'\b'/\\b}"
        escaped="${escaped//$'\f'/\\f}"
        json_payload=$(printf '{"text": "%s"}' "$escaped")
    fi

    # --max-time counts per attempt, and curl waits as long as a Retry-After
    # header asks for: --retry-max-time limits the retries as a whole
    local curl_args=(
        -s -X POST
        -H "Content-Type: application/json"
        --data-binary @-
        --max-time 10
        --retry 3
        --retry-delay 2
        --retry-max-time 30
    )

    # The URL contains the token, and arguments are visible to every local user
    # (ps). curl reads it from a config file instead, the payload from stdin
    local quoted_url="${ALERT_WEBHOOK_URL//\\/\\\\}"
    quoted_url="${quoted_url//\"/\\\"}"

    # Optional CA cert for self-signed TLS
    if [[ -n "${ALERT_WEBHOOK_CACERT:-}" ]] && [[ -f "${ALERT_WEBHOOK_CACERT}" ]]; then
        curl_args+=(--cacert "${ALERT_WEBHOOK_CACERT}")
    fi

    # Judge delivery by the HTTP status, not by curl's exit code: curl exits 0
    # on HTTP 4xx/5xx, so a webhook that rejects every message would otherwise
    # count as delivered. 000 means no HTTP response (DNS, TLS, timeout).
    # The status is appended as the last line of stdout. Do not switch to
    # "-o /dev/null": on a retryable status (408, 429, 5xx) --retry has to
    # truncate the output file, which fails on /dev/null - curl then aborts
    # with exit 23 after the first attempt and prints no status at all.
    local response http_code
    response=$(printf '%s' "$json_payload" |
        curl "${curl_args[@]}" -w '\n%{http_code}' -K <(printf 'url = "%s"\n' "$quoted_url") 2>/dev/null) ||
        response=$'\n000'
    http_code="${response##*$'\n'}"

    if [[ "$http_code" =~ ^2[0-9][0-9]$ ]]; then
        return 0
    elif [[ "$http_code" == "000" ]]; then
        log_error "Webhook delivery failed: no HTTP response (DNS, TLS or timeout)"
        return 1
    else
        log_error "Webhook delivery failed: HTTP ${http_code}"
        return 1
    fi
}

# ============================================================================
# PUBLIC API
# ============================================================================

# Send alert via generic webhook with rate limiting
#
# Usage: send_alert "alert_type" "message" ["emoji"] ["prefix"] ["rate_key"]
#
# rate_key names the cooldown the alert counts towards (default: alert_type).
# Give each instance its own key when several share one alert_type, otherwise
# the first one silences the others.
#
# Returns 0 if the alert was delivered or suppressed by the rate limit, 1 if it
# failed. ALERT_OUTCOME tells them apart: sent, suppressed or failed.
#
# alert_type determines severity automatically:
#   *_FAILED, *_ERROR, *_FAILURE → error (🟠)
#   *_CRITICAL, *_DOWN           → critical (🔴)
#   *_WARNING, *_DEGRADED        → warning (🟡)
#   *_RECOVERED, *_RESOLVED      → notice (🔵)
#   everything else              → info (⚪)
#
# Environment:
#   ALERT_WEBHOOK_URL  - Webhook endpoint (required)
#   ALERTS_PREFIX      - Message prefix (default: [System])
#   RATE_LIMIT_SECONDS - Cooldown in seconds (default: 1800)
#   STATE_DIR          - State directory (see file header)
#
send_alert() {
    local alert_type="$1"
    local message="$2"
    local emoji="${3:-}"
    local prefix="${4:-${ALERTS_PREFIX}}"
    local rate_key="${5:-$alert_type}"

    # Auto-derive severity and emoji if not provided
    local severity
    severity=$(_derive_severity "$alert_type")

    if [[ -z "$emoji" ]]; then
        case "$severity" in
            critical) emoji="🔴" ;;
            error)    emoji="🟠" ;;
            warning)  emoji="🟡" ;;
            notice)   emoji="🔵" ;;
            info|*)   emoji="⚪" ;;
        esac
    fi

    # Check and update rate limit atomically
    if ! _check_and_update_rate_limit "$rate_key"; then
        ALERT_OUTCOME="suppressed"
        return 0
    fi

    # Build message
    local full_message
    if [[ -n "$prefix" ]]; then
        full_message="${emoji} ${prefix}: ${message}"
    else
        full_message="${emoji} ${message}"
    fi

    # Send. In a subshell: a log_error of the script that exits must not get
    # past the release of the rate-limit slot below
    if (_send_webhook_message "$full_message"); then
        # shellcheck disable=SC2034  # Read by callers
        ALERT_OUTCOME="sent"
        log_info "Alert sent: $rate_key (severity: $severity)"
        return 0
    else
        # shellcheck disable=SC2034  # Read by callers
        ALERT_OUTCOME="failed"
        # Not delivered: give the rate-limit slot back so the next call retries
        _release_rate_limit "$rate_key"
        log_error "Failed to send alert: $rate_key"
        return 1
    fi
}

# Send recovery alert (service restored)
#
# Usage: send_recovery_alert "alert_type" "identifier" ["message"]
#
send_recovery_alert() {
    local alert_type="$1"
    local identifier="$2"
    local message="${3:-Recovered}"

    if [[ "${ENABLE_RECOVERY_ALERTS}" != "true" ]]; then
        log_debug "Recovery alerts disabled"
        return 0
    fi

    local safe_type safe_id
    safe_type=$(_sanitize_alert_id "$alert_type")
    safe_id=$(_sanitize_alert_id "$identifier")
    local state_file="${STATE_DIR}/.smart_${safe_type}_${safe_id}"

    # Only send recovery if there was a previous alert
    if [[ -f "$state_file" ]]; then
        # Clear state
        rm -f "$state_file" 2>/dev/null

        # Send recovery notification with RECOVERED suffix for auto-severity
        send_alert "${alert_type}_RECOVERED" "$message" "✅" "[Recovery]" "${alert_type}_RECOVERED_${identifier}"
        return $?
    fi

    return 0
}

# Clear rate limit for an alert type (for testing or manual reset)
#
# Usage: clear_rate_limit "alert_type"
#
clear_rate_limit() {
    local alert_type="$1"

    _release_rate_limit "$alert_type"
    log_debug "Rate limit cleared: $alert_type"
}

# ============================================================================
# SELF-TEST
# ============================================================================

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    echo "Alerts Library v2.2.0"
    echo ""
    echo "Required environment variables:"
    echo "  ALERT_WEBHOOK_URL - Slack-compatible webhook URL"
    echo "    Examples:"
    echo "      Mattermost: https://your-mm.example.com/hooks/TOKEN"
    echo "      Slack:      https://hooks.slack.com/services/T/B/TOKEN"
    echo "      Discord:    https://discord.com/api/webhooks/ID/TOKEN/slack"
    echo ""
    echo "Optional configuration:"
    echo "  ALERT_WEBHOOK_CACERT   = ${ALERT_WEBHOOK_CACERT:-<not set>}"
    echo "  ALERTS_PREFIX          = ${ALERTS_PREFIX}"
    echo "  RATE_LIMIT_SECONDS     = ${RATE_LIMIT_SECONDS}"
    echo "  STATE_DIR              = ${STATE_DIR}"
    echo "  ENABLE_RECOVERY_ALERTS = ${ENABLE_RECOVERY_ALERTS}"
    echo ""
    echo "Available functions:"
    echo "  - send_alert(type, message, [emoji], [prefix], [rate_key])"
    echo "  - send_recovery_alert(type, identifier, [message])"
    echo "  - clear_rate_limit(type)"
    echo ""
    echo "Severity auto-derivation from alert_type patterns:"
    echo "  *_CRITICAL, *_DOWN      → critical 🔴"
    echo "  *_FAILED, *_ERROR       → error    🟠"
    echo "  *_WARNING, *_DEGRADED   → warning  🟡"
    echo "  *_RECOVERED, *_RESOLVED → notice   🔵"
    echo "  everything else         → info     ⚪"
fi
